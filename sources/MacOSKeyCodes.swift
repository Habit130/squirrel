//
//  MacOSKeyCodes.swift
//  Squirrel
//
//  Created by Leo Liu on 5/9/24.
//

import Carbon
import AppKit

/// Keys whose physical releases are unavailable to IMK. A session can
/// have a pending chord even when the engine's input string is empty.
final class ChordReleases {
  typealias Key = (code: UInt32, modifiers: UInt32)
  private var keys: [Key] = []
  private var checking = false
  private var deferred: Timer?
  private var fire: ((Timer) -> Void)?
  private(set) var timer: Timer?
  var pending: Bool { !keys.isEmpty }

  // IMK can pump the run loop during a destination lookup. Let that
  // operation consume the chord first. A still-current timer resumes
  // on the main queue with the same identity and no additional timeout.
  func checkingDestination(_ query: () -> String?) -> String? {
    if checking { return query() }
    checking = true
    let bundle = query()
    checking = false
    if let deferred {
      self.deferred = nil
      retry(deferred)
    }
    return bundle
  }

  func add(_ code: UInt32, modifiers: UInt32, duration: TimeInterval, fire: @escaping (Timer) -> Void) {
    guard !keys.contains(where: { $0.code == code }) else { return }
    keys.append((code, modifiers | kReleaseMask.rawValue))
    timer?.invalidate()
    self.fire = fire
    timer = Timer.scheduledTimer(withTimeInterval: duration > 0 ? duration : 0.1, repeats: false) { [weak self] timer in
      self?.expire(timer)
    }
  }

  func retry(_ timer: Timer) {
    DispatchQueue.main.async { [weak self] in self?.expire(timer) }
  }

  private func expire(_ timer: Timer) {
    guard timer === self.timer else { return }
    if checking { deferred = timer } else { fire?(timer) }
  }

  @discardableResult
  func take() -> [Key] {
    timer?.invalidate()
    timer = nil
    deferred = nil
    fire = nil
    let releases = keys
    keys.removeAll()
    return releases
  }
}

struct SquirrelKeycode {

  static func isChordingKey(_ code: UInt32) -> Bool {
    switch Int32(code) {
    case XK_space...XK_asciitilde, XK_Control_L, XK_Control_R, XK_Alt_L, XK_Alt_R, XK_Shift_L, XK_Shift_R:
      return true
    default:
      return false
    }
  }

  static func returnsToVimCommandMode(_ code: UInt32, modifiers: UInt32) -> Bool {
    code == XK_Escape || (modifiers & kControlMask.rawValue != 0 && (code == XK_c || code == XK_C || code == XK_bracketleft))
  }

  static func archiveOperation(for event: NSEvent) -> String {
    if event.type == .flagsChanged {
      return "flags"
    }
    if event.modifierFlags.contains(.command) {
      return "command"
    }
    switch event.keyCode {
    case 51:
      return "backspace"
    case 49:
      return "space"
    case 53:
      return "escape"
    case 18, 19, 20, 21, 23, 22, 26, 28, 25, 29:
      return "number_select"
    default:
      return "key_update"
    }
  }

  static func keyboardLayout(_ name: String?) -> String? {
    guard let name, !name.isEmpty, name != "last" else { return nil }
    if name == "default" { return "com.apple.keylayout.ABC" }
    return name.hasPrefix("com.apple.keylayout.") ? name : "com.apple.keylayout.\(name)"
  }

  static func keyDown(_ event: NSEvent) -> (code: UInt32, modifiers: UInt32)? {
    let modifiers = event.modifierFlags
    guard !modifiers.contains(.command) else { return nil }
    var characters = event.charactersIgnoringModifiers
    let capitalModifiers = modifiers.isSubset(of: [.shift, .capsLock])
    if let code = characters?.first,
       (capitalModifiers && !code.isLetter) || (!capitalModifiers && !code.isASCII) {
      characters = event.characters
    }
    guard let character = characters?.first else { return nil }
    let code = osxKeycodeToRime(keycode: event.keyCode, keychar: character,
                                shift: modifiers.contains(.shift), caps: modifiers.contains(.capsLock))
    return code == 0 ? nil : (code, osxModifiersToRime(modifiers: modifiers))
  }

  static func modifierChanges(_ event: NSEvent, from last: NSEvent.ModifierFlags, send: (UInt32, UInt32) -> Void) {
    var flags = osxModifiersToRime(modifiers: event.modifierFlags)
    // Each changed modifier keeps its physical key. Remote-desktop keyCode 0 infers the left key.
    let changes = ModifierPhysicalKeys.events(lastModifiers: last, modifiers: event.modifierFlags, eventKeyCode: event.keyCode)
    for change in changes {
      let code = osxKeycodeToRime(keycode: change.keyCode, keychar: nil, shift: false, caps: false)
      if change.isCapsLock {
        // Rime expects XK_Caps_Lock before the lock mask changes.
        flags ^= kLockMask.rawValue
      }
      send(code, change.isRelease ? flags | kReleaseMask.rawValue : flags)
    }
  }

  static func osxModifiersToRime(modifiers: NSEvent.ModifierFlags) -> UInt32 {
    var ret: UInt32 = 0
    if modifiers.contains(.capsLock) {
      ret |= kLockMask.rawValue
    }
    if modifiers.contains(.shift) {
      ret |= kShiftMask.rawValue
    }
    if modifiers.contains(.control) {
      ret |= kControlMask.rawValue
    }
    if modifiers.contains(.option) {
      ret |= kAltMask.rawValue
    }
    if modifiers.contains(.command) {
      ret |= kSuperMask.rawValue
    }
    return ret
  }

  static func osxKeycodeToRime(keycode: UInt16, keychar: Character?, shift: Bool, caps: Bool) -> UInt32 {
    if let code = keycodeMappings[Int(keycode)] {
      return UInt32(code)
    }

    if let keychar = keychar, keychar.isASCII, let codeValue = keychar.unicodeScalars.first?.value {
      // IBus/Rime use different keycodes for uppercase and lowercase letters.
      if keychar.isLowercase && (shift != caps) {
        // lowercase -> Uppercase
        return keychar.uppercased().unicodeScalars.first!.value
      }

      switch codeValue {
      case 0x20...0x7e:
        return codeValue
      case 0x1b:
        return UInt32(XK_bracketleft)
      case 0x1c:
        return UInt32(XK_backslash)
      case 0x1d:
        return UInt32(XK_bracketright)
      case 0x1f:
        return UInt32(XK_minus)
      default:
        break
      }
    }

    if let code = additionalCodeMappings[Int(keycode)] {
      return UInt32(code)
    }

    return UInt32(XK_VoidSymbol)
  }

  static let modifierKeycodes: Set<UInt16> = [
    UInt16(kVK_Shift), UInt16(kVK_RightShift),
    UInt16(kVK_CapsLock),
    UInt16(kVK_Control), UInt16(kVK_RightControl),
    UInt16(kVK_Option), UInt16(kVK_RightOption),
    UInt16(kVK_Command), UInt16(kVK_RightCommand),
    UInt16(kVK_Function)
  ]

  static func inferModifierKeycode(from changes: NSEvent.ModifierFlags) -> UInt16? {
    if changes.contains(.capsLock) {
      return UInt16(kVK_CapsLock)
    } else if changes.contains(.shift) {
      return UInt16(kVK_Shift)
    } else if changes.contains(.control) {
      return UInt16(kVK_Control)
    } else if changes.contains(.option) {
      return UInt16(kVK_Option)
    } else if changes.contains(.command) {
      return UInt16(kVK_Command)
    }
    return nil
  }

  private static let keycodeMappings: [Int: Int32] = [
    // modifiers
    kVK_CapsLock: XK_Caps_Lock,
    kVK_Command: XK_Super_L,  // XK_Meta_L?
    kVK_RightCommand: XK_Super_R,  // XK_Meta_R?
    kVK_Control: XK_Control_L,
    kVK_RightControl: XK_Control_R,
    kVK_Function: XK_Hyper_L,
    kVK_Option: XK_Alt_L,
    kVK_RightOption: XK_Alt_R,
    kVK_Shift: XK_Shift_L,
    kVK_RightShift: XK_Shift_R,

    // special
    kVK_Delete: XK_BackSpace,
    kVK_Escape: XK_Escape,
    kVK_ForwardDelete: XK_Delete,
    kVK_Help: XK_Help,
    kVK_Return: XK_Return,
    kVK_Space: XK_space,
    kVK_Tab: XK_Tab,

    // function
    kVK_F1: XK_F1,
    kVK_F2: XK_F2,
    kVK_F3: XK_F3,
    kVK_F4: XK_F4,
    kVK_F5: XK_F5,
    kVK_F6: XK_F6,
    kVK_F7: XK_F7,
    kVK_F8: XK_F8,
    kVK_F9: XK_F9,
    kVK_F10: XK_F10,
    kVK_F11: XK_F11,
    kVK_F12: XK_F12,
    kVK_F13: XK_F13,
    kVK_F14: XK_F14,
    kVK_F15: XK_F15,
    kVK_F16: XK_F16,
    kVK_F17: XK_F17,
    kVK_F18: XK_F18,
    kVK_F19: XK_F19,
    kVK_F20: XK_F20,

    // cursor
    kVK_UpArrow: XK_Up,
    kVK_DownArrow: XK_Down,
    kVK_LeftArrow: XK_Left,
    kVK_RightArrow: XK_Right,
    kVK_PageUp: XK_Page_Up,
    kVK_PageDown: XK_Page_Down,
    kVK_Home: XK_Home,
    kVK_End: XK_End,

    // keypad
    kVK_ANSI_Keypad0: XK_KP_0,
    kVK_ANSI_Keypad1: XK_KP_1,
    kVK_ANSI_Keypad2: XK_KP_2,
    kVK_ANSI_Keypad3: XK_KP_3,
    kVK_ANSI_Keypad4: XK_KP_4,
    kVK_ANSI_Keypad5: XK_KP_5,
    kVK_ANSI_Keypad6: XK_KP_6,
    kVK_ANSI_Keypad7: XK_KP_7,
    kVK_ANSI_Keypad8: XK_KP_8,
    kVK_ANSI_Keypad9: XK_KP_9,
    kVK_ANSI_KeypadClear: XK_Clear,
    kVK_ANSI_KeypadDecimal: XK_KP_Decimal,
    kVK_ANSI_KeypadEquals: XK_KP_Equal,
    kVK_ANSI_KeypadMinus: XK_KP_Subtract,
    kVK_ANSI_KeypadMultiply: XK_KP_Multiply,
    kVK_ANSI_KeypadPlus: XK_KP_Add,
    kVK_ANSI_KeypadDivide: XK_KP_Divide,
    kVK_ANSI_KeypadEnter: XK_KP_Enter,

    // other
    kVK_ISO_Section: XK_section,
    kVK_JIS_Yen: XK_yen,
    kVK_JIS_Underscore: XK_underscore,
    kVK_JIS_KeypadComma: XK_comma,
    kVK_JIS_Eisu: XK_Eisu_Shift,
    kVK_JIS_Kana: XK_Kana_Shift
  ]

  private static let additionalCodeMappings: [Int: Int32] = [
    // numbers
    kVK_ANSI_0: XK_0,
    kVK_ANSI_1: XK_1,
    kVK_ANSI_2: XK_2,
    kVK_ANSI_3: XK_3,
    kVK_ANSI_4: XK_4,
    kVK_ANSI_5: XK_5,
    kVK_ANSI_6: XK_6,
    kVK_ANSI_7: XK_7,
    kVK_ANSI_8: XK_8,
    kVK_ANSI_9: XK_9,

    // pubct
    kVK_ANSI_RightBracket: XK_bracketright,
    kVK_ANSI_LeftBracket: XK_bracketleft,
    kVK_ANSI_Comma: XK_comma,
    kVK_ANSI_Grave: XK_grave,
    kVK_ANSI_Period: XK_period,
    // kVK_VolumeUp:
    // kVK_VolumeDown:
    // kVK_Mute:
    kVK_ANSI_Semicolon: XK_semicolon,
    kVK_ANSI_Quote: XK_apostrophe,
    kVK_ANSI_Backslash: XK_backslash,
    kVK_ANSI_Minus: XK_minus,
    kVK_ANSI_Slash: XK_slash,
    kVK_ANSI_Equal: XK_equal,

    // letters
    kVK_ANSI_A: XK_a,
    kVK_ANSI_B: XK_b,
    kVK_ANSI_C: XK_c,
    kVK_ANSI_D: XK_d,
    kVK_ANSI_E: XK_e,
    kVK_ANSI_F: XK_f,
    kVK_ANSI_G: XK_g,
    kVK_ANSI_H: XK_h,
    kVK_ANSI_I: XK_i,
    kVK_ANSI_J: XK_j,
    kVK_ANSI_K: XK_k,
    kVK_ANSI_L: XK_l,
    kVK_ANSI_M: XK_m,
    kVK_ANSI_N: XK_n,
    kVK_ANSI_O: XK_o,
    kVK_ANSI_P: XK_p,
    kVK_ANSI_Q: XK_q,
    kVK_ANSI_R: XK_r,
    kVK_ANSI_S: XK_s,
    kVK_ANSI_T: XK_t,
    kVK_ANSI_U: XK_u,
    kVK_ANSI_V: XK_v,
    kVK_ANSI_W: XK_w,
    kVK_ANSI_X: XK_x,
    kVK_ANSI_Y: XK_y,
    kVK_ANSI_Z: XK_z
  ]
}
