//
//  input_archive_frontend_harness.swift
//  Isolated real-frontend harness for AC-189. Not a second input method.
//

import AppKit
import Darwin
import Foundation
import InputMethodKit

final class RecordingTextClient: NSObject, IMKTextInput {
  var bundle = "com.ac189.fixture"
  var inserts: [String] = []
  var marked: [String] = []
  var insertTicks: [UInt64] = []
  var markedTicks: [UInt64] = []
  /// Isolated timing harness only: runs at the marked-text call boundary so the
  /// checker can prove that no completed sample exists before that call returns.
  var markedTextBarrier: (() -> Void)?
  var insertBarrier: (() -> Void)?
  var bundleBarrier: (() -> Void)?
  var markProvider: (() -> NSRange)?

  func reset() {
    inserts = []
    marked = []
    insertTicks = []
    markedTicks = []
  }

  func insertText(_ string: Any!, replacementRange: NSRange) {
    inserts.append(text(from: string))
    insertTicks.append(InputArchiveClock.now())
    if let barrier = insertBarrier {
      insertBarrier = nil
      barrier()
    }
  }

  func setMarkedText(_ string: Any!, selectionRange: NSRange, replacementRange: NSRange) {
    marked.append(text(from: string))
    markedTicks.append(InputArchiveClock.now())
    if let barrier = markedTextBarrier {
      markedTextBarrier = nil
      barrier()
    }
  }

  func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
  func markedRange() -> NSRange { markProvider?() ?? NSRange(location: NSNotFound, length: 0) }
  func attributedSubstring(from range: NSRange) -> NSAttributedString! { nil }
  func characterIndex(for point: NSPoint) -> Int { 0 }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer) -> NSRect {
    NSRect(x: 20, y: 20, width: 1, height: 16)
  }

  func attributes(forCharacterIndex index: Int, lineHeightRectangle: NSRectPointer) -> [AnyHashable: Any]! {
    lineHeightRectangle.pointee = NSRect(x: 20, y: 40, width: 1, height: 16)
    return [:]
  }

  func validAttributesForMarkedText() -> [Any]! { [] }
  func overrideKeyboard(withKeyboardNamed keyboard: String!) {}
  func bundleIdentifier() -> String! {
    if let barrier = bundleBarrier {
      bundleBarrier = nil
      barrier()
    }
    return bundle
  }
  func length() -> Int { 0 }
  func characterIndex(for point: NSPoint, tracking mappingMode: IMKLocationToOffsetMappingMode, inMarkedRange: UnsafeMutablePointer<ObjCBool>?) -> Int {
    NSNotFound
  }
  func selectMode(_ modeIdentifier: String!) {}
  func supportsUnicode() -> Bool { true }
  func windowLevel() -> CGWindowLevel { 0 }
  func supportsProperty(_ property: TSMDocumentPropertyTag) -> Bool { false }
  func uniqueClientIdentifierString() -> String! { "ac189-fixture-client" }
  func string(from range: NSRange, actualRange: NSRangePointer!) -> String! { "" }

  private func text(from value: Any?) -> String {
    if let text = value as? String { return text }
    if let text = value as? NSAttributedString { return text.string }
    if let text = value as? NSString { return text as String }
    let described = String(describing: value as Any)
    if described == "nil" || described == "Optional(nil)" { return "" }
    if described.hasPrefix("Optional("), described.hasSuffix(")") {
      return String(described.dropFirst("Optional(".count).dropLast())
        .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
    return described
  }
}

@main
enum InputArchiveFrontendHarness {
  static var failures: [String] = []
  static var client = RecordingTextClient()
  static var controller: SquirrelInputController?
  static var cwdAtStart = FileManager.default.currentDirectoryPath
  static var bindingIdentities: [String: String] = [:]
  static var globalFinalizationIdentities: [String: String] = [:]
  static var terminalProvenanceIdentities: [String: String] = [:]
  static var excludedTerminalIdentities: [String: String] = [:]
  static var terminalGateIdentities: [String: String] = [:]
  static var associationIdentities: [String: String] = [:]
  static var transitionIdentities: [String: String] = [:]
  static var policyIdentities: [String: String] = [:]
  static var queueSaturationStatus: [String: String] = [:]
  static var timingPreflightStatus: [String: Any] = [:]
  static var emptyBoundaryIdentities: [String: [String: String]] = [:]
  static var timingBarrier: [String: Any] = [:]
  static var timingEndpoints: [String: Any] = [:]
  static var timingIdentities: [String: Any] = [:]
  static var timingNumeric: [String: Any] = [:]
  static var timingNested: [String: Any] = [:]
  static var timingExclusions: [String: Any] = [:]
  static var timingFaults: [String: Any] = [:]
  static var timingBehavior: [String: Any] = [:]

  static func main() {
    let arguments = parse(CommandLine.arguments)
    guard let shared = arguments["shared"], let user = arguments["user"], let log = arguments["log"] else {
      fail("missing fixture directories")
      emit(arguments["report"])
      return
    }
    SquirrelApp.fixtureUserDirectory = URL(fileURLWithPath: user, isDirectory: true)
    SquirrelApp.fixtureSharedSupportDirectory = URL(fileURLWithPath: shared, isDirectory: true)
    SquirrelApp.fixtureLogDirectory = URL(fileURLWithPath: log, isDirectory: true)
    let scenario = arguments["scenario"] ?? "contract"
    if scenario == "socket-call" {
      runSocketCall(socket: arguments["socket"] ?? "")
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if scenario == "sender-call" {
      runSenderCall(socket: arguments["socket"] ?? "")
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if scenario == "binding-controls" {
      runBindingControls(
        oldSocket: arguments["old-socket"] ?? "",
        newSocket: arguments["new-socket"] ?? "",
        pathRoot: arguments["path-root"] ?? ""
      )
      expect(FileManager.default.currentDirectoryPath == cwdAtStart, "working directory changed")
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if scenario == "timing-preflight" {
      timingPreflightStatus = [
        "secure_input_enabled": InputArchiveSignals.secureEventInputEnabled(),
        "content_included": false
      ]
      expect(FileManager.default.currentDirectoryPath == cwdAtStart, "working directory changed")
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if scenario == "path-controls" {
      runAncestorAliasControl(pathRoot: arguments["path-root"] ?? "")
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if scenario == "timing-numeric" {
      runTimingNumeric()
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if scenario == "composition-callbacks" {
      runCompositionCallbacks()
      emit(arguments["report"])
      exit(failures.isEmpty ? 0 : 1)
    }
    if !bootstrap() {
      emit(arguments["report"])
      return
    }
    switch scenario {
    case "contract":
      runContract(socket: arguments["socket"] ?? "")
      runGlobalFinalization()
    case "timing":
      runTiming()
    case "timing-diagnostic":
      let pairs = Int(arguments["pairs"] ?? "") ?? 80
      runTiming(strata: [arguments["stratum"] ?? "space"], pairs: pairs, warmup: 5)
    case "empty-boundaries":
      runEmptyBoundaries()
    case "absent":
      runAbsent()
    case "metadata":
      runMetadata()
    case "fixtures":
      runAssociationFixtures()
    case "schema-gate":
      runSchemaGate()
    case "transition-edge":
      runTransitionEdge()
    case "terminal-provenance":
      runTerminalProvenance()
    case "excluded-terminal":
      runExcludedTerminal()
    case "global-finalization":
      runGlobalFinalization()
    case "fault-burst":
      runFaultBurst()
    case "concurrent-status":
      runConcurrentStatus()
    case "terminal-gates":
      runTerminalGates()
    case "pause-baseline":
      runPauseBaseline()
    case "pause-local":
      runPauseLocal()
    case "resume-local":
      runResumeLocal()
    case "queue-saturate":
      runQueueSaturate()
    case "timing-barrier":
      runTimingBarrier(arguments)
    case "timing-endpoints":
      runTimingEndpoints()
    case "timing-identities":
      runTimingIdentities()
    case "timing-numeric":
      runTimingNumeric()
    case "timing-nested":
      runTimingNested()
    case "timing-exclusions":
      runTimingExclusions(phase: arguments["phase"] ?? "baseline")
    case "timing-faults":
      runTimingFaults(arguments)
    case "timing-behavior":
      runTimingBehavior()
    case "socket-call":
      runSocketCall(socket: arguments["socket"] ?? "")
    case "sender-call":
      runSenderCall(socket: arguments["socket"] ?? "")
    default:
      fail("unknown scenario \(scenario)")
    }
    expect(FileManager.default.currentDirectoryPath == cwdAtStart, "working directory changed")
    emit(arguments["report"])
    exit(failures.isEmpty ? 0 : 1)
  }

  // No collector, global notification observers, real input-source change or
  // input into an application. The runner creates a disposable dictionary.
  static func runCompositionCallbacks() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let delegate = SquirrelApplicationDelegate()
    app.delegate = delegate
    delegate.panel = SquirrelPanel(position: .zero)
    delegate.setupRime()
    // Test dictionary deployment must not post system notifications.
    delegate.rimeAPI.set_notification_handler(nil, nil)
    delegate.startRime(fullCheck: true)
    defer { delegate.applyGlobalLifecycle(.processExit) }
    guard waitForRimeMaintenance(timeout: 30) else { return fail("test dictionary deployment failed") }
    delegate.loadSettings()
    let identifier = "org.rime.composition-probe"
    let server = IMKServer(name: identifier, bundleIdentifier: identifier)
    guard let first = SquirrelInputController(server: server, delegate: nil, client: nil),
          let second = SquirrelInputController(server: server, delegate: nil, client: nil) else {
      return fail("controller creation failed")
    }
    controller = first
    let other = RecordingTextClient()
    other.bundle = "org.rime.other"
    first.activateServer(client)
    type("ni")
    let letter = keyEvent(keyCode: 4, characters: "h", flags: [])
    client.bundleBarrier = { first.activateServer(client) }
    expect(first.handle(letter, client: client), "repeat activation interrupted an ordinary key")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput == "nih", "missing key after activation")
    sendBackspace()
    client.bundleBarrier = { second.activateServer(other) }
    expect(!first.handle(letter, client: client), "the previous window consumed a key after losing focus")
    expect(second.handle(letter, client: other), "new window rejected its first key")
    let marks = client.marked.count + other.marked.count
    var callbacks = 0
    func attempt(_ target: SquirrelInputController, _ text: RecordingTextClient) {
      callbacks += 1
      if callbacks == 1 { delegate.finalizeStrandedComposition(inputSourceID: "com.apple.keylayout.ABC") }
      target.activateServer(text)
      expect(!target.handle(letter, client: text), "nested key consumed after switching away")
    }
    client.insertBarrier = { attempt(second, other) }
    other.insertBarrier = { attempt(first, client) }
    delegate.finalizeStrandedComposition(inputSourceID: "im.rime.inputmethod.Squirrel.Hant")
    expect(client.inserts.isEmpty && other.inserts.isEmpty, "an internal mode switch committed text")
    delegate.finalizeStrandedComposition(inputSourceID: "com.apple.keylayout.ABC")
    expect(callbacks == 2 && client.inserts == ["ni"] && other.inserts == ["h"], "incorrect raw delivery")
    expect(marks == client.marked.count + other.marked.count, "a stale mark was published")
    for target in [first, second] {
      let state = target.compositionFinalizationState(rimeAvailable: true)
      expect(state.pendingInput?.isEmpty != false, "a composition was stranded")
    }
    first.activateServer(client)
    type("ni")
    client.insertBarrier = { first.commitComposition(client) }
    first.commitComposition(client)
    expect(client.inserts == ["ni", "ni"], "reentrant finalization duplicated or lost input")
    checkClientReplacement(first, delegate: delegate)
    checkRawDestination(first, delegate: delegate)
    checkRefreshDuringLookup(first, second, other)
    checkUntrackedFlag(first)
    checkWindowReturn(first, second, other)
    checkMenuPublication(first)
    checkEmptyFinalization(first)
    checkScrollOwnership(first)
    checkModeWhileLookingUp(first)
    checkNestedKeys(first)
    checkBoundKeys(first)
    checkKeysDuringTransfer(first, other)
    checkSwitcher(first, other, delegate)
    checkChordTransfer(first, other)
    first.activateServer(client)
    #if ROLLING_READER_PROBE
    delegate.installRimeNotificationHandler()
    checkRollingNotifications(first, second, other)
    #endif
  }

  static func checkModeWhileLookingUp(_ first: SquirrelInputController) {
    func request(_ enabled: Bool) {
      NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: enabled)
    }
    for action in ["page", "key", "latest"] {
      first.activateServer(client)
      client.reset()
      type("ni")
      if action == "key" {
        client.bundleBarrier = { type("h") }
        request(true)
      } else {
        sendKey(125, "\u{f701}")
        client.bundleBarrier = {
          request(true)
          if action == "latest" { request(false) }
        }
        _ = first.page(up: false)
      }
      first.commitComposition(client)
      expect(client.inserts == [action == "key" ? "nih" : "ni"], "mode setting changed raw input")
      type("h")
      let pending = first.compositionFinalizationState(rimeAvailable: true).pendingInput
      expect(pending == (action == "latest" ? "h" : ""), "lost mode setting during " + action)
      request(false)
      clearComposition()
    }
    client.reset()
  }

  static func checkNestedKeys(_ first: SquirrelInputController) {
    first.activateServer(client)
    client.reset()
    type("ni")
    let letter = keyEvent(keyCode: 4, characters: "h", flags: [])
    client.bundleBarrier = {
      let next = keyEvent(keyCode: 0, characters: "a", flags: [])
      expect(first.handle(next, client: client), "nested key passed through")
    }
    expect(first.handle(letter, client: client), "earlier key passed through")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput == "niha",
           "same-window keys were reordered")
    first.commitComposition(client)
    expect(client.inserts == ["niha"], "ordered keys lost or repeated")

    let bundle = client.bundle
    for prefix in ["", "ni"] {
      client.reset()
      type(prefix)
      client.bundle = "org.rime.rebound"
      client.bundleBarrier = {
        expect(first.handle(keyEvent(keyCode: 0, characters: "a", flags: []), client: client),
               "nested key passed through on a reused proxy")
      }
      expect(first.handle(letter, client: client), "first key passed through on a reused proxy")
      first.commitComposition(client)
      expect(client.inserts == ["ha"], "a reused proxy reordered new keys or received old text")
      client.bundle = bundle
      first.activateServer(client)
    }

    client.reset()
    type("ni")
    client.bundleBarrier = {
      first.commitComposition(client)
      type("ni")
    }
    expect(!first.handle(letter, client: client), "old key entered a replacement spelling")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput == "ni",
           "identical replacement spelling was edited")
    first.commitComposition(client)
    expect(client.inserts == ["ni", "ni"], "incorrect recursive delivery")
    client.reset()
  }

  static func checkBoundKeys(_ first: SquirrelInputController) {
    let bundle = client.bundle
    let letter = keyEvent(keyCode: 4, characters: "h", flags: [])
    for switchAgain in [false, true] {
      client.reset()
      type("ni")
      client.bundle = "org.rime.next"
      client.bundleBarrier = {
        first.activateServer(client)
        if switchAgain {
          client.bundle = "org.rime.another"
          expect(first.handle(keyEvent(keyCode: 0, characters: "a", flags: []), client: client),
                 "new app lost its letter")
        }
      }
      expect(first.handle(letter, client: client) != switchAgain, "wrong binding for the first key")
      first.commitComposition(client)
      expect(client.inserts == [switchAgain ? "a" : "h"], "activation moved a key between apps")
      client.bundle = bundle
      first.activateServer(client)
    }

    for (code, text) in [(UInt16(49), " "), (18, "1"), (4, "h")] {
      client.reset()
      type("niha")
      var marked = -1
      var processed: Bool?
      client.bundleBarrier = {
        client.markedTextBarrier = {
          marked = client.marked.count
          client.bundle = "org.rime.another"
        }
        processed = first.handle(keyEvent(keyCode: code, characters: text, flags: []), client: client)
      }
      expect(first.handle(keyEvent(keyCode: 31, characters: "o", flags: []), client: client),
             "earlier key was not processed")
      expect(processed == false && client.inserts.isEmpty && marked == client.marked.count,
             "a queued key sent text or a new mark to another app")
      expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput?.isEmpty == true,
             "a queued key left an old spelling in a new app")
      client.bundle = bundle
      first.activateServer(client)
    }
    client.reset()
  }

  static func checkKeysDuringTransfer(_ first: SquirrelInputController, _ other: RecordingTextClient) {
    let letter = keyEvent(keyCode: 4, characters: "h", flags: [])
    let next = keyEvent(keyCode: 0, characters: "a", flags: [])
    func pending() -> String? { first.compositionFinalizationState(rimeAvailable: true).pendingInput }
    for action in ["lookup", "insert", "outgoing", "replace", "deactivate", "reopen"] {
      first.activateServer(client)
      client.reset()
      other.reset()
      type("ni")
      var nested: Bool?
      let newKey = { nested = first.handle(next, client: other) }
      let oldKey = { nested = first.handle(next, client: client) }
      switch action {
      case "lookup": other.bundleBarrier = newKey
      case "insert": client.insertBarrier = newKey
      case "outgoing": client.bundleBarrier = newKey
      case "reopen": client.insertBarrier = oldKey
      default: client.bundleBarrier = oldKey
      }
      if action == "deactivate" || action == "reopen" {
        first.deactivateServer(client)
        if action == "reopen" {
          expect(nested == true && pending() == "a", "new input after raw delivery was lost")
          first.commitComposition(client)
          expect(client.inserts == ["ni", "a"], "new spelling was not independent")
        } else {
          let state = first.compositionFinalizationState(rimeAvailable: true)
          expect(nested == false && !state.hasClient && pending()?.isEmpty == true && client.inserts == ["ni"],
                 "a callback edited the spelling during deactivation")
          expect(NSApp.squirrelAppDelegate.panel?.inputController !== first, "closing window kept its panel")
        }
      } else {
        let consumed = first.handle(letter, client: other)
        let expected = action == "replace" ? "h" : "ha"
        expect(consumed && nested == (action != "replace") && pending() == expected, "key order during " + action)
        first.commitComposition(other)
        expect(client.inserts == ["ni"] && other.inserts == [expected], "wrong transfer during " + action)
      }
    }
    client.reset()
    other.reset()
  }

  static func checkSwitcher(_ first: SquirrelInputController, _ other: RecordingTextClient,
                            _ delegate: SquirrelApplicationDelegate) {
    let bundle = client.bundle
    for action in ["commit", "deactivate", "replace", "switch", "rebound", "missing", "empty", "escape", "toggle"] {
      client.bundle = bundle
      first.activateServer(client)
      client.reset()
      other.reset()
      if action != "empty" { type("ni") }
      sendKey(118, "\u{f707}")
      expect(first.currentOperationSchema() == ".default" &&
             first.compositionFinalizationState(rimeAvailable: true).pendingInput == "",
             "test menu did not conceal the spelling")
      let marks = client.marked.count
      switch action {
      case "toggle":
        client.bundleBarrier = {
          NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: false)
        }
        first.deactivateServer(client)
        expect(!first.compositionFinalizationState(rimeAvailable: true).hasClient, "mode change prevented deactivation")
      case "deactivate": first.deactivateServer(client)
      case "switch": delegate.finalizeStrandedComposition(inputSourceID: "com.apple.keylayout.ABC")
      case "rebound", "replace", "missing":
        if action == "rebound" { client.bundle = "org.rime.new" }
        if action == "missing" { first.archiveSetClientForFixture(nil) }
        let next = action == "rebound" ? client : other
        first.activateServer(next)
        _ = first.handle(keyEvent(keyCode: 53, characters: "\u{1b}", flags: []), client: next)
      default:
        if action == "escape" {
          clearComposition()
          expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput == "ni",
                 "closing the menu normally lost its original spelling")
        }
        first.commitComposition(client)
      }
      if action == "empty" {
        expect(client.marked.count > marks && client.marked.last == "", "empty switcher left a mark")
      }
      let deliver = !["missing", "rebound", "empty"].contains(action)
      expect(client.inserts == (deliver ? ["ni"] : []) && other.inserts.isEmpty,
             "switcher misdirected text on " + action)
      expect(first.currentOperationSchema() == "luna_pinyin" &&
             first.compositionFinalizationState(rimeAvailable: true).pendingInput == "",
             "switcher left hidden input on " + action)
    }
    client.reset()
  }

  static func checkEmptyFinalization(_ first: SquirrelInputController) {
    first.activateServer(client)
    guard let panel = NSApp.squirrelAppDelegate.panel else { return fail("missing panel") }
    func reveal(_ spelling: String) {
      type(spelling)
      sendKey(125, "\u{f701}")
    }
    for replace in [false, true] {
      client.reset()
      reveal("ni")
      expect(!panel.fixtureCandidates.isEmpty, "missing page before cancellation")
      client.markedTextBarrier = {
        first.commitComposition(client)
        if replace { reveal("hao") }
      }
      clearComposition()
      expect(client.markedTextBarrier == nil && client.inserts.isEmpty, "empty callback delivered text")
      expect(panel.fixtureCandidates.isEmpty != replace && panel.contentView?.isHidden == !replace,
             "empty callback left the wrong page visible")
      if replace { clearComposition() } else { expect(panel.fixturePreedit.isEmpty, "stale spelling") }
    }
    client.reset()
  }

  static func checkScrollOwnership(_ first: SquirrelInputController) {
    first.activateServer(client)
    type("ni")
    sendKey(125, "\u{f701}")
    guard let panel = NSApp.squirrelAppDelegate.panel else { return fail("missing panel") }
    func scroll(_ phase: CGScrollPhase, _ amount: Int32 = 0) {
      guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: amount, wheel2: 0, wheel3: 0) else { return fail("missing scroll") }
      wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
      if let event = NSEvent(cgEvent: wheel) { panel.sendEvent(event) }
    }
    expect(panel.fixturePage == 0 && !panel.fixtureLastPage, "fixture has no second page")
    scroll(.began)
    sendKey(125, "\u{f701}")
    scroll(.changed, -32)
    scroll(.ended)
    expect(panel.fixturePage == 0, "old gesture paged a new menu")
    scroll(.began)
    scroll(.changed, -32)
    scroll(.ended)
    expect(panel.fixturePage == 1, "new gesture did not page")
    clearComposition()
    client.reset()
  }

  static func checkMenuPublication(_ first: SquirrelInputController) {
    first.activateServer(client)
    client.reset()
    type("ni")
    sendKey(125, "\u{f701}")
    let panel = NSApp.squirrelAppDelegate.panel
    expect(panel?.published != nil, "expected a selectable page")
    var interrupted = false
    client.markedTextBarrier = {
      interrupted = true
      expect(panel?.published == nil && !first.selectCandidate(0), "old menu could select on a new spelling")
    }
    type("h")
    expect(interrupted && client.inserts.isEmpty &&
           first.compositionFinalizationState(rimeAvailable: true).pendingInput == "nih",
           "reentrant selection changed the spelling")
    client.markedTextBarrier = nil
    clearComposition()
    type("ni")
    sendKey(125, "\u{f701}")
    let bundle = client.bundle
    var marks = -1
    client.insertBarrier = {
      marks = client.marked.count
      client.bundle = "org.rime.rebound"
    }
    expect(first.selectCandidate(0) && client.inserts.count == 1, "new menu did not accept a selection")
    expect(marks == client.marked.count, "a complete insertion cleared the new app's mark")
    client.insertBarrier = nil
    client.bundle = bundle
    client.reset()
  }

  static func checkWindowReturn(_ first: SquirrelInputController, _ second: SquirrelInputController,
                                _ other: RecordingTextClient) {
    let original = client.bundle
    client.bundle = "org.rime.floating"
    for escape in [true, false] {
      first.activateServer(client)
      client.reset()
      type("n")
      expect(client.marked.last == "　", "missing floating placeholder")
      second.activateServer(other)
      if escape { clearComposition() } else { sendBackspace() }
      expect(client.marked.last == "" && client.inserts.isEmpty, "a cancelled composition left a placeholder")
    }
    client.bundle = original
    first.activateServer(client)
    type("ni")
    second.activateServer(other)
    let letter = keyEvent(keyCode: 4, characters: "h", flags: [])
    expect(second.handle(letter, client: other), "missing next window's input")
    client.bundleBarrier = {
      let flag = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .function, timestamp: 0,
                                  windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                  isARepeat: false, keyCode: 63)!
      _ = first.handle(flag, client: client)
    }
    first.deactivateServer(client)
    expect(client.inserts == ["ni"] && NSApp.squirrelAppDelegate.panel?.inputController === second,
           "late modifier stole the next window's menu")
    second.deactivateServer(other)
    client.reset()
  }

  static func checkChordTransfer(_ first: SquirrelInputController, _ other: RecordingTextClient) {
    first.activateServer(client)
    expect(first.archiveSelectSchema("other_schema"), "missing test chord schema")
    defer { expect(first.archiveSelectSchema("luna_pinyin"), "could not restore pinyin") }
    // Closing the switcher during raw delivery does not publish a new
    // page. Its cached schema must not swallow the next chord's release.
    sendKey(118, "\u{f707}")
    first.commitComposition(client)
    sendKey(0, "a")
    sendKey(11, "b")
    first.commitComposition(client)
    expect(client.inserts == ["i"], "a closed switcher split the next chord")
    let key = keyEvent(keyCode: 11, characters: "b", flags: [])
    for action in ["replace", "deactivate", "missing", "rebound", "toggle", "toggleDeactivate", "duringLookup"] {
      client.reset()
      other.reset()
      first.activateServer(client)
      sendKey(0, "a")
      let bundle = client.bundle
      if action.hasPrefix("toggle") {
        sendKey(118, "\u{f707}")
        expect(first.currentOperationSchema() == ".default", "missing switcher over chord")
        NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: false)
      }
      if action == "duringLookup" {
        client.bundleBarrier = {
          NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: false)
        }
      }
      if action == "deactivate" || action == "toggleDeactivate" { first.deactivateServer(client) }
      if action == "missing" { first.archiveSetClientForFixture(nil) }
      if action == "rebound" { client.bundle = "org.rime.changed" }
      let next = action == "rebound" ? client : other
      expect(first.handle(key, client: next), "next client lost its chord on " + action)
      first.commitComposition(next)
      expect(next.inserts == ["h"], "shared a chord with the previous client on " + action)
      if next !== client {
        expect(client.inserts == (action == "missing" ? [] : ["n"]), "old chord misdirected on " + action)
      }
      client.bundle = bundle
    }
    // IMK can pump the main run loop while resolving a client. Exercise
    // both directions of overlap with the test schema's release timer.
    for reverse in [false, true] {
      first.activateServer(client)
      client.reset()
      sendKey(0, "a")
      let repeatKey = keyEvent(keyCode: 0, characters: "a", flags: [])
      var consumed = false
      if reverse {
        client.bundleBarrier = { consumed = first.handle(repeatKey, client: client) }
      } else {
        client.bundleBarrier = { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
        consumed = first.handle(key, client: client)
      }
      let spelling = reverse ? "n" : "i"
      let end = Date().addingTimeInterval(3)
      func pending() -> String? { first.compositionFinalizationState(rimeAvailable: true).pendingInput }
      while pending()?.isEmpty == true && Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      }
      client.bundleBarrier = nil
      expect(consumed && pending() == spelling, "interrupted chord did not finish independently")
      first.commitComposition(client)
      expect(client.inserts == [spelling], "interrupted chord delivered twice or lost")
    }
    client.reset()
  }

  static func checkUntrackedFlag(_ first: SquirrelInputController) {
    func flag(_ modifiers: NSEvent.ModifierFlags) {
      let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                   windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                   isARepeat: false, keyCode: 63)!
      _ = first.handle(event, client: client)
    }
    for (action, functionKey) in [("key", false), ("commit", false), ("deactivate", false),
                                  ("key", true), ("commit", true), ("deactivate", true)] {
      client.reset()
      first.activateServer(client)
      flag([])
      type("ni")
      client.bundleBarrier = {
        if functionKey {
          let event = keyEvent(keyCode: 122, characters: "\u{f704}", flags: [])
          expect(!first.handle(event, client: client), "unbound F1 was consumed")
        } else {
          flag(.function)
        }
      }
      if action == "key" {
        expect(first.handle(keyEvent(keyCode: 4, characters: "h", flags: []), client: client),
               "a modifier-only redraw interrupted the key")
      }
      if action == "deactivate" { first.deactivateServer(client) } else { first.commitComposition(client) }
      let state = first.compositionFinalizationState(rimeAvailable: true)
      expect(client.inserts == [action == "key" ? "nih" : "ni"] && state.pendingInput?.isEmpty == true,
             "untracked modifier interrupted " + action)
      if action == "deactivate" { expect(!state.hasClient, "modifier-only callback reactivated a closing client") }
    }
    client.reset()
  }

  static func checkRefreshDuringLookup(_ first: SquirrelInputController, _ second: SquirrelInputController,
                                       _ other: RecordingTextClient) {
    func refresh() {
      NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: false)
    }
    func pending() -> String? { first.compositionFinalizationState(rimeAvailable: true).pendingInput }
    client.reset()
    first.activateServer(client)
    type("ni")
    client.bundleBarrier = refresh
    expect(first.handle(keyEvent(keyCode: 4, characters: "h", flags: []), client: client) && pending() == "nih",
           "a UI refresh interrupted the next key")
    client.bundleBarrier = refresh
    first.deactivateServer(client)
    expect(client.inserts == ["nih"] && pending()?.isEmpty == true, "a UI refresh lost the spelling on deactivation")
    first.activateServer(client)
    client.reset()
    other.reset()
    type("ni")
    client.bundleBarrier = { second.activateServer(other) }
    first.commitComposition(client)
    expect(client.inserts == ["ni"] && pending()?.isEmpty == true && other.inserts.isEmpty,
           "changing focus swallowed an explicit raw commit")
    first.activateServer(client)
    client.reset()
    type("ni")
    client.bundleBarrier = {
      first.commitComposition(client)
      type("ni")
    }
    first.commitComposition(client)
    expect(client.inserts == ["ni"] && pending() == "ni", "raw commit consumed an identical new spelling")
    first.commitComposition(client)
    expect(client.inserts == ["ni", "ni"], "identical spellings did not commit separately")
    let original = client.bundle
    for action in ["select", "page", "caret"] {
      client.bundle = original
      client.reset()
      type("nihao")
      // Explicit navigation makes the menu accessible in rolling mode.
      sendKey(125, "\u{f701}")
      let marks = client.marked.count
      client.bundle = "org.rime.unrelated"
      switch action {
      case "select": _ = first.selectCandidate(0)
      case "page": _ = first.page(up: false)
      default: _ = first.moveCaret(forward: true)
      }
      expect(client.inserts.isEmpty && client.marked.count == marks, "stale panel wrote to a rebound proxy on " + action)
      expect(pending()?.isEmpty == true, "old spelling survived a panel action on a rebound proxy")
      first.commitComposition(client)
    }
    client.bundle = original
    client.reset()
  }

  static func checkRawDestination(_ first: SquirrelInputController, delegate: SquirrelApplicationDelegate) {
    let original = client.bundle
    let other = RecordingTextClient()
    for action in ["deactivate", "commit", "replace", "switch"] {
      client.reset()
      client.bundle = original
      first.activateServer(client)
      type("ni")
      client.bundle = "org.rime.rebound"
      switch action {
      case "deactivate": first.deactivateServer(client)
      case "commit": first.commitComposition(client)
      case "replace": first.activateServer(other)
      default: delegate.finalizeStrandedComposition(inputSourceID: "com.apple.keylayout.ABC")
      }
      expect(client.inserts.isEmpty && other.inserts.isEmpty, "old proxy received raw text on " + action)
      expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput?.isEmpty == true,
             "old spelling survived " + action)
    }
    client.bundle = original
    first.activateServer(client)
    client.reset()
    type("nihao")
    first.archiveSetClientForFixture(nil)
    expect(first.handle(keyEvent(keyCode: 49, characters: " ", flags: []), client: nil),
           "missing client leaked the confirmation key")
    expect(client.inserts.isEmpty && first.compositionFinalizationState(rimeAvailable: true).pendingInput?.isEmpty == true,
           "missing client did not finish cleanly")
    first.activateServer(client)
    type("ni")
    client.bundleBarrier = {
      first.commitComposition(client)
      type("hao")
    }
    first.commitComposition(client)
    expect(client.inserts == ["ni"] && first.compositionFinalizationState(rimeAvailable: true).pendingInput == "hao",
           "a reentrant destination check overwrote the new composition")
    client.bundleBarrier = nil
    first.commitComposition(client)
    expect(client.inserts == ["ni", "hao"], "raw text was not delivered once per spelling")
    client.reset()
  }

  // IMK may reuse a controller without first deactivating the old client.
  // Keep the Rime session, while giving each client only its own spelling.
  static func checkClientReplacement(_ first: SquirrelInputController, delegate: SquirrelApplicationDelegate) {
    let letter = keyEvent(keyCode: 4, characters: "h", flags: [])
    let shortcut = keyEvent(keyCode: 8, characters: "c", flags: .command)
    func pending() -> String? { first.compositionFinalizationState(rimeAvailable: true).pendingInput }
    for bundle in [client.bundle, "org.rime.reused"] {
      let next = RecordingTextClient()
      next.bundle = bundle
      client.reset()
      first.activateServer(client)
      type("ni")
      if bundle != client.bundle { client.insertBarrier = { first.deactivateServer(client) } }
      expect(first.handle(letter, client: next), "replacement client lost its letter")
      expect(client.inserts == ["ni"] && next.inserts.isEmpty && pending() == "h", "inherited another client's input")
      first.commitComposition(client)
      first.deactivateServer(client)
      expect(pending() == "h", "late old callback closed the new spelling")
      first.commitComposition(next)
      expect(client.inserts == ["ni"] && next.inserts == ["h"], "delivered raw input to the wrong client")

      first.activateServer(client)
      type("ni")
      expect(!first.handle(shortcut, client: next), "client transfer consumed Command")
      delegate.finalizeStrandedComposition(inputSourceID: "com.apple.keylayout.ABC")
      expect(client.inserts == ["ni", "ni"] && next.inserts == ["h"], "shortcut transferred old text to a new client")
    }
    let next = RecordingTextClient()
    next.bundle = "org.rime.reactivated"
    next.bundleBarrier = { first.activateServer(next) }
    expect(first.handle(letter, client: next) && pending() == "h", "nested activation lost the first key after reuse")
    first.deactivateServer(next)
    expect(next.inserts == ["h"], "first key was not delivered once")
    let flags = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .option, timestamp: 0,
                                windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                isARepeat: false, keyCode: 58)!
    client.bundleBarrier = { first.activateServer(client) }
    expect(!first.handle(flags, client: client) && first.handle(flags, client: client),
           "nested activation skipped a modifier change after reuse")
    client.reset()
    type("ni")
    let original = client.bundle
    client.bundle = "org.rime.rebound"
    expect(!first.handle(shortcut, client: client), "rebound proxy consumed a shortcut")
    expect(pending()?.isEmpty == true && client.inserts.isEmpty, "rebound proxy inherited old input")
    first.deactivateServer(client)
    client.bundle = original
  }

  static func bootstrap() -> Bool {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = SquirrelApplicationDelegate()
    app.delegate = delegate
    delegate.applicationWillFinishLaunching(
      Notification(name: NSApplication.willFinishLaunchingNotification)
    )
    delegate.setupRime()
    delegate.startRime(fullCheck: true)
    if !waitForRimeMaintenance(timeout: 30) {
      fail("deploy did not finish")
      return false
    }
    delegate.loadSettings()
    guard delegate.panel != nil else {
      fail("production panel was not created")
      return false
    }
    let server = IMKServer(name: "ac189.frontend", bundleIdentifier: "com.ac189.harness")
    // IMK rejects a local text client during init. Production later assigns the
    // client in activateServer, which is the same assignment handle() uses.
    guard let created = SquirrelInputController(server: server, delegate: nil, client: nil) else {
      fail("production controller init failed")
      return false
    }
    controller = created
    created.activateServer(client)
    return true
  }

  static func runContract(socket: String) {
    expect(!socket.isEmpty, "contract scenario needs a socket")
    expect(waitForPolicy("enabled"), "capture policy did not become locally fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    let off = captureSequence(suppressed: true)
    let on = captureSequence(suppressed: false)
    expect(off.inserts == on.inserts, "capture off/on committed text diverged")
    expect(meaningfulMarked(off.marked) == meaningfulMarked(on.marked), "capture off/on marked text diverged")
    expect(on.inserts.contains { $0.contains("你") }, "engine commit text missing from client")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    runEdges()
  }

  static func captureSequence(suppressed: Bool) -> (inserts: [String], marked: [String]) {
    InputArchiveEngine.shared.setMeasurementSuppressed(suppressed)
    client.reset()
    clearComposition()
    type("nihao")
    sendKey(49, " ")
    let inserts = client.inserts
    let marked = client.marked
    clearComposition()
    return (inserts, marked)
  }

  static func runEdges() {
    clearComposition()
    type("ni")
    sendBackspace()
    type("i")
    expect(InputArchiveEngine.shared.processOpen, "cancellation control did not open a process")
    sendKey(53, "\u{1b}")
    expect(!InputArchiveEngine.shared.processOpen, "eligible Escape left the process open")
    type("ni")
    sendKey(19, "2")
    type("ni")
    controller?.commitComposition(client)
    controller?.deactivateServer(client)
    controller?.activateServer(client)
    type("ni")
    _ = controller?.page(up: false)
    _ = controller?.selectCandidate(0)
    client.bundle = "com.ac189.other"
    type("hao")
    client.bundle = "com.ac189.fixture"
    let previous = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { true }
    type("ni")
    InputArchiveSignals.secureEventInputEnabled = previous
    selectOtherSchema()
    type("ni")
    selectLuna()
    let held = client
    client = RecordingTextClient()
    controller?.commitComposition(NSObject())
    client = held
    controller?.activateServer(client)
    let command = keyEvent(keyCode: 0, characters: "a", flags: .command)
    let handled = controller?.handle(command, client: client) ?? true
    expect(!handled, "command shortcut was consumed")
  }

  static func runGlobalFinalization() {
    expect(waitForPolicy("enabled"), "global-finalization policy did not become effective")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("global-finalization controller unavailable")
      return
    }
    controller.archiveSetClientForFixture(client)
    client.reset()
    typeCode("jiazheng")
    let rawBefore = InputArchiveEngine.shared.contentFreeStatus()
    NSApp.squirrelAppDelegate.applyGlobalLifecycle(.syncUserData)
    expect(client.inserts.filter { $0 == "jiazheng" }.count == 1, "global sync must raw-finalize pending text exactly once")
    expect(waitForRimeMaintenance(), "global sync maintenance did not finish")
    expect(waitForPolicy("enabled"), "global sync did not restore fresh capture policy")
    let rawSource = InputArchiveEngine.shared.sourceInstanceId

    controller.archiveSetClientForFixture(client)
    let createSession = keyEvent(keyCode: 0, characters: "a", flags: .command)
    expect(!controller.handle(createSession, client: client), "session recreation consumed a command shortcut")
    let rimeAPI = rime_get_api_stdbool().pointee
    expect(!rimeAPI.is_maintenance_mode(), "global sync left librime in maintenance mode")
    expect(
      controller.compositionFinalizationState(rimeAvailable: true).hasSession,
      "global sync did not recreate a Rime session"
    )
    _ = controller.archiveSelectSchema(InputArchive.supportedSchema)
    expect(
      controller.currentOperationSchema() == InputArchive.supportedSchema,
      "global unavailable fixture has no active luna_pinyin schema"
    )
    clearComposition()
    typeCode("nihao")
    let unavailableComposition = controller.compositionFinalizationState(rimeAvailable: true)
    expect(
      !(unavailableComposition.pendingInput ?? "").isEmpty,
      "global unavailable-client fixture needs pending Rime input"
    )
    let unavailableBefore = InputArchiveEngine.shared.contentFreeStatus()
    let insertsBeforeUnavailable = client.inserts
    controller.archiveSetClientForFixture(nil)
    NSApp.squirrelAppDelegate.applyGlobalLifecycle(.syncUserData)
    expect(client.inserts == insertsBeforeUnavailable, "global sync with unavailable client must not invent an insert")
    expect(waitForRimeMaintenance(), "unavailable-client sync maintenance did not finish")
    expect(InputArchiveEngine.shared.waitUntilDrained(timeout: 5), "global-finalization records did not drain")
    controller.archiveSetClientForFixture(client)
    globalFinalizationIdentities = [
      "source_instance_id": rawSource,
      "raw_process_id": rawBefore["process_id"] ?? "",
      "raw_segment_id": rawBefore["segment_id"] ?? "",
      "unavailable_process_id": unavailableBefore["process_id"] ?? "",
      "unavailable_segment_id": unavailableBefore["segment_id"] ?? ""
    ]
  }

  static func runAbsent() {
    let started = InputArchiveClock.now()
    type("ni")
    let elapsed = InputArchiveClock.nanoseconds(from: InputArchiveClock.now() &- started)
    expect(elapsed < 250_000_000, "absent collector blocked input")
    sendKey(49, " ")
  }

  static func runMetadata() {
    clearComposition()
    type("n")
    guard let controller else {
      fail("no controller")
      return
    }
    let source = controller.archiveSessionProperty(InputArchive.propertySource)
    let association = controller.archiveSessionProperty(InputArchive.propertyAssociation)
    expect(!source.isEmpty, "session metadata source missing")
    expect(association == "valid" || association == "invalid", "association seam missing")
    let status = InputArchiveEngine.shared.contentFreeStatus()
    expect(status["metadata_before_engine"] == "true", "metadata was not published before the engine call")
  }

  static func runAssociationFixtures() {
    expect(waitForPolicy("enabled"), "association fixtures need a fresh enabled policy")
    let source = InputArchiveEngine.shared.sourceInstanceId
    let retryObservation: [String: Any] = [
      "schema_id": InputArchive.supportedSchema,
      "source_local_sequence": 900001,
      "observation_kind": "commit_attempt",
      "process_id": "procfixture1",
      "update_id": "upd-fixture-retry",
      "continuity_segment_id": "segfixture1",
      "outcome": "observed_attempt",
      "host_persistence": "unknown",
      "payload": ["text": "INV-EQUAL", "operation": "association_retry"]
    ]
    let first = InputArchiveEngine.shared.admitFixture(retryObservation)
    let retry = InputArchiveEngine.shared.admitFixture(retryObservation)
    let conflict = InputArchiveEngine.shared.admitFixture([
      "schema_id": InputArchive.supportedSchema,
      "source_local_sequence": 900001,
      "observation_kind": "commit_attempt",
      "process_id": "procfixture1",
      "update_id": "upd-fixture-conflict",
      "continuity_segment_id": "segfixture1",
      "outcome": "observed_attempt",
      "host_persistence": "unknown",
      "payload": ["text": "INV-CONFLICT", "operation": "association_conflict"]
    ])
    let missing = InputArchiveEngine.shared.admitFixture([
      "schema_id": InputArchive.supportedSchema,
      "source_local_sequence": 900003,
      "observation_kind": "input_change",
      "process_id": "procfixture2",
      "parent_update_id": "upd-missing-parent",
      "update_id": "upd-child",
      "continuity_segment_id": "segfixture2",
      "outcome": "input_change",
      "payload": ["text": "INV-MISSING", "operation": "association_missing"]
    ])
    let child = InputArchiveEngine.shared.admitFixture([
      "schema_id": InputArchive.supportedSchema,
      "source_local_sequence": 900004,
      "observation_kind": "input_change",
      "process_id": "procfixture3",
      "parent_update_id": "upd-later-parent",
      "update_id": "upd-early-child",
      "continuity_segment_id": "segfixture3",
      "outcome": "input_change",
      "payload": ["text": "INV-ORDER-CHILD", "operation": "association_order"]
    ])
    let parent = InputArchiveEngine.shared.admitFixture([
      "schema_id": InputArchive.supportedSchema,
      "source_local_sequence": 900005,
      "observation_kind": "input_change",
      "process_id": "procfixture3",
      "update_id": "upd-later-parent",
      "continuity_segment_id": "segfixture3",
      "outcome": "input_change",
      "payload": ["text": "INV-ORDER-PARENT", "operation": "association_order"]
    ])
    expect(first.admitted, "association retry original was not queued")
    expect(retry.admitted, "association retry was not queued with the same capture identity")
    expect(conflict.admitted, "association conflict was not queued")
    expect(missing.admitted, "association missing-parent fixture was not queued")
    expect(child.admitted && parent.admitted, "association out-of-order fixtures were not queued")
    expect(InputArchiveEngine.shared.waitUntilDrained(timeout: 5), "association fixtures did not drain")
    associationIdentities = [
      "source_instance_id": source,
      "retry_sequence": "900001",
      "retry_process_id": "procfixture1",
      "retry_update_id": "upd-fixture-retry",
      "conflict_sequence": "900001",
      "missing_sequence": "900003",
      "missing_process_id": "procfixture2",
      "missing_parent_update_id": "upd-missing-parent",
      "missing_update_id": "upd-child",
      "order_process_id": "procfixture3",
      "order_child_sequence": "900004",
      "order_child_update_id": "upd-early-child",
      "order_parent_sequence": "900005",
      "order_parent_update_id": "upd-later-parent"
    ]
  }

  static func runTiming(
    strata: [String] = ["short", "long", "backspace", "retype", "number", "space", "mouse", "paging"],
    pairs: Int = 2000, warmup: Int = 100
  ) {
    expect(waitForPolicy("enabled"), "timing policy not fresh")
    // The engine reports the operation's schema; the eligible fixture schema has
    // to be selected before any measured stratum, otherwise every observation
    // would be ineligible and the capture-on arm would archive nothing.
    selectLuna()
    clearComposition()
    expect(InputArchiveEngine.shared.contentFreeStatus()["queued"] != nil, "engine status unavailable")
    var rows: [[String: Any]] = []
    for stratum in strata {
      for _ in 0..<warmup {
        measurePair(stratum, record: false, into: &rows)
      }
      for pair in 0..<pairs {
        measurePair(stratum, record: true, pair: pair, into: &rows)
      }
    }
    expect(InputArchiveEngine.shared.waitUntilDrained(timeout: 5), "timing observations did not drain")
    if let raw = parse(CommandLine.arguments)["raw"] {
      let data = try? JSONSerialization.data(withJSONObject: ["rows": rows, "content_included": false])
      try? data?.write(to: URL(fileURLWithPath: raw))
    }
  }

  static func measurePair(_ stratum: String, record: Bool, pair: Int = 0, into rows: inout [[String: Any]]) {
    let order = pair % 2 == 0 ? ["off", "on"] : ["on", "off"]
    var samples: [String: UInt64] = [:]
    var captureIdentities: [String: [String: Any]] = [:]
    for arm in order {
      // Equivalent pre-state reset before the measured operation: capture is
      // eligible while the composition is cleared and the stratum pre-state is
      // composed, so neither arm inherits an unobserved prefix. Only the
      // measured operation itself runs with the arm's eligibility applied.
      // Finish the previous arm's deferred panel removal before building this
      // pre-state. Draining after prepare can run that removal against the
      // composition about to be measured.
      drainMainQueue()
      InputArchiveEngine.shared.setMeasurementSuppressed(false)
      clearComposition()
      selectLuna()
      prepare(stratum)
      InputArchiveEngine.shared.setMeasurementSuppressed(arm == "off")
      let beforePanel = NSApp.squirrelAppDelegate.panel?.updateCompletionCount ?? 0
      let beforeStatus = InputArchiveEngine.shared.contentFreeStatus()
      let beforeSequence = Int(beforeStatus["source_local_sequence"] ?? "") ?? 0
      let started = InputArchiveClock.now()
      perform(stratum)
      let returned = InputArchiveClock.now()
      let afterStatus = InputArchiveEngine.shared.contentFreeStatus()
      let afterSequence = Int(afterStatus["source_local_sequence"] ?? "") ?? beforeSequence
      let timing = InputArchiveEngine.shared.lastTiming()
      let panelMoved = (NSApp.squirrelAppDelegate.panel?.updateCompletionCount ?? 0) > beforePanel
      let fullNs = InputArchiveClock.nanoseconds(from: returned &- started)
      let primaryAvailable = timing.primaryEndTicks != 0 && timing.endpoint != "unavailable"
      let primaryNs = primaryAvailable
        ? InputArchiveClock.nanoseconds(from: timing.primaryEndTicks &- timing.entryTicks)
        : 0
      samples[arm] = fullNs
      samples[arm + "_primary"] = primaryNs
      samples[arm + "_primary_available"] = primaryAvailable ? 1 : 0
      samples[arm + "_copy"] = timing.copyNs
      samples[arm + "_admit"] = timing.admissionNs
      samples[arm + "_meta"] = timing.metadataNs
      captureIdentities[arm] = [
        "source_instance_id": afterStatus["source_instance_id"] ?? "",
        "process_id": afterStatus["process_id"] ?? "",
        "sequence_before": beforeSequence,
        "sequence_after": afterSequence
      ]
      if record && arm == "on" {
        _ = panelMoved
        _ = timing
      }
      drainMainQueue()
    }
    if record, let off = samples["off"], let on = samples["on"] {
      rows.append([
        "stratum": stratum,
        "pair": pair,
        "block": pair / 200,
        "order": order,
        "off_ns": off,
        "on_ns": on,
        "delta_ns": Int64(bitPattern: on) &- Int64(bitPattern: off),
        "off_primary_ns": samples["off_primary"] ?? 0,
        "on_primary_ns": samples["on_primary"] ?? 0,
        "primary_available": (samples["on_primary_available"] ?? 0) == 1 && (samples["off_primary_available"] ?? 0) == 1,
        "primary_delta_ns": Int64(bitPattern: samples["on_primary"] ?? 0) &- Int64(bitPattern: samples["off_primary"] ?? 0),
        "copy_ns": samples["on_copy"] ?? 0,
        "admission_ns": samples["on_admit"] ?? 0,
        "metadata_ns": samples["on_meta"] ?? 0,
        "off_capture_identity": captureIdentities["off"] ?? [:],
        "on_capture_identity": captureIdentities["on"] ?? [:],
        "endpoint": (samples["on_primary_available"] ?? 0) == 1 ? "update_call" : "unavailable",
        "event_queue_wait": "unknown",
        "content_included": false
      ])
    }
  }

  static func drainMainQueue() {
    // A real application runs its main queue between input events. Drain queued
    // panel work symmetrically, outside the measured handler/action interval.
    var drained = false
    DispatchQueue.main.async { drained = true }
    let deadline = Date(timeIntervalSinceNow: 1)
    while !drained && Date() < deadline {
      _ = RunLoop.current.run(mode: .default, before: deadline)
    }
    expect(drained, "main queue did not reach the next event boundary")
  }

  static func prepare(_ stratum: String) {
    // The caller has cleared the composition and selected the schema.
    switch stratum {
    case "short", "backspace", "number", "space", "mouse", "paging":
      type("niha")
    case "long":
      type(String(repeating: "n", count: 32))
    case "retype":
      type("niha")
      sendBackspace()
    default:
      break
    }
  }

  static func perform(_ stratum: String) {
    client.reset()
    switch stratum {
    case "short":
      type("o")
    case "long":
      type("i")
    case "backspace":
      sendBackspace()
    case "retype":
      type("o")
    case "number":
      sendKey(19, "2")
    case "space":
      sendKey(49, " ")
    case "mouse":
      _ = controller?.selectCandidate(1)
    case "paging":
      _ = controller?.page(up: false)
    default:
      break
    }
  }

  static func type(_ spelling: String) {
    let codes: [Character: UInt16] = [
      "n": 45, "i": 34, "h": 4, "a": 0, "o": 31
    ]
    for character in spelling {
      sendKey(codes[character] ?? 45, String(character))
    }
  }

  static func sendBackspace() {
    // A real delete event has a character, so production handle reaches processKey.
    // Empty characters are ignored by handle and must not be treated as backspace.
    sendKey(51, "\u{7f}")
  }

  static func sendKey(_ keyCode: UInt16, _ characters: String) {
    let event = keyEvent(keyCode: keyCode, characters: characters, flags: [])
    _ = controller?.handle(event, client: client)
  }

  static func keyEvent(keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: flags,
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: keyCode
    )!
  }

  /// Composes under a locally non-eligible state, becomes eligible part way
  /// through, then commits. The client must still receive the text once; the
  /// archive must not admit the prefix that was never observed.
  /// Composes under a locally non-eligible state, becomes eligible part way
  /// through a composition, then commits. The client must still receive the
  /// text exactly once; the archive must not admit the prefix that was never
  /// observed.
  static func runTransitionEdge() {
    expect(waitForPolicy("enabled"), "transition policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    client.reset()
    let previous = InputArchiveSignals.secureEventInputEnabled
    // An excluded composition is abandoned, then a second composition starts
    // while still ineligible and becomes eligible mid-way at "niha".
    InputArchiveSignals.secureEventInputEnabled = { true }
    typeCode("jiamin")
    clearComposition()
    type("niha")
    let excludedProcess = InputArchiveEngine.shared.processId
    let excludedSegment = InputArchiveEngine.shared.segmentId
    let excludedUpdate = InputArchiveEngine.shared.updateId
    InputArchiveSignals.secureEventInputEnabled = previous
    let cut = InputArchiveEngine.shared.contentFreeStatus()
    type("o")
    sendKey(49, " ")
    let inserts = client.inserts
    expect(inserts.contains { $0.contains("你好") }, "mid-transition commit missing from client")
    expect(inserts.filter { $0.contains("你好") }.count == 1, "mid-transition commit was not inserted exactly once")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    let afterUnobservedCommit = InputArchiveEngine.shared.contentFreeStatus()
    selectLuna()
    clearComposition()
    client.reset()
    typeCode("jiazheng")
    let nextProcess = InputArchiveEngine.shared.processId
    let nextSegment = InputArchiveEngine.shared.segmentId
    let nextUpdate = InputArchiveEngine.shared.updateId
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("甲正") }, "post-transition eligible commit missing from client")
    expect(nextProcess != excludedProcess, "mid-transition eligible composition reused the unobserved process")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    transitionIdentities = [
      "source_instance_id": InputArchiveEngine.shared.sourceInstanceId,
      "excluded_process_id": excludedProcess,
      "excluded_segment_id": excludedSegment,
      "excluded_update_id": excludedUpdate,
      "cut_sequence": cut["source_local_sequence"] ?? "0",
      "unobserved_commit_sequence": afterUnobservedCommit["source_local_sequence"] ?? "0",
      "next_process_id": nextProcess,
      "next_segment_id": nextSegment,
      "next_update_id": nextUpdate,
      "sequence_after": InputArchiveEngine.shared.contentFreeStatus()["source_local_sequence"] ?? "0"
    ]
  }

  /// Finalizes a live composition through deactivation so the stored raw
  /// terminal can be compared with the pages it closes.
  static func runTerminalProvenance() {
    expect(waitForPolicy("enabled"), "terminal policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    client.reset()
    typeCode("jiazheng")
    let before = InputArchiveEngine.shared.contentFreeStatus()
    let source = InputArchiveEngine.shared.sourceInstanceId
    controller?.deactivateServer(client)
    controller?.activateServer(client)
    expect(client.inserts.contains { $0.contains("jiazheng") }, "deactivation raw finalization missing from client")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    terminalProvenanceIdentities = [
      "source_instance_id": source,
      "process_id": before["process_id"] ?? "",
      "segment_id": before["segment_id"] ?? ""
    ]
    clearComposition()
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
  }

  /// An ineligible terminal must close the observed process before the next
  /// eligible composition publishes a new process and update chain.
  static func runExcludedTerminal() {
    expect(waitForPolicy("enabled"), "excluded-terminal policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    client.reset()
    type("ni")
    let excludedProcess = InputArchiveEngine.shared.processId
    let excludedSegment = InputArchiveEngine.shared.segmentId
    let excludedUpdate = InputArchiveEngine.shared.updateId
    expect(InputArchiveEngine.shared.processOpen, "eligible prefix did not open its process")

    InputArchiveSignals.secureEventInputEnabled = { true }
    type("hao")
    sendKey(49, " ")
    let processOpenAfterExcludedTerminal = InputArchiveEngine.shared.processOpen
    let afterTerminal = InputArchiveEngine.shared.contentFreeStatus()
    expect(!processOpenAfterExcludedTerminal, "excluded terminal left its process open")
    expect(
      client.inserts.filter { $0.contains("你好") }.count == 1,
      "excluded terminal changed client commit count"
    )

    InputArchiveSignals.secureEventInputEnabled = { false }
    type("n")
    let nextProcess = InputArchiveEngine.shared.processId
    let nextUpdate = InputArchiveEngine.shared.updateId
    let nextParentUpdate = InputArchiveEngine.shared.parentUpdateId ?? ""
    expect(nextProcess != excludedProcess, "next eligible composition reused excluded process identity")
    expect(nextUpdate != excludedUpdate, "next eligible composition reused excluded update identity")
    type("ihao")
    sendKey(49, " ")
    expect(InputArchiveEngine.shared.waitUntilDrained(timeout: 3), "excluded-terminal observations did not drain")

    excludedTerminalIdentities = [
      "source_instance_id": InputArchiveEngine.shared.sourceInstanceId,
      "excluded_process_id": excludedProcess,
      "excluded_segment_id": excludedSegment,
      "excluded_update_id": excludedUpdate,
      "exclusion_cut_sequence": afterTerminal["source_local_sequence"] ?? "0",
      "next_process_id": nextProcess,
      "next_update_id": nextUpdate,
      "next_parent_update_id": nextParentUpdate,
      "sequence_after": InputArchiveEngine.shared.contentFreeStatus()["source_local_sequence"] ?? "0"
    ]
  }

  static func runSchemaGate() {
    expect(waitForPolicy("enabled"), "schema gate policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    typeCode("jiazheng")
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("甲正") }, "eligible luna commit missing from client")
    selectOtherSchema()
    clearComposition()
    client.reset()
    typeCode("jiachi")
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("甲斥") }, "excluded schema commit missing from client")
    client.reset()
    typeCode("jryuan")
    controller?.commitComposition(client)
    expect(client.inserts.contains { $0.contains("jryuan") }, "excluded raw finalization missing from client")
    selectLuna()
    let previous = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { true }
    client.reset()
    typeCode("jiamin")
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("甲敏") }, "sensitive commit missing from client")
    InputArchiveSignals.secureEventInputEnabled = previous
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
  }

  /// Idle, unavailable, uninserted-commit, and equal-text controls on the
  /// production controller. Identities are queried later; this method does not
  /// decide the archive result from a local boolean.
  static func runTerminalGates() {
    expect(waitForPolicy("enabled"), "terminal-gates policy did not become effective")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("terminal-gates controller unavailable")
      return
    }
    selectLuna()
    clearComposition()
    client.reset()
    InputArchiveEngine.shared.noteContinuityCut("deactivation")
    let idlePending = controller.compositionFinalizationState(rimeAvailable: true).pendingInput ?? ""
    expect(idlePending.isEmpty, "idle control still has pending input")
    let idleProcess = InputArchiveEngine.shared.processId
    let idleSequence = InputArchiveEngine.shared.contentFreeStatus()["source_local_sequence"] ?? "0"
    let insertsBeforeIdle = client.inserts
    controller.commitComposition(client)
    controller.deactivateServer(client)
    controller.activateServer(client)
    expect(client.inserts == insertsBeforeIdle, "idle deactivation inserted text")
    expect(!InputArchiveEngine.shared.processOpen, "idle deactivation left a process open")
    let idleSequenceAfter = InputArchiveEngine.shared.contentFreeStatus()["source_local_sequence"] ?? "0"
    expect(idleSequenceAfter == idleSequence, "idle deactivation advanced the capture sequence")

    selectLuna()
    clearComposition()
    client.reset()
    typeCode("nihao")
    let unavailablePending = controller.compositionFinalizationState(rimeAvailable: true).pendingInput ?? ""
    expect(!unavailablePending.isEmpty, "unavailable control has no pending input")
    expect(InputArchiveEngine.shared.processOpen, "unavailable control did not observe its composition")
    let unavailableProcess = InputArchiveEngine.shared.processId
    let unavailableSegment = InputArchiveEngine.shared.segmentId
    let unavailableSchema = controller.currentOperationSchema()
    let insertsBeforeUnavailable = client.inserts
    controller.archiveSetClientForFixture(nil)
    controller.commitComposition(NSObject())
    expect(client.inserts == insertsBeforeUnavailable, "unavailable terminal invented an insert")
    controller.archiveSetClientForFixture(client)
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)

    InputArchiveEngine.shared.noteContinuityCut("deactivation")
    selectOtherSchema()
    clearComposition()
    client.reset()
    typeCode("jiachi")
    let otherSchema = controller.currentOperationSchema()
    expect(otherSchema == "other_schema", "non-Luna control did not select other_schema")
    let otherProcess = InputArchiveEngine.shared.processId
    let insertsBeforeOther = client.inserts
    controller.archiveSetClientForFixture(nil)
    controller.commitComposition(NSObject())
    expect(client.inserts == insertsBeforeOther, "non-Luna unavailable terminal invented an insert")
    controller.archiveSetClientForFixture(client)
    InputArchiveEngine.shared.noteContinuityCut("deactivation")
    let unknownProcess = InputArchiveEngine.shared.processId
    InputArchiveEngine.shared.recordUnavailable(schema: "")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)

    selectLuna()
    clearComposition()
    controller.archiveSetClientForFixture(client)
    client.reset()
    typeCode("nihao")
    let insertedProcess = InputArchiveEngine.shared.processId
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("你好") }, "inserted commit missing from client")
    let insertedSequence = InputArchiveEngine.shared.contentFreeStatus()["source_local_sequence"] ?? "0"
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)

    clearComposition()
    client.reset()
    typeCode("jiazheng")
    expect(InputArchiveEngine.shared.processOpen, "uninserted commit did not observe its composition")
    let uninsertedProcess = InputArchiveEngine.shared.processId
    let uninsertedSegment = InputArchiveEngine.shared.segmentId
    let insertsBeforeUninserted = client.inserts
    controller.archiveSetClientForFixture(nil)
    let space = keyEvent(keyCode: 49, characters: " ", flags: [])
    _ = controller.handle(space, client: nil)
    expect(client.inserts == insertsBeforeUninserted, "uninserted commit wrote host text")
    controller.archiveSetClientForFixture(client)
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)

    clearComposition()
    client.reset()
    typeCode("nihao")
    let equalFirstProcess = InputArchiveEngine.shared.processId
    sendKey(49, " ")
    clearComposition()
    typeCode("nihao")
    let equalSecondProcess = InputArchiveEngine.shared.processId
    sendKey(49, " ")
    expect(equalFirstProcess != equalSecondProcess, "equal-text compositions reused one process")
    expect(client.inserts.filter { $0.contains("你好") }.count >= 2, "equal-text commits were not inserted twice")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)

    terminalGateIdentities = [
      "source_instance_id": InputArchiveEngine.shared.sourceInstanceId,
      "idle_process_id": idleProcess,
      "idle_sequence": idleSequence,
      "unavailable_process_id": unavailableProcess,
      "unavailable_segment_id": unavailableSegment,
      "unavailable_schema": unavailableSchema,
      "other_schema": otherSchema,
      "other_process_id": otherProcess,
      "unknown_process_id": unknownProcess,
      "inserted_process_id": insertedProcess,
      "inserted_sequence": insertedSequence,
      "uninserted_process_id": uninsertedProcess,
      "uninserted_segment_id": uninsertedSegment,
      "equal_first_process_id": equalFirstProcess,
      "equal_second_process_id": equalSecondProcess,
      "sequence_after": InputArchiveEngine.shared.contentFreeStatus()["source_local_sequence"] ?? "0"
    ]
    runEmptyBoundaries()
    runPanelHideLifecycle()
  }

  static func runPanelHideLifecycle() {
    guard let controller, let panel = NSApp.squirrelAppDelegate.panel else {
      fail("panel lifecycle control unavailable")
      return
    }
    selectLuna()
    clearComposition()
    type("ni")
    expect(panel.isVisible, "panel lifecycle positive control did not show")
    sendKey(49, " ")
    expect(!panel.isVisible || (panel.contentView?.isHidden == true && panel.ignoresMouseEvents),
           "committed panel still exposes stale content or hit targets")
    type("ni")
    drainMainQueue()
    expect(panel.isVisible && panel.contentView?.isHidden == false && !panel.ignoresMouseEvents,
           "a stale hide removed the next composition panel")
    sendKey(49, " ")
    drainMainQueue()
    expect(!panel.isVisible, "commit left its panel visible after the next main-queue turn")
    type("ni")
    controller.deactivateServer(client)
    expect(!panel.isVisible, "deactivation did not synchronously hide the panel")
    drainMainQueue()
    expect(!panel.isVisible, "deactivation left queued panel work visible")
    controller.activateServer(client)
  }

  static func runEmptyBoundaries() {
    expect(waitForPolicy("enabled"), "empty-boundary policy not effective")
    let previousSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSignal }
    let engine = InputArchiveEngine.shared
    selectLuna()
    clearComposition()
    engine.noteContinuityCut("deactivation")
    client.reset()
    let idleSequence = engine.contentFreeStatus()["source_local_sequence"] ?? ""
    sendKey(53, "\u{1b}")
    expect(!engine.processOpen, "idle Escape opened a phantom process")
    expect(engine.contentFreeStatus()["source_local_sequence"] == idleSequence,
           "idle Escape admitted an observation")
    emptyBoundaryIdentities["idle"] = [
      "source_instance_id": engine.sourceInstanceId, "process_id": engine.processId,
      "sequence_before": idleSequence,
      "sequence_after": engine.contentFreeStatus()["source_local_sequence"] ?? ""
    ]

    for boundary in ["backspace", "ineligible_escape"] {
      clearComposition()
      engine.noteContinuityCut("deactivation")
      type("n")
      expect(engine.processOpen, "empty-boundary control did not open a process")
      let oldProcess = engine.processId
      let oldUpdate = engine.updateId
      if boundary == "backspace" {
        sendBackspace()
      } else {
        InputArchiveSignals.secureEventInputEnabled = { true }
        sendKey(53, "\u{1b}")
        InputArchiveSignals.secureEventInputEnabled = { false }
      }
      expect(controller?.compositionFinalizationState(rimeAvailable: true).pendingInput?.isEmpty != false,
             "boundary did not empty actual librime composition")
      expect(!engine.processOpen, "\(boundary) left the old process open")
      let cutSequence = engine.contentFreeStatus()["source_local_sequence"] ?? ""
      type("n")
      expect(engine.processId != oldProcess, "\(boundary) reused the old process")
      expect(engine.updateId != oldUpdate, "\(boundary) reused the old update")
      emptyBoundaryIdentities[boundary] = [
        "source_instance_id": engine.sourceInstanceId, "old_process_id": oldProcess,
        "old_update_id": oldUpdate, "cut_sequence": cutSequence,
        "next_process_id": engine.processId, "next_update_id": engine.updateId
      ]
    }
    expect(client.inserts.isEmpty, "empty-boundary controls inserted text")
    clearComposition()
    expect(engine.waitUntilDrained(timeout: 3), "empty-boundary records did not drain")
  }

  static func runPauseBaseline() {
    expect(waitForPolicy("enabled"), "pause baseline policy did not become effective")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    client.reset()
    typeCode("jiazheng")
    let process = InputArchiveEngine.shared.processId
    let segment = InputArchiveEngine.shared.segmentId
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("甲正") }, "pause baseline commit missing from client")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    let status = InputArchiveEngine.shared.contentFreeStatus()
    policyIdentities = [
      "role": "baseline",
      "source_instance_id": InputArchiveEngine.shared.sourceInstanceId,
      "process_id": process,
      "segment_id": segment,
      "sequence_after": status["source_local_sequence"] ?? "0",
      "observed_desired": status["observed_desired"] ?? "",
      "fresh": status["fresh"] ?? ""
    ]
  }

  static func runPauseLocal() {
    expect(waitForPolicy("paused"), "pause was not locally observed")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    client.reset()
    let before = InputArchiveEngine.shared.contentFreeStatus()
    typeCode("jiamin")
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("甲敏") }, "paused input did not reach the client")
    expect(before["observed_desired"] == "paused" && before["fresh"] == "true", "pause local status was not fresh")
    let after = InputArchiveEngine.shared.contentFreeStatus()
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    policyIdentities = [
      "role": "paused",
      "source_instance_id": InputArchiveEngine.shared.sourceInstanceId,
      "process_id": before["process_id"] ?? "",
      "segment_id": before["segment_id"] ?? "",
      "sequence_before": before["source_local_sequence"] ?? "0",
      "sequence_after": after["source_local_sequence"] ?? "0",
      "observed_desired": before["observed_desired"] ?? "",
      "fresh": before["fresh"] ?? ""
    ]
  }

  static func runResumeLocal() {
    expect(waitForPolicy("enabled"), "resume was not locally observed")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    selectLuna()
    clearComposition()
    client.reset()
    typeCode("nihao")
    let process = InputArchiveEngine.shared.processId
    let segment = InputArchiveEngine.shared.segmentId
    sendKey(49, " ")
    expect(client.inserts.contains { $0.contains("你好") }, "resumed commit missing from client")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    let status = InputArchiveEngine.shared.contentFreeStatus()
    policyIdentities = [
      "role": "resumed",
      "source_instance_id": InputArchiveEngine.shared.sourceInstanceId,
      "process_id": process,
      "segment_id": segment,
      "sequence_after": status["source_local_sequence"] ?? "0",
      "observed_desired": status["observed_desired"] ?? "",
      "fresh": status["fresh"] ?? ""
    ]
  }

  static func runQueueSaturate() {
    selectLuna()
    clearComposition()
    client.reset()
    let started = InputArchiveClock.now()
    for _ in 0..<280 {
      type("n")
    }
    let elapsed = InputArchiveClock.nanoseconds(from: InputArchiveClock.now() &- started)
    expect(elapsed < 8_000_000_000, "queue saturation blocked input")
    let status = InputArchiveEngine.shared.contentFreeStatus()
    expect(status["content_included"] == "false", "queue saturation status exposed content")
    expect(!client.marked.isEmpty || !client.inserts.isEmpty, "queue saturation produced no client update")
    queueSaturationStatus = [
      "known_dropped": status["known_dropped"] ?? "0",
      "known_refused": status["known_refused"] ?? "0",
      "content_included": "false"
    ]
  }

  static func typeCode(_ spelling: String) {
    let codes: [Character: UInt16] = [
      "j": 38, "i": 34, "a": 0, "z": 6, "h": 4, "e": 14, "n": 45, "g": 5,
      "c": 8, "r": 15, "y": 16, "u": 32
    ]
    for character in spelling {
      sendKey(codes[character] ?? 45, String(character))
    }
  }

  // MARK: - AC-203 timing scenarios

  static func timingStatus() -> [String: String] {
    InputArchiveEngine.shared.contentFreeStatus()
  }

  static func sequenceValue(_ status: [String: String]) -> Int {
    Int(status["source_local_sequence"] ?? "") ?? -1
  }

  static func counterValue(_ status: [String: String], _ key: String) -> Int {
    Int(status[key] ?? "") ?? -1
  }

  static func writeMarker(_ path: String, _ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    try? data.write(to: URL(fileURLWithPath: path), options: [.withoutOverwriting])
  }

  static func waitForFile(_ path: String, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if FileManager.default.fileExists(atPath: path) { return true }
      Thread.sleep(forTimeInterval: 0.005)
    }
    return FileManager.default.fileExists(atPath: path)
  }

  static func runTimingBarrier(_ arguments: [String: String]) {
    expect(waitForPolicy("enabled"), "timing barrier policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("timing barrier controller unavailable")
      return
    }
    let heldPath = arguments["barrier-held"] ?? ""
    let releasePath = arguments["barrier-release"] ?? ""
    expect(!heldPath.isEmpty && !releasePath.isEmpty, "timing barrier paths missing")
    selectLuna()
    clearComposition()
    client.reset()
    let beforeStatus = timingStatus()
    let beforeTicks = InputArchiveClock.now()
    let beforeRecords = counterValue(beforeStatus, "timing_records")
    var actionId = ""
    var markedTicks: UInt64 = 0
    client.markedTextBarrier = {
      let status = timingStatus()
      actionId = status["current_action_id"] ?? ""
      markedTicks = client.markedTicks.last ?? 0
      writeMarker(heldPath, [
        "action_id": actionId,
        "source_instance_id": beforeStatus["source_instance_id"] ?? "",
        "sequence_before": beforeStatus["source_local_sequence"] ?? "",
        "timing_records_before": beforeRecords,
        "before_ticks": InputArchiveTimingConversion.timestamp(beforeTicks) ?? 0,
        "marked_ticks": InputArchiveTimingConversion.timestamp(markedTicks) ?? 0,
        "endpoint_before_release": status["endpoint"] ?? "",
        "content_included": false
      ])
      expect(waitForFile(releasePath, timeout: 10), "timing barrier was not released")
    }
    let handled = controller.handle(keyEvent(keyCode: 45, characters: "n", flags: []), client: client)
    let afterTicks = InputArchiveClock.now()
    let afterStatus = timingStatus()
    expect(handled, "timing barrier key was not handled")
    expect(!actionId.isEmpty, "timing barrier captured no action identity")
    expect(actionId == afterStatus["last_action_id"], "timing barrier action identity did not complete")
    expect(counterValue(afterStatus, "timing_records") == beforeRecords + 1, "timing barrier did not admit exactly one record")
    expect(InputArchiveEngine.shared.waitUntilDrained(timeout: 5), "timing barrier record did not drain")
    timingBarrier = [
      "action_id": actionId,
      "source_instance_id": afterStatus["source_instance_id"] ?? "",
      "sequence_before": beforeStatus["source_local_sequence"] ?? "",
      "sequence_after": afterStatus["source_local_sequence"] ?? "",
      "timing_records_before": beforeRecords,
      "timing_records_after": counterValue(afterStatus, "timing_records"),
      "before_ticks": InputArchiveTimingConversion.timestamp(beforeTicks) ?? 0,
      "marked_ticks": InputArchiveTimingConversion.timestamp(markedTicks) ?? 0,
      "after_ticks": InputArchiveTimingConversion.timestamp(afterTicks) ?? 0,
      "endpoint": afterStatus["endpoint"] ?? "",
      "content_included": false
    ]
    clearComposition()
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
  }

  static func timingCase(_ name: String, _ body: () -> Void) -> [String: Any] {
    let before = timingStatus()
    let insertsBefore = client.inserts.count
    body()
    let after = timingStatus()
    return [
      "case": name,
      "source_instance_id": after["source_instance_id"] ?? "",
      "sequence_before": before["source_local_sequence"] ?? "",
      "sequence_after": after["source_local_sequence"] ?? "",
      "action_id": after["last_action_id"] ?? "",
      "timing_records_before": counterValue(before, "timing_records"),
      "timing_records_after": counterValue(after, "timing_records"),
      "refused_gate_before": counterValue(before, "timing_refused_gate"),
      "refused_gate_after": counterValue(after, "timing_refused_gate"),
      "refused_no_process_before": counterValue(before, "timing_refused_no_process"),
      "refused_no_process_after": counterValue(after, "timing_refused_no_process"),
      "refused_no_observation_before": counterValue(before, "timing_refused_no_observation"),
      "refused_no_observation_after": counterValue(after, "timing_refused_no_observation"),
      "unknown_endpoint_before": counterValue(before, "timing_unknown_endpoint"),
      "unknown_endpoint_after": counterValue(after, "timing_unknown_endpoint"),
      "inserts_added": client.inserts.count - insertsBefore,
      "content_included": false
    ]
  }

  static func runTimingEndpoints() {
    expect(waitForPolicy("enabled"), "timing endpoints policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("timing endpoints controller unavailable")
      return
    }
    selectLuna()
    clearComposition()
    client.reset()

    timingEndpoints["panel"] = timingCase("panel_endpoint") {
      type("n")
    }

    // The candidate panel is temporarily absent for this key, so the marked-text
    // call is the last update call the action actually completes.
    type("n")
    let panel = NSApp.squirrelAppDelegate.panel
    NSApp.squirrelAppDelegate.panel = nil
    timingEndpoints["marked_text"] = timingCase("marked_text_endpoint") {
      type("i")
    }
    NSApp.squirrelAppDelegate.panel = panel
    expect(NSApp.squirrelAppDelegate.panel != nil, "panel control was not restored")
    clearComposition()

    type("nihao")
    timingEndpoints["commit"] = timingCase("commit_action") {
      sendKey(49, " ")
    }
    expect(client.inserts.filter { $0.contains("你好") }.count == 1, "commit endpoint case did not insert once")
    clearComposition()

    typeCode("jiazheng")
    timingEndpoints["raw"] = timingCase("raw_finalization") {
      controller.commitComposition(client)
    }
    expect(client.inserts.filter { $0.contains("jiazheng") }.count == 1, "raw endpoint case did not insert once")
    clearComposition()

    type("ni")
    timingEndpoints["command"] = timingCase("command_shortcut") {
      let command = keyEvent(keyCode: 0, characters: "a", flags: .command)
      let handled = controller.handle(command, client: client)
      expect(!handled, "command shortcut was consumed")
    }
    clearComposition()

    timingEndpoints["idle"] = timingCase("idle_empty") {
      sendKey(53, "\u{1b}")
    }

    typeCode("nihao")
    timingEndpoints["unavailable"] = timingCase("unavailable_client") {
      controller.archiveSetClientForFixture(nil)
      controller.commitComposition(NSObject())
      controller.archiveSetClientForFixture(client)
    }
    expect((timingEndpoints["unavailable"] as? [String: Any])?["inserts_added"] as? Int == 0,
           "unavailable endpoint case invented an insert")
    clearComposition()
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 5)
  }

  static func runTimingIdentities() {
    expect(waitForPolicy("enabled"), "timing identities policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("timing identities controller unavailable")
      return
    }
    selectLuna()
    clearComposition()
    client.reset()

    var identities: [String: Any] = ["content_included": false]
    type("nihao")
    identities["equal_first"] = timingCase("equal_first") {
      sendKey(49, " ")
    }
    clearComposition()
    type("nihao")
    identities["equal_second"] = timingCase("equal_second") {
      sendKey(49, " ")
    }
    expect(client.inserts.filter { $0.contains("你好") }.count == 2, "equal-text commits were not inserted twice")
    clearComposition()

    // A commit that closes a process while the action continues in a
    // replacement process: the production terminal admission and the real
    // nested handler observation must not attach the old commit to the new
    // process. This is a seam-level control around the production paths.
    clearComposition()
    client.reset()
    type("ni")
    let replacementBefore = timingStatus()
    let engine = InputArchiveEngine.shared
    engine.beginAction("key_handler", eventTimestamp: nil)
    engine.notePendingOperation("key_update")
    engine.recordCommit("fixture", schema: InputArchive.supportedSchema)
    let replacementHandled = controller.handle(keyEvent(keyCode: 45, characters: "n", flags: []), client: client)
    engine.finishAction()
    let replacementAfter = timingStatus()
    expect(replacementHandled, "replacement-process control key was not handled")
    expect(replacementAfter["action_depth"] == "0", "replacement-process control depth did not return to zero")
    identities["replacement"] = [
      "action_id": replacementAfter["last_action_id"] ?? "",
      "source_instance_id": replacementAfter["source_instance_id"] ?? "",
      "sequence_before": replacementBefore["source_local_sequence"] ?? "",
      "sequence_after": replacementAfter["source_local_sequence"] ?? "",
      "process_before": replacementBefore["process_id"] ?? "",
      "process_after": replacementAfter["process_id"] ?? "",
      "content_included": false
    ]

    typeCode("jiazheng")
    let beforeRaw = timingStatus()
    controller.deactivateServer(client)
    controller.activateServer(client)
    let afterRaw = timingStatus()
    identities["raw"] = [
      "source_instance_id": afterRaw["source_instance_id"] ?? "",
      "sequence_before": beforeRaw["source_local_sequence"] ?? "",
      "sequence_after": afterRaw["source_local_sequence"] ?? "",
      "action_id": afterRaw["last_action_id"] ?? "",
      "process_before": beforeRaw["process_id"] ?? "",
      "process_after": afterRaw["process_id"] ?? "",
      "segment_before": beforeRaw["segment_id"] ?? "",
      "segment_after": afterRaw["segment_id"] ?? ""
    ]
    identities["next_key"] = timingCase("next_key_after_raw") {
      type("n")
    }
    clearComposition()

    let beforeRetarget = timingStatus()
    client.bundle = "com.ac203.other"
    let retarget = timingCase("retarget") {
      type("h")
    }
    client.bundle = "com.ac189.fixture"
    let afterRetarget = timingStatus()
    identities["retarget"] = retarget.merging([
      "source_instance_id": afterRetarget["source_instance_id"] ?? "",
      "segment_before": beforeRetarget["segment_id"] ?? "",
      "segment_after": afterRetarget["segment_id"] ?? ""
    ]) { _, new in new }
    clearComposition()
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 5)
    timingIdentities = identities
  }

  static func runTimingNumeric() {
    let timebase = InputArchiveClock.timebase
    var synthetic = mach_timebase_info_data_t()
    synthetic.numer = UInt32.max
    synthetic.denom = 1
    let normal = InputArchiveTimingConversion.interval(start: 24_000, end: 48_000, timebase: timebase)
    let expected = InputArchiveTimingConversion.nanoseconds(ticks: 24_000, timebase: timebase)
    let overflow = InputArchiveTimingConversion.interval(start: 1, end: UInt64.max, timebase: synthetic)
    let zeroLength = InputArchiveTimingConversion.interval(start: 100, end: 100, timebase: timebase)
    let nonmonotone = InputArchiveTimingConversion.interval(start: 200, end: 100, timebase: timebase)
    let absentStart = InputArchiveTimingConversion.interval(start: 0, end: 100, timebase: timebase)
    let unrepresentable = InputArchiveTimingConversion.timestamp(UInt64.max)

    var validFrame = InputArchiveActionFrame(actionId: "actnumeric1", action: "key_handler", entryTicks: 1_000)
    validFrame.markedTextTicks = 1_200
    validFrame.panelUpdateTicks = 1_300
    validFrame.observedProcessId = "procnumeric1"
    validFrame.observedSegmentId = "segnumeric1"
    let validObject = InputArchiveFrontendTimingV1.object(
      frame: validFrame,
      sourceInstanceId: "srcnumeric1",
      processId: "procnumeric1",
      operation: "key_update"
    )
    var unknownFrame = InputArchiveActionFrame(actionId: "actnumeric2", action: "raw_finalization", entryTicks: 2_000)
    unknownFrame.commitStartTicks = 2_100
    unknownFrame.commitEndTicks = 2_150
    unknownFrame.observedProcessId = "procnumeric2"
    let unknownObject = InputArchiveFrontendTimingV1.object(
      frame: unknownFrame,
      sourceInstanceId: "srcnumeric1",
      processId: "procnumeric2",
      operation: "raw_finalization"
    )
    var invalidFrame = InputArchiveActionFrame(actionId: "actnumeric3", action: "key_handler", entryTicks: 3_000)
    invalidFrame.panelUpdateTicks = 2_900
    invalidFrame.observedProcessId = "procnumeric3"
    let invalidObject = InputArchiveFrontendTimingV1.object(
      frame: invalidFrame,
      sourceInstanceId: "srcnumeric1",
      processId: "procnumeric3",
      operation: "key_update"
    )
    var missingEntryFrame = InputArchiveActionFrame(actionId: "actnumeric4", action: "key_handler", entryTicks: 0)
    missingEntryFrame.panelUpdateTicks = 500
    missingEntryFrame.observedProcessId = "procnumeric4"
    let missingEntryObject = InputArchiveFrontendTimingV1.object(
      frame: missingEntryFrame,
      sourceInstanceId: "srcnumeric1",
      processId: "procnumeric4",
      operation: "key_update"
    )

    timingNumeric = [
      "normal_ns": normal ?? 0,
      "expected_ns": expected ?? 0,
      "normal_matches": normal == expected && normal != nil,
      "overflow_rejected": overflow == nil,
      "zero_length_rejected": zeroLength == nil,
      "nonmonotone_rejected": nonmonotone == nil,
      "absent_start_rejected": absentStart == nil,
      "unrepresentable_rejected": unrepresentable == nil,
      "valid_version": validObject?["version"] as? Int ?? 0,
      "valid_validity": validObject?["validity"] as? String ?? "",
      "valid_endpoint": validObject?["endpoint"] as? String ?? "",
      "valid_duration": validObject?["duration_ns"] as? UInt64 ?? 0,
      "valid_expected_duration": InputArchiveTimingConversion.nanoseconds(ticks: 300, timebase: timebase) ?? 0,
      "valid_update_calls": (validObject?["update_calls"] as? [Any])?.count ?? 0,
      "unknown_validity": unknownObject?["validity"] as? String ?? "",
      "unknown_reason": unknownObject?["unknown_reason"] as? String ?? "",
      "unknown_has_duration": unknownObject?["duration_ns"] != nil,
      "unknown_commit_validity": ((unknownObject?["commit_call"] as? [String: Any])?["validity"] as? String) ?? "",
      "invalid_validity": invalidObject?["validity"] as? String ?? "",
      "invalid_reason": invalidObject?["unknown_reason"] as? String ?? "",
      "invalid_has_duration": invalidObject?["duration_ns"] != nil,
      "missing_entry_validity": missingEntryObject?["validity"] as? String ?? "",
      "missing_entry_reason": missingEntryObject?["unknown_reason"] as? String ?? "",
      "missing_entry_has_duration": missingEntryObject?["duration_ns"] != nil,
      "content_included": false
    ]
    expect(normal == expected && normal != nil, "normal timing conversion did not match its own nanoseconds")
    expect(overflow == nil && zeroLength == nil && nonmonotone == nil && absentStart == nil,
           "a malformed timing interval was not rejected")
    expect(validObject?["validity"] as? String == "valid", "valid timing frame was not valid")
    expect(unknownObject?["validity"] as? String == "unknown", "commit-only frame was not unknown")
    expect(invalidObject?["validity"] as? String == "invalid", "nonmonotone frame was not invalid")
    expect(missingEntryObject?["validity"] as? String == "invalid"
             && missingEntryObject?["unknown_reason"] as? String == "missing_entry",
           "absent entry frame was not rejected")
  }

  static func runTimingNested() {
    expect(waitForPolicy("enabled"), "timing nested policy not fresh")
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("timing nested controller unavailable")
      return
    }
    let engine = InputArchiveEngine.shared
    var report: [String: Any] = ["content_included": false]

    selectLuna()
    clearComposition()
    client.reset()
    let beforeKey = timingStatus()
    engine.beginAction("key_handler", eventTimestamp: nil)
    engine.notePendingOperation("key_update")
    // The nested entry is a real production handler invocation. It must fold
    // into the owning action instead of minting a second sample.
    let handled = controller.handle(keyEvent(keyCode: 45, characters: "n", flags: []), client: client)
    engine.finishAction()
    let afterKey = timingStatus()
    expect(handled, "nested production key was not handled")
    expect(afterKey["action_depth"] == "0", "nested action depth did not return to zero")
    expect(counterValue(afterKey, "timing_nested_actions") == counterValue(beforeKey, "timing_nested_actions") + 1,
           "nested action was not counted exactly once")
    expect(counterValue(afterKey, "timing_records") == counterValue(beforeKey, "timing_records") + 1,
           "nested key control did not admit exactly one timing record")
    report["key"] = [
      "action_id": afterKey["last_action_id"] ?? "",
      "source_instance_id": afterKey["source_instance_id"] ?? "",
      "sequence_before": beforeKey["source_local_sequence"] ?? "",
      "sequence_after": afterKey["source_local_sequence"] ?? "",
      "timing_records_before": counterValue(beforeKey, "timing_records"),
      "timing_records_after": counterValue(afterKey, "timing_records"),
      "nested_actions_before": counterValue(beforeKey, "timing_nested_actions"),
      "nested_actions_after": counterValue(afterKey, "timing_nested_actions"),
      "content_included": false
    ]
    clearComposition()
    _ = engine.waitUntilDrained(timeout: 5)

    // A nested raw finalization/deactivation inside the owning action must fold
    // into it: one record, the owner's operation, and the nested commit call.
    clearComposition()
    client.reset()
    typeCode("jiazheng")
    let beforeRaw = timingStatus()
    engine.beginAction("key_handler", eventTimestamp: nil)
    engine.notePendingOperation("key_update")
    controller.deactivateServer(client)
    engine.finishAction()
    controller.activateServer(client)
    let afterRaw = timingStatus()
    expect(client.inserts.filter { $0.contains("jiazheng") }.count == 1,
           "nested raw finalization did not insert exactly once")
    expect(counterValue(afterRaw, "timing_nested_actions") == counterValue(beforeRaw, "timing_nested_actions") + 1,
           "nested raw finalization was not counted exactly once")
    expect(counterValue(afterRaw, "timing_records") == counterValue(beforeRaw, "timing_records") + 1,
           "nested raw finalization did not admit exactly one timing record")
    report["raw"] = [
      "action_id": afterRaw["last_action_id"] ?? "",
      "source_instance_id": afterRaw["source_instance_id"] ?? "",
      "sequence_before": beforeRaw["source_local_sequence"] ?? "",
      "sequence_after": afterRaw["source_local_sequence"] ?? "",
      "timing_records_before": counterValue(beforeRaw, "timing_records"),
      "timing_records_after": counterValue(afterRaw, "timing_records"),
      "nested_actions_before": counterValue(beforeRaw, "timing_nested_actions"),
      "nested_actions_after": counterValue(afterRaw, "timing_nested_actions"),
      "content_included": false
    ]
    timingNested = report
    clearComposition()
    _ = engine.waitUntilDrained(timeout: 5)
  }

  static func runTimingExclusions(phase: String) {
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard controller != nil else {
      fail("timing exclusions controller unavailable")
      return
    }
    var report: [String: Any] = ["phase": phase, "content_included": false]
    switch phase {
    case "baseline":
      expect(waitForPolicy("enabled"), "baseline policy not fresh")
      selectLuna()
      clearComposition()
      client.reset()
      report["baseline"] = timingCase("baseline") { type("n") }
    case "paused":
      expect(waitForPolicy("paused"), "pause was not locally observed")
      selectLuna()
      clearComposition()
      client.reset()
      let insertsBefore = client.inserts.count
      report["paused"] = timingCase("paused") {
        typeCode("jiamin")
        sendKey(49, " ")
      }
      expect(client.inserts.count > insertsBefore, "paused phase did not deliver committed text")
    case "resumed":
      expect(waitForPolicy("enabled"), "resume was not locally observed")
      selectLuna()
      clearComposition()
      client.reset()
      report["resumed"] = timingCase("resumed") { type("n") }
    case "secure":
      expect(waitForPolicy("enabled"), "secure phase policy not fresh")
      selectLuna()
      clearComposition()
      client.reset()
      let insertsBefore = client.inserts.count
      InputArchiveSignals.secureEventInputEnabled = { true }
      report["secure"] = timingCase("secure") {
        typeCode("jiamin")
        sendKey(49, " ")
      }
      InputArchiveSignals.secureEventInputEnabled = { false }
      expect(client.inserts.count > insertsBefore, "secure phase did not deliver committed text")
      clearComposition()
      report["healthy"] = timingCase("healthy_after_secure") { type("n") }
    case "schema":
      expect(waitForPolicy("enabled"), "schema phase policy not fresh")
      selectLuna()
      clearComposition()
      client.reset()
      selectOtherSchema()
      let insertsBefore = client.inserts.count
      report["other_schema"] = timingCase("other_schema") {
        typeCode("jiachi")
        sendKey(49, " ")
      }
      expect(client.inserts.count > insertsBefore, "other-schema phase did not deliver committed text")
      clearComposition()
      selectLuna()
      report["healthy"] = timingCase("healthy_after_schema") { type("n") }
    case "stale":
      let deadline = Date().addingTimeInterval(5)
      var fresh = timingStatus()["fresh"] ?? "unknown"
      while fresh == "true" && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
        fresh = timingStatus()["fresh"] ?? "unknown"
      }
      report["fresh_before"] = fresh
      selectLuna()
      clearComposition()
      client.reset()
      let insertsBefore = client.inserts.count
      report["stale"] = timingCase("stale_policy") {
        typeCode("jiazheng")
        sendKey(49, " ")
      }
      expect(client.inserts.count > insertsBefore, "stale-policy phase did not deliver committed text")
    default:
      fail("unknown timing exclusion phase \(phase)")
    }
    let after = timingStatus()
    report["source_instance_id"] = after["source_instance_id"] ?? ""
    report["sequence_after"] = after["source_local_sequence"] ?? ""
    report["observed_desired"] = after["observed_desired"] ?? ""
    report["fresh"] = after["fresh"] ?? ""
    report["timing_records_after"] = counterValue(after, "timing_records")
    report["content_included"] = false
    clearComposition()
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    timingExclusions = report
  }

  static func runTimingFaults(_ arguments: [String: String]) {
    let phase = arguments["phase"] ?? "absent"
    let engine = InputArchiveEngine.shared
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    var report: [String: Any] = ["phase": phase, "content_included": false]
    switch phase {
    case "absent":
      engine.bind(socket: "")
      selectLuna()
      clearComposition()
      client.reset()
      let started = InputArchiveClock.now()
      for _ in 0..<40 {
        type("nihao")
      }
      let elapsed = InputArchiveClock.nanoseconds(from: InputArchiveClock.now() &- started)
      report["source_instance_id"] = timingStatus()["source_instance_id"] ?? ""
      report["elapsed_ns"] = elapsed
      report["client_updates"] = client.marked.count + client.inserts.count
      report["status"] = timingStatus().filter { $0.key != "source_instance_id" }
      expect(elapsed < 2_000_000_000, "absent collector burst exceeded the 2000ms watchdog")
      expect(!client.marked.isEmpty || !client.inserts.isEmpty, "absent collector burst produced no client update")
      clearComposition()
    case "held":
      expect(waitForPolicy("enabled"), "held phase policy not fresh")
      selectLuna()
      clearComposition()
      client.reset()
      let readyPath = arguments["ready"] ?? ""
      let goPath = arguments["go"] ?? ""
      expect(!readyPath.isEmpty && !goPath.isEmpty, "held phase coordination paths missing")
      writeMarker(readyPath, ["fresh": timingStatus()["fresh"] ?? "", "content_included": false])
      expect(waitForFile(goPath, timeout: 10), "held phase was not released by the checker")
      let started = InputArchiveClock.now()
      for _ in 0..<80 {
        type("nihao")
      }
      let elapsed = InputArchiveClock.nanoseconds(from: InputArchiveClock.now() &- started)
      let status = timingStatus()
      report["source_instance_id"] = status["source_instance_id"] ?? ""
      report["elapsed_ns"] = elapsed
      report["client_updates"] = client.marked.count + client.inserts.count
      report["status"] = status.filter { $0.key != "source_instance_id" }
      report["queued"] = counterValue(status, "queued")
      report["known_dropped"] = counterValue(status, "known_dropped")
      report["known_refused"] = counterValue(status, "known_refused")
      report["unreported_loss_notices"] = counterValue(status, "unreported_loss_notices")
      report["timing_records"] = counterValue(status, "timing_records")
      expect(elapsed < 2_000_000_000, "held collector burst exceeded the 2000ms watchdog")
      expect(!client.marked.isEmpty || !client.inserts.isEmpty, "held collector burst produced no client update")
      clearComposition()
    default:
      fail("unknown timing fault phase \(phase)")
    }
    report["content_included"] = false
    timingFaults = report
  }

  static func runTimingBehavior() {
    let previousSecureInputSignal = InputArchiveSignals.secureEventInputEnabled
    InputArchiveSignals.secureEventInputEnabled = { false }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSecureInputSignal }
    guard let controller else {
      fail("timing behavior controller unavailable")
      return
    }
    let on = behaviorTrace(suppressed: false, controller: controller)
    let off = behaviorTrace(suppressed: true, controller: controller)
    let equal = on.inserts == off.inserts
      && on.marked == off.marked
      && on.preedit == off.preedit
      && on.candidates == off.candidates
      && on.pages == off.pages
      && on.lastPages == off.lastPages
      && on.handled == off.handled
    timingBehavior = [
      "arms_equal": equal,
      "insert_once_ok": on.insertOnce && off.insertOnce,
      "marked_cleanup_ok": on.markedCleanup && off.markedCleanup,
      "commit_arm_equal": on.commitInserts == off.commitInserts,
      "page_arm_equal": on.pagedCandidates == off.pagedCandidates,
      "command_not_consumed": !on.commandConsumed && !off.commandConsumed,
      "steps": on.steps,
      "on_inserts": on.inserts.count,
      "off_inserts": off.inserts.count,
      "content_included": false
    ]
    expect(equal, "capture off/on behavior traces diverged")
    expect(on.insertOnce && off.insertOnce, "a commit was not inserted exactly once in both arms")
    expect(on.markedCleanup && off.markedCleanup, "marked text was not cleaned up in both arms")
    expect(!on.commandConsumed && !off.commandConsumed, "a command shortcut was consumed in one arm")
  }

  private struct BehaviorTrace {
    var inserts: [String] = []
    var marked: [String] = []
    var preedit: [String] = []
    var candidates: [[String]] = []
    var pages: [Int] = []
    var lastPages: [Bool] = []
    var handled: [Bool] = []
    var steps = 0
    var insertOnce = true
    var markedCleanup = true
    var commitInserts: [String] = []
    var pagedCandidates: [String] = []
    var commandConsumed = false
  }

  private static func behaviorTrace(suppressed: Bool, controller: SquirrelInputController) -> BehaviorTrace {
    InputArchiveEngine.shared.setMeasurementSuppressed(suppressed)
    defer { InputArchiveEngine.shared.setMeasurementSuppressed(false) }
    var trace = BehaviorTrace()
    func snapshot(_ handled: Bool) {
      trace.steps += 1
      trace.inserts.append(contentsOf: client.inserts)
      trace.marked.append(contentsOf: client.marked)
      trace.preedit.append(NSApp.squirrelAppDelegate.panel?.fixturePreedit ?? "")
      trace.candidates.append(NSApp.squirrelAppDelegate.panel?.fixtureCandidates ?? [])
      trace.pages.append(NSApp.squirrelAppDelegate.panel?.fixturePage ?? -1)
      trace.lastPages.append(NSApp.squirrelAppDelegate.panel?.fixtureLastPage ?? true)
      trace.handled.append(handled)
    }
    selectLuna()
    clearComposition()
    client.reset()
    type("niha")
    snapshot(true)

    sendBackspace()
    type("o")
    snapshot(true)

    sendKey(19, "2")
    snapshot(true)

    clearComposition()
    client.reset()
    type("nihao")
    let commitHandled = controller.handle(keyEvent(keyCode: 49, characters: " ", flags: []), client: client)
    trace.commitInserts = client.inserts
    trace.insertOnce = trace.insertOnce && client.inserts.filter { $0.contains("你好") }.count == 1
    let panel = NSApp.squirrelAppDelegate.panel
    trace.markedCleanup = trace.markedCleanup && (panel?.contentView?.isHidden == true && panel?.ignoresMouseEvents == true)
    snapshot(commitHandled)

    clearComposition()
    client.reset()
    type("nihao")
    _ = controller.page(up: false)
    trace.pagedCandidates = NSApp.squirrelAppDelegate.panel?.fixtureCandidates ?? []
    _ = controller.selectCandidate(1)
    snapshot(true)

    clearComposition()
    client.reset()
    typeCode("jiazheng")
    controller.deactivateServer(client)
    controller.activateServer(client)
    trace.insertOnce = trace.insertOnce && client.inserts.filter { $0.contains("jiazheng") }.count == 1
    snapshot(true)

    clearComposition()
    client.reset()
    type("ni")
    client.bundle = "com.ac203.behavior"
    type("h")
    client.bundle = "com.ac189.fixture"
    snapshot(true)

    clearComposition()
    client.reset()
    type("ni")
    let command = keyEvent(keyCode: 0, characters: "a", flags: .command)
    let commandHandled = controller.handle(command, client: client)
    trace.commandConsumed = commandHandled
    snapshot(commandHandled)

    clearComposition()
    snapshot(true)
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
    return trace
  }

  /// A held/failing collector must not block the real input path. The whole
  /// burst is timed by a separate watchdog bound rather than by the sender.
  static func runFaultBurst() {
    selectLuna()
    clearComposition()
    client.reset()
    let started = InputArchiveClock.now()
    for index in 0..<40 {
      typeCode(index % 2 == 0 ? "jiazheng" : "niha")
      sendKey(49, " ")
    }
    let elapsed = InputArchiveClock.nanoseconds(from: InputArchiveClock.now() &- started)
    expect(elapsed < 5_000_000_000, "held collector blocked the input path")
    expect(client.inserts.count >= 40, "held collector lost client insertions")
    let status = InputArchiveEngine.shared.contentFreeStatus()
    expect(status["content_included"] == "false", "status exposed content")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 2)
  }

  /// A bounded management query issued while the frontend is working must not
  /// change observable input behavior or expose content.
  static func runConcurrentStatus() {
    selectLuna()
    clearComposition()
    client.reset()
    var statuses: [[String: String]] = []
    for _ in 0..<12 {
      typeCode("jiazheng")
      statuses.append(InputArchiveEngine.shared.contentFreeStatus())
      sendKey(53, "\u{1b}")
    }
    expect(statuses.allSatisfy { $0["content_included"] == "false" }, "management status exposed content")
    expect(statuses.allSatisfy { $0["globally_effective"] == "false" }, "status claimed global effectiveness")
    expect(statuses.allSatisfy { $0["legacy_switch_changed"] == "false" }, "legacy switch was reported changed")
    _ = InputArchiveEngine.shared.waitUntilDrained(timeout: 3)
  }

  static func runSocketCall(socket: String) {
    signal(SIGPIPE, SIG_DFL)
    let payload = String(repeating: "Z", count: 200_000)
    let result = InputArchiveSocket.call(
      socketPath: socket,
      op: "admit_batch",
      body: ["observations": [["payload": payload]]]
    )
    let code = ((result["error"] as? [String: Any])?["code"] as? String) ?? "ok"
    fputs("socket_call=\(code)\n", stderr)
    if result["ok"] as? Bool != true && code != "collector_unavailable" && code != "invalid_request" {
      fail("socket call code \(code)")
    }
  }

  static func runSenderCall(socket: String) {
    signal(SIGPIPE, SIG_DFL)
    InputArchiveEngine.shared.bind(socket: socket)
    Thread.sleep(forTimeInterval: 1.5)
    fputs("sender_call=survived\n", stderr)
  }

  static func runBindingControls(oldSocket: String, newSocket: String, pathRoot: String) {
    expect(!oldSocket.isEmpty && !newSocket.isEmpty, "binding controls need both collector sockets")
    expect(!pathRoot.isEmpty, "binding controls need a private path root")
    runAncestorAliasControl(pathRoot: pathRoot)

    let staleGate = ProducerTransportGate(mode: .stalePolicyResponse, oldSocket: oldSocket, newSocket: newSocket)
    let policyProducer = InputArchiveProducer(transportCall: staleGate.call)
    policyProducer.bind(socketPath: oldSocket)
    guard waitForCapture(policyProducer, enabled: true, timeout: 5),
          staleGate.waitFor(.stalePolicyResponse, timeout: 5) else {
      fail("stale-policy control did not hold an old successful response")
      staleGate.releaseAll()
      policyProducer.close()
      return
    }

    policyProducer.bind(socketPath: newSocket)
    staleGate.release(.stalePolicyResponse)
    guard staleGate.waitFor(.newPolicyCall, timeout: 5) else {
      fail("new-binding policy control was not reached")
      staleGate.releaseAll()
      policyProducer.close()
      return
    }
    expect(policyProducer.localStatus()["fresh"] == "false", "old policy reply refreshed the new binding")
    expect(!policyProducer.captureEnabled(), "old enabled policy crossed the socket rebind")
    let staleAdmission = policyProducer.admit(bindingObservation(
      source: policyProducer.sourceId,
      sequence: 1,
      process: "proc189stale",
      text: "INV-189-STALE-POLICY"
    ))
    expect(!staleAdmission.admitted && staleAdmission.code == "policy_not_effective", "stale policy admitted content")
    staleGate.release(.newPolicyCall)
    expect(waitForCapture(policyProducer, enabled: true, timeout: 5), "current binding policy did not become effective")
    let currentAdmission = policyProducer.admit(bindingObservation(
      source: policyProducer.sourceId,
      sequence: 2,
      process: "proc189current",
      text: "INV-189-CURRENT-POLICY"
    ))
    expect(currentAdmission.admitted, "current enabled policy did not admit its control observation")
    expect(policyProducer.waitUntilDrained(timeout: 5), "current policy control did not drain")
    let policySource = policyProducer.sourceId
    policyProducer.close()

    let drainGate = QueueDrainGate()
    let routeProducer = InputArchiveProducer(beforeDrain: drainGate.beforeDrain)
    routeProducer.bind(socketPath: oldSocket)
    guard waitForCapture(routeProducer, enabled: true, timeout: 5) else {
      fail("old destination policy did not become effective")
      routeProducer.close()
      return
    }
    let oldControl = routeProducer.admit(bindingObservation(
      source: routeProducer.sourceId,
      sequence: 1,
      process: "proc189oldcontrol",
      text: "INV-189-OLD-ENDPOINT-CONTROL"
    ))
    expect(oldControl.admitted, "old-endpoint positive control was not admitted")
    expect(routeProducer.waitUntilDrained(timeout: 5), "old-endpoint positive control did not drain")
    drainGate.arm()
    guard drainGate.waitUntilHeld(timeout: 5) else {
      fail("producer did not reach the controlled pre-drain boundary")
      routeProducer.close()
      return
    }

    let oldAdmission = routeProducer.admit(bindingObservation(
      source: routeProducer.sourceId,
      sequence: 2,
      process: "proc189old",
      text: "INV-189-OLD-DESTINATION"
    ))
    expect(oldAdmission.admitted, "old-destination queue item was not admitted")
    expect(routeProducer.localStatus()["queued"] == "1", "old-destination fixture was not still queued at rebind")
    routeProducer.bind(socketPath: newSocket)
    let reboundStatus = routeProducer.localStatus()
    expect(reboundStatus["queued"] == "0", "rebind did not clear the old-destination queue")
    expect(reboundStatus["known_dropped"] == "1", "rebind did not account for the discarded old-destination item")
    expect(reboundStatus["unreported_loss_notices"] == "1", "rebind did not expose the unreported old-destination loss")
    drainGate.release()
    expect(routeProducer.waitUntilDrained(timeout: 5), "rebound producer did not reach an empty queue")
    expect(waitForCapture(routeProducer, enabled: true, timeout: 5), "new destination policy did not become effective")
    let newAdmission = routeProducer.admit(bindingObservation(
      source: routeProducer.sourceId,
      sequence: 3,
      process: "proc189new",
      text: "INV-189-NEW-DESTINATION"
    ))
    expect(newAdmission.admitted, "new-destination positive control was not admitted")
    expect(routeProducer.waitUntilDrained(timeout: 5), "new-destination positive control did not drain")
    let routeSource = routeProducer.sourceId
    routeProducer.close()

    bindingIdentities = [
      "policy_source_instance_id": policySource,
      "policy_stale_process_id": "proc189stale",
      "policy_current_process_id": "proc189current",
      "route_source_instance_id": routeSource,
      "route_old_control_process_id": "proc189oldcontrol",
      "route_old_process_id": "proc189old",
      "route_new_process_id": "proc189new",
      "route_discarded_known_dropped": reboundStatus["known_dropped"] ?? "unknown",
      "route_discarded_unreported_loss_notices": reboundStatus["unreported_loss_notices"] ?? "unknown"
    ]
  }

  static func runAncestorAliasControl(pathRoot: String) {
    let root = URL(fileURLWithPath: pathRoot, isDirectory: true)
    let realParent = root.appendingPathComponent("x", isDirectory: true)
    let nested = realParent.appendingPathComponent("y", isDirectory: true)
    let alias = root.appendingPathComponent("a", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: realParent)
      let validSocket = nested.appendingPathComponent("s").path
      let aliasedSocket = alias.appendingPathComponent("y/s").path
      expect(InputArchivePaths.refusal(for: validSocket) == nil, "ordinary nested socket path was refused")
      expect(InputArchivePaths.refusal(for: aliasedSocket) == "unsafe_root", "nested ancestor symlink was accepted")
      for component in ["CloudStorage", "cloudstorage", "CLOUDSTORAGE", "Mobile Documents", "mobile documents"] {
        let synchronized = root.appendingPathComponent(component, isDirectory: true)
        try FileManager.default.createDirectory(
          at: synchronized, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700]
        )
        expect(InputArchivePaths.refusal(for: synchronized.appendingPathComponent("s").path) == "unsafe_root",
               "synchronized path case variant was accepted")
      }
    } catch {
      fail("could not create private ancestor-alias controls")
    }
  }

  static func bindingObservation(source: String, sequence: Int, process: String, text: String) -> [String: Any] {
    [
      "envelope_version": InputArchive.envelopeVersion,
      "content_version": InputArchive.contentVersion,
      "schema_id": InputArchive.supportedSchema,
      "source_instance_id": source,
      "source_local_sequence": sequence,
      "observation_kind": "input_change",
      "process_id": process,
      "continuity_segment_id": "seg189binding",
      "outcome": "input_change",
      "eligibility": "included",
      "host_persistence": "unknown",
      "payload": ["text": text, "operation": "binding_control"]
    ]
  }

  static func waitForCapture(_ producer: InputArchiveProducer, enabled: Bool, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if producer.captureEnabled() == enabled {
        return true
      }
      Thread.sleep(forTimeInterval: 0.01)
    }
    return producer.captureEnabled() == enabled
  }

  static func meaningfulMarked(_ marked: [String]) -> [String] {
    marked.filter { !$0.isEmpty }
  }

  static func clearComposition() {
    sendKey(53, "\u{1b}")
  }

  static func selectOtherSchema() {
    _ = controller?.archiveSelectSchema("other_schema")
  }

  static func selectLuna() {
    _ = controller?.archiveSelectSchema("luna_pinyin")
  }

  static func waitForPolicy(_ desired: String) -> Bool {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      let status = InputArchiveEngine.shared.contentFreeStatus()
      if status["fresh"] == "true" && status["observed_desired"] == desired {
        return true
      }
      Thread.sleep(forTimeInterval: 0.05)
    }
    return false
  }

  static func waitForRimeMaintenance(timeout: TimeInterval = 30) -> Bool {
    let api = rime_get_api_stdbool().pointee
    let deadline = Date().addingTimeInterval(timeout)
    while api.is_maintenance_mode(), Date() < deadline {
      Thread.sleep(forTimeInterval: 0.05)
    }
    return !api.is_maintenance_mode()
  }

  static func expect(_ condition: Bool, _ message: String) {
    if !condition {
      failures.append(message)
    }
  }

  static func fail(_ message: String) {
    failures.append(message)
  }

  static func parse(_ arguments: [String]) -> [String: String] {
    var values: [String: String] = [:]
    var index = 1
    while index < arguments.count - 1 {
      let key = arguments[index]
      if key.hasPrefix("--") {
        values[String(key.dropFirst(2))] = arguments[index + 1]
        index += 2
      } else {
        index += 1
      }
    }
    return values
  }

  static func emit(_ path: String?) {
    let report: [String: Any] = [
      "failures": failures,
      "failure_count": failures.count,
      "content_included": false,
      "cwd_unchanged": FileManager.default.currentDirectoryPath == cwdAtStart,
      "binding_identities": bindingIdentities,
      "global_finalization_identities": globalFinalizationIdentities,
      "terminal_provenance_identities": terminalProvenanceIdentities,
      "excluded_terminal_identities": excludedTerminalIdentities,
      "terminal_gate_identities": terminalGateIdentities,
      "association_identities": associationIdentities,
      "transition_identities": transitionIdentities,
      "policy_identities": policyIdentities,
      "queue_saturation": queueSaturationStatus,
      "timing_preflight": timingPreflightStatus,
      "empty_boundary_identities": emptyBoundaryIdentities,
      "timing_barrier": timingBarrier,
      "timing_endpoints": timingEndpoints,
      "timing_identities": timingIdentities,
      "timing_numeric": timingNumeric,
      "timing_nested": timingNested,
      "timing_exclusions": timingExclusions,
      "timing_faults": timingFaults,
      "timing_behavior": timingBehavior
    ]
    guard let path, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) else {
      return
    }
    try? data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
  }
}

private final class ProducerTransportGate {
  enum Mode: Equatable {
    case stalePolicyResponse
  }

  enum Stage: Hashable {
    case stalePolicyResponse
    case newPolicyCall
  }

  private let condition = NSCondition()
  private let mode: Mode
  private let oldSocket: String
  private let newSocket: String
  private var oldPolicyCalls = 0
  private var reached: Set<Stage> = []
  private var released: Set<Stage> = []

  init(mode: Mode, oldSocket: String, newSocket: String) {
    self.mode = mode
    self.oldSocket = oldSocket
    self.newSocket = newSocket
  }

  func call(socketPath: String, op: String, body: [String: Any]) -> [String: Any] {
    if mode == .stalePolicyResponse && socketPath == oldSocket && op == "policy_observe" {
      condition.lock()
      oldPolicyCalls += 1
      let shouldHold = oldPolicyCalls == 2
      condition.unlock()
      let response = InputArchiveSocket.call(socketPath: socketPath, op: op, body: body)
      if shouldHold {
        hold(.stalePolicyResponse)
      }
      return response
    }
    if mode == .stalePolicyResponse && socketPath == newSocket && op == "policy_observe" {
      holdOnce(.newPolicyCall)
    }
    return InputArchiveSocket.call(socketPath: socketPath, op: op, body: body)
  }

  func waitFor(_ stage: Stage, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    condition.lock()
    defer { condition.unlock() }
    while !reached.contains(stage) {
      if !condition.wait(until: deadline) {
        return false
      }
    }
    return true
  }

  func release(_ stage: Stage) {
    condition.lock()
    released.insert(stage)
    condition.broadcast()
    condition.unlock()
  }

  func releaseAll() {
    condition.lock()
    released.formUnion([.stalePolicyResponse, .newPolicyCall])
    condition.broadcast()
    condition.unlock()
  }

  private func holdOnce(_ stage: Stage) {
    condition.lock()
    let shouldHold = !reached.contains(stage)
    condition.unlock()
    if shouldHold {
      hold(stage)
    }
  }

  private func hold(_ stage: Stage) {
    condition.lock()
    reached.insert(stage)
    condition.broadcast()
    while !released.contains(stage) {
      condition.wait()
    }
    condition.unlock()
  }
}

private final class QueueDrainGate {
  private let condition = NSCondition()
  private var armed = false
  private var held = false
  private var released = false

  func arm() {
    condition.lock()
    armed = true
    held = false
    released = false
    condition.unlock()
  }

  func waitUntilHeld(timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    condition.lock()
    defer { condition.unlock() }
    while !held {
      if !condition.wait(until: deadline) {
        return false
      }
    }
    return true
  }

  func release() {
    condition.lock()
    released = true
    condition.broadcast()
    condition.unlock()
  }

  func beforeDrain() {
    condition.lock()
    guard armed else {
      condition.unlock()
      return
    }
    armed = false
    held = true
    condition.broadcast()
    while !released {
      condition.wait()
    }
    condition.unlock()
  }
}
