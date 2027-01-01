//
//  BridgingFunctions.swift
//  Squirrel
//
//  Created by Leo Liu on 5/11/24.
//

import Foundation

protocol DataSizeable {
  // swiftlint:disable:next identifier_name
  var data_size: Int32 { get set }
}

extension RimeApi_stdbool {
  // The built-in switcher owns a separate .default context. Its input
  // is empty while the underlying engine can still own a spelling.
  func switcherActive(_ session: RimeSessionId) -> Bool {
    session != 0 && get_option(session, "dumb") && currentSchema(session) == ".default"
  }

  func dismissSwitcher(_ session: RimeSessionId) -> Bool {
    guard switcherActive(session) else { return true }
    _ = process_key(session, XK_Escape, 0)
    if switcherActive(session) {
      // A configured Escape hotkey cycles the menu. The switcher also
      // accepts Shift+Escape to dismiss it without picking a schema.
      _ = process_key(session, XK_Escape, Int32(kShiftMask.rawValue))
    }
    return !switcherActive(session)
  }

  func setLayout(_ session: RimeSessionId, linear: Bool, vertical: Bool) {
    if linear != get_option(session, "_linear") { set_option(session, "_linear", linear) }
    if vertical != get_option(session, "_vertical") { set_option(session, "_vertical", vertical) }
  }

  func currentSchema(_ session: RimeSessionId) -> String {
    var status = RimeStatus_stdbool.rimeStructInit()
    guard session != 0, get_status(session, &status) else { return "" }
    defer { _ = free_status(&status) }
    return status.schema_id.map { String(cString: $0) } ?? ""
  }

  func takeCommittedText(_ session: RimeSessionId) -> String? {
    var commit = RimeCommit.rimeStructInit()
    guard get_commit(session, &commit) else { return nil }
    defer { _ = free_commit(&commit) }
    return commit.text.map { String(cString: $0) }
  }

  func propertyBytes(_ key: String, in session: RimeSessionId, capacity: Int) -> [CChar]? {
    guard session != 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: capacity)
    let found = buffer.withUnsafeMutableBufferPointer { pointer in
      get_property(session, key, pointer.baseAddress, pointer.count)
    }
    // A full buffer may lack a terminating zero.
    return found && buffer.contains(0) ? buffer : nil
  }
}

struct RimePreedit {
  let text: String
  let selection: NSRange
  let caret: Int
}

extension RimeContext_stdbool: DataSizeable {
  // librime stores UTF-8 offsets, whereas both IMK and the panel use UTF-16.
  // Copy the spelling even in preview mode: a reentrant palette dismissal
  // may leave it as the only editable representation of the suffix.
  func copiedPreedit(inline: Bool, candidate: Bool) -> (raw: RimePreedit, marked: RimePreedit) {
    let spelling = composition.preedit.map { String(cString: $0) } ?? ""
    func position(_ offset: Int32) -> String.Index {
      guard offset >= 0, let index = spelling.utf8.index(spelling.utf8.startIndex, offsetBy: Int(offset),
                                                        limitedBy: spelling.utf8.endIndex) else { return spelling.startIndex }
      return String.Index(index, within: spelling) ?? spelling.startIndex
    }
    let start = position(composition.sel_start)
    let end = max(start, position(composition.sel_end))
    let caret = position(composition.cursor_pos)
    let raw = RimePreedit(text: spelling, selection: NSRange(start..<end, in: spelling), caret: caret.utf16Offset(in: spelling))
    guard candidate else {
      // A full-width space keeps the baseline stable without echoing the raw spelling in iTerm2.
      let placeholder = RimePreedit(text: spelling.isEmpty ? "" : "　", selection: NSRange(location: 0, length: 0), caret: 0)
      return (raw, inline ? raw : placeholder)
    }
    var preview = commit_text_preview.map { String(cString: $0) } ?? ""
    let previewEnd = preview.utf16.count
    // Inline previews omit any untranslated spelling after the caret.
    if inline && caret >= end && caret < spelling.endIndex { preview += spelling[caret...] }
    // The prompt preceding the selection is shared by the two strings.
    let prompt = preview.utf8.starts(with: spelling[..<start].utf8) ? raw.selection.location : 0
    let selection = NSRange(location: prompt, length: preview.utf16.count - prompt)
    let marked = RimePreedit(text: preview, selection: selection, caret: raw.caret <= prompt ? raw.caret : previewEnd)
    return (raw, marked)
  }

  // Copy all C strings before releasing the context and calling back into IMK.
  func copiedMenu() -> (candidates: [String], comments: [String], labels: [String]) {
    var candidates = [String]()
    var comments = [String]()
    for index in 0..<Int(menu.num_candidates) {
      let candidate = menu.candidates[index]
      candidates.append(candidate.text.map { String(cString: $0) } ?? "")
      comments.append(candidate.comment.map { String(cString: $0) } ?? "")
    }
    let labels: [String]
    if let keys = menu.select_keys {
      labels = String(cString: keys).map { String($0) }
    } else if let supplied = select_labels {
      labels = (0..<Int(menu.page_size)).map { index in
        supplied[index].map { String(cString: $0) } ?? ""
      }
    } else {
      labels = []
    }
    return (candidates, comments, labels)
  }
}

extension RimeTraits: DataSizeable {}
extension RimeCommit: DataSizeable {}
extension RimeStatus_stdbool: DataSizeable {}
extension RimeModule: DataSizeable {}

extension DataSizeable {
  static func rimeStructInit() -> Self {
    let valuePointer = UnsafeMutablePointer<Self>.allocate(capacity: 1)
    memset(valuePointer, 0, MemoryLayout<Self>.size)
    var value = valuePointer.move()
    valuePointer.deallocate()
    let offset = MemoryLayout.size(ofValue: \Self.data_size)
    value.data_size = Int32(MemoryLayout<Self>.size - offset)
    return value
  }

  mutating func setCString(_ swiftString: String, to keypath: WritableKeyPath<Self, UnsafePointer<CChar>?>) {
    swiftString.withCString { cStr in
      // Rime traits keep C string pointers after this closure returns.
      let mutableCStr = strdup(cStr)
      if let existing = self[keyPath: keypath] {
        free(UnsafeMutableRawPointer(mutating: existing))
      }
      self[keyPath: keypath] = UnsafePointer(mutableCStr)
    }
  }
}

infix operator ?= : AssignmentPrecedence
// swiftlint:disable:next operator_whitespace
func ?=<T>(left: inout T, right: T?) {
  if let right = right {
    left = right
  }
}
// swiftlint:disable:next operator_whitespace
func ?=<T>(left: inout T?, right: T?) {
  if let right = right {
    left = right
  }
}

extension NSRange {
  static let empty = NSRange(location: NSNotFound, length: 0)
}

extension NSPoint {
  static func += (lhs: inout Self, rhs: Self) {
    lhs.x += rhs.x
    lhs.y += rhs.y
  }
  static func - (lhs: Self, rhs: Self) -> Self {
    Self.init(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
  }
  static func -= (lhs: inout Self, rhs: Self) {
    lhs.x -= rhs.x
    lhs.y -= rhs.y
  }
  static func * (lhs: Self, rhs: CGFloat) -> Self {
    Self.init(x: lhs.x * rhs, y: lhs.y * rhs)
  }
  static func / (lhs: Self, rhs: CGFloat) -> Self {
    Self.init(x: lhs.x / rhs, y: lhs.y / rhs)
  }
  var length: CGFloat {
    sqrt(pow(self.x, 2) + pow(self.y, 2))
  }
}
