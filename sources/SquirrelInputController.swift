//
//  SquirrelInputController.swift
//  Squirrel
//
//  Created by Leo Liu on 5/7/24.
//

import InputMethodKit

final class SquirrelInputController: IMKInputController {
  private static let keyRollOver = 50
  private static var unknownAppCnt: UInt = 0
  private static weak var activeController: SquirrelInputController?

  private weak var client: IMKTextInput?
  private let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee
  private var preedit: String = ""
  private var selRange: NSRange = .empty
  private var caretPos: Int = 0
  private enum PendingArchiveCommit {
    case inserted(String)
    case unavailable
  }

  // A shortcut cancels a read without producing a new composition.
  // Invalidate a pending display only on a refresh or a change of target.
  private var presentationRevision: UInt = 0
  private var presentation: CompositionPresentation {
    CompositionPresentation(revision: presentationRevision, session: session,
                            client: client.map(ObjectIdentifier.init), application: currentApp)
  }
  private var rollingCommit = RollingCommit()
  private var rollingDrainObserver: CFRunLoopObserver?
  private var lastModifiers: NSEvent.ModifierFlags = .init()
  private var session: RimeSessionId = 0
  private var schemaId: String = ""
  private var inlinePreedit = false
  private var inlineCandidate = false
  private var chordKeyCodes: [UInt32] = .init(repeating: 0, count: SquirrelInputController.keyRollOver)
  private var chordModifiers: [UInt32] = .init(repeating: 0, count: SquirrelInputController.keyRollOver)
  private var chordKeyCount: Int = 0
  private var chordTimer: Timer?
  private var chordDuration: TimeInterval = 0
  private var currentApp: String = ""
  private var appliedAppOptions: [String: Bool]?
  private var appOptionDefaults: [String: Bool] = [:]

  // swiftlint:disable:next cyclomatic_complexity
  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    beginRollingEvent()
    guard let event = event else { return false }
    InputArchiveEngine.shared.beginAction("key_handler", eventTimestamp: event.timestamp)
    defer { InputArchiveEngine.shared.finishAction() }
    InputArchiveEngine.shared.notePendingOperation(archiveOperation(for: event))
    let modifiers = event.modifierFlags

    // Return true to consume the key event; return false to pass it to the client app.
    var handled = false

    if session == 0 || !rimeAPI.find_session(session) {
      createSession()
      if session == 0 {
        return false
      }
    }

    let generation = rollingCommit.generation
    self.client ?= sender as? IMKTextInput
    applyClientAppOptions()

    switch event.type {
    case .flagsChanged:
      if lastModifiers == modifiers {
        handled = true
        break
      }
      var rimeModifiers: UInt32 = SquirrelKeycode.osxModifiersToRime(modifiers: modifiers)
      // Each changed modifier keeps its own physical key. Remote-desktop keyCode 0 infers the left-side key.
      let modifierEvents = ModifierPhysicalKeys.events(
        lastModifiers: lastModifiers,
        modifiers: modifiers,
        eventKeyCode: event.keyCode
      )
      for modifierEvent in modifierEvents {
        let rimeKeycode = SquirrelKeycode.osxKeycodeToRime(
          keycode: modifierEvent.keyCode, keychar: nil, shift: false, caps: false
        )
        if modifierEvent.isCapsLock {
          // Rime expects XK_Caps_Lock before the lock mask changes; NSFlagsChanged has already applied it.
          rimeModifiers ^= kLockMask.rawValue
          _ = processKey(rimeKeycode, modifiers: rimeModifiers)
        } else if modifierEvent.isRelease {
          _ = processKey(rimeKeycode, modifiers: rimeModifiers | kReleaseMask.rawValue)
        } else {
          _ = processKey(rimeKeycode, modifiers: rimeModifiers)
        }
      }

      lastModifiers = modifiers
      rimeUpdate()

    case .keyDown:
      // Let client apps handle Command shortcuts.
      if modifiers.contains(.command) {
        break
      }

      let keyCode = event.keyCode
      var keyChars = event.charactersIgnoringModifiers
      let capitalModifiers = modifiers.isSubset(of: [.shift, .capsLock])
      if let code = keyChars?.first,
         (capitalModifiers && !code.isLetter) || (!capitalModifiers && !code.isASCII) {
        keyChars = event.characters
      }
      if let char = keyChars?.first {
        let rimeKeycode = SquirrelKeycode.osxKeycodeToRime(keycode: keyCode, keychar: char,
                                                           shift: modifiers.contains(.shift),
                                                           caps: modifiers.contains(.capsLock))
        if rimeKeycode != 0 {
          let rimeModifiers = SquirrelKeycode.osxModifiersToRime(modifiers: modifiers)
          handled = processKey(rimeKeycode, modifiers: rimeModifiers)
          rimeUpdate(deleting: keyCode == 51 || keyCode == 117)
          if RollingCommit.canRequest(handled: handled, key: rimeKeycode, modifiers: rimeModifiers) {
            requestRollingCommit(after: generation, timestamp: event.timestamp)
          }
        }
      }

    default:
      break
    }

    return handled
  }

  func selectCandidate(_ index: Int) -> Bool {
    cancelRollingCommit()
    InputArchiveEngine.shared.beginAction("mouse_selection", eventTimestamp: nil)
    defer { InputArchiveEngine.shared.finishAction() }
    InputArchiveEngine.shared.notePendingOperation("mouse_selection")
    publishArchiveMetadata()
    let success = rimeAPI.select_candidate_on_current_page(session, index)
    if success {
      rimeUpdate()
    }
    return success
  }

  // swiftlint:disable:next identifier_name
  func page(up: Bool) -> Bool {
    cancelRollingCommit()
    InputArchiveEngine.shared.beginAction("paging", eventTimestamp: nil)
    defer { InputArchiveEngine.shared.finishAction() }
    InputArchiveEngine.shared.notePendingOperation("paging")
    publishArchiveMetadata()
    var handled = false
    handled = rimeAPI.change_page(session, up)
    if handled {
      rimeUpdate()
    }
    return handled
  }

  func moveCaret(forward: Bool) -> Bool {
    cancelRollingCommit()
    publishArchiveMetadata()
    let currentCaretPos = rimeAPI.get_caret_pos(session)
    guard let input = rimeAPI.get_input(session) else { return false }
    if forward {
      if currentCaretPos <= 0 {
        return false
      }
      rimeAPI.set_caret_pos(session, currentCaretPos - 1)
    } else {
      let inputStr = String(cString: input)
      if currentCaretPos >= inputStr.utf8.count {
        return false
      }
      rimeAPI.set_caret_pos(session, currentCaretPos + 1)
    }
    rimeUpdate()
    return true
  }

  override func recognizedEvents(_ sender: Any!) -> Int {
    return Int(NSEvent.EventTypeMask.Element(arrayLiteral: .keyDown, .flagsChanged).rawValue)
  }

  override func activateServer(_ sender: Any!) {
    beginRollingEvent()
    presentationRevision &+= 1
    self.client ?= sender as? IMKTextInput
    applyClientAppOptions()
    var keyboardLayout = NSApp.squirrelAppDelegate.config?.getString("keyboard_layout") ?? ""
    if keyboardLayout == "last" || keyboardLayout == "" {
      keyboardLayout = ""
    } else if keyboardLayout == "default" {
      keyboardLayout = "com.apple.keylayout.ABC"
    } else if !keyboardLayout.hasPrefix("com.apple.keylayout.") {
      keyboardLayout = "com.apple.keylayout.\(keyboardLayout)"
    }
    if keyboardLayout != "" {
      client?.overrideKeyboard(withKeyboardNamed: keyboardLayout)
    }
    preedit = ""
    if session != 0 {
      let state = rimeAPI.get_option(session, "ascii_mode")
      let label = rimeAPI.get_state_label_abbreviated(session, "ascii_mode", state, true).asString
      NSApp.squirrelAppDelegate.updateStatusIcon(asciiMode: state, schemaLabel: label)
    }
  }

  override init!(server: IMKServer!, delegate: Any!, client: Any!) {
    self.client = client as? IMKTextInput
    super.init(server: server, delegate: delegate, client: client)
    createSession()

    NotificationCenter.default.addObserver(
      forName: .init("SquirrelSetASCIIModeNotification"),
      object: nil,
      queue: nil
    ) { [weak self] notification in
      self?.handleASCIIModeToggle(notification)
    }

    NotificationCenter.default.addObserver(
      forName: .init("SquirrelReportASCIIModeNotification"),
      object: nil,
      queue: nil
    ) { [weak self] notification in
      self?.reportASCIIMode(notification)
    }
  }

  override func deactivateServer(_ sender: Any!) {
    if Self.activeController === self { Self.activeController = nil }
    hidePalettes()
    // Global finalization observes its terminal outcome before the continuity
    // cut, so the stored terminal keeps the process/segment of the observed
    // composition it closes.
    commitComposition(sender)
    InputArchiveEngine.shared.noteContinuityCut("deactivation")
    client = nil
    InputArchiveEngine.shared.invalidateMetadata()
  }

  func compositionFinalizationState(rimeAvailable: Bool) -> CompositionFinalizationState {
    let pending: String?
    if rimeAvailable, session != 0, let input = rimeAPI.get_input(session) {
      pending = String(cString: input)
    } else {
      pending = nil
    }
    return CompositionFinalizationState(
      hasActiveController: true,
      hasSession: session != 0,
      hasClient: client != nil,
      pendingInput: pending,
      rimeAvailable: rimeAvailable
    )
  }

  func applyCompositionFinalization(_ plan: CompositionFinalizationPlan) {
    presentationRevision &+= 1
    cancelRollingCommit()
    switch plan.clientAction {
    case .leaveUnchanged:
      break
    case .commitOnce(let text):
      commitRawFinalization(text, schema: currentOperationSchema())
    case .unavailableClient:
      InputArchiveEngine.shared.recordUnavailable(schema: currentOperationSchema())
      preedit = ""
      hidePalettes()
    case .clearLocalState:
      preedit = ""
      hidePalettes()
    }
    if plan.hidePanel {
      hidePalettes()
    }
    switch plan.sessionDisposition {
    case .keep:
      break
    case .destroyViaRime:
      destroySession()
    case .forgetLocally:
      session = 0
      clearChord()
    }
  }

  override func hidePalettes() {
    presentationRevision &+= 1
    cancelRollingCommit()
    hidePalettes(immediately: true)
  }

  private func hidePalettes(immediately: Bool) {
    // IMK can deactivate the previous controller after the next controller
    // has already shown a composition in the shared panel.
    if let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self || panel.inputController == nil {
      panel.hide(immediately: immediately)
    }
    super.hidePalettes()
  }

  override func commitComposition(_ sender: Any!) {
    presentationRevision &+= 1
    cancelRollingCommit()
    self.client ?= sender as? IMKTextInput
    InputArchiveEngine.shared.beginAction("raw_finalization", eventTimestamp: nil)
    defer { InputArchiveEngine.shared.finishAction() }
    InputArchiveEngine.shared.notePendingOperation("raw_finalization")
    publishArchiveMetadata()
    guard session != 0 else { return }
    let operationSchema = currentOperationSchema()
    let input = rimeAPI.get_input(session).map { String(cString: $0) }
    if let owned = input, !owned.isEmpty {
      commitRawFinalization(owned, schema: operationSchema)
    } else {
      // Empty pending input is not an unavailable client. Close the boundary
      // without opening a process or persisting a terminal.
      InputArchiveEngine.shared.noteEmptyInputBoundary()
    }
    rimeAPI.clear_composition(session)
  }

  override func menu() -> NSMenu! {
    let deploy = NSMenuItem(title: NSLocalizedString("Deploy", comment: "Menu item"), action: #selector(deploy), keyEquivalent: "`")
    deploy.target = self
    deploy.keyEquivalentModifierMask = [.control, .option]
    let sync = NSMenuItem(title: NSLocalizedString("Sync user data", comment: "Menu item"), action: #selector(syncUserData), keyEquivalent: "")
    sync.target = self
    let logDir = NSMenuItem(title: NSLocalizedString("Logs...", comment: "Menu item"), action: #selector(openLogFolder), keyEquivalent: "")
    logDir.target = self
    let setting = NSMenuItem(title: NSLocalizedString("Settings...", comment: "Menu item"), action: #selector(openRimeFolder), keyEquivalent: "")
    setting.target = self
    let wiki = NSMenuItem(title: NSLocalizedString("Rime Wiki...", comment: "Menu item"), action: #selector(openWiki), keyEquivalent: "")
    wiki.target = self

    let menu = NSMenu()
    menu.addItem(deploy)
    menu.addItem(sync)
    menu.addItem(logDir)
    menu.addItem(setting)
    menu.addItem(wiki)

    return menu
  }

  @objc func deploy() {
    NSApp.squirrelAppDelegate.deploy()
  }

  @objc func syncUserData() {
    NSApp.squirrelAppDelegate.syncUserData()
  }

  @objc func openLogFolder() {
    NSApp.squirrelAppDelegate.openLogFolder()
  }

  @objc func openRimeFolder() {
    NSApp.squirrelAppDelegate.openRimeFolder()
  }

  @objc func openWiki() {
    NSApp.squirrelAppDelegate.openWiki()
  }

  private(set) var specialCommentIndices: [ReservedPropertyKey: Set<Int>] = [:]

  func handleReservedProperty(key rawKey: String, value rawValue: String, for sessionId: RimeSessionId) throws(ReservedPropertyError) {
    guard session == sessionId, session != 0, rimeAPI.find_session(session) else { return }
    guard let key = ReservedPropertyKey(rawValue: rawKey) else { throw .unknownInput(rawKey) }
    let parsed = try ReservedPropertyValue.parse(rawValue)
    switch key {
    case .commentHighlight:
      specialCommentIndices[.commentHighlight] = try parsed.indices()
    case .commentWarning:
      specialCommentIndices[.commentWarning] = try parsed.indices()
    case .refreshUI:
      rimeUpdate(clearReservedComments: false)
    }
  }

  deinit {
    destroySession()
  }

  // periphery:ignore
  func archiveSelectSchema(_ schema: String) -> Bool {
    guard session != 0 else { return false }
    return schema.withCString { pointer in
      rimeAPI.select_schema(session, pointer)
    }
  }

  // periphery:ignore
  func archiveSessionProperty(_ key: String) -> String {
    guard session != 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: 160)
    let found = buffer.withUnsafeMutableBufferPointer { pointer -> Bool in
      rimeAPI.get_property(session, key, pointer.baseAddress, 160)
    }
    guard found, let first = buffer.first, first != 0 else { return "" }
    return String(cString: buffer)
  }

  // periphery:ignore
  func archiveSetClientForFixture(_ client: IMKTextInput?) {
    self.client = client
  }

  func currentOperationSchema() -> String {
    guard session != 0 else { return "" }
    var status = RimeStatus_stdbool.rimeStructInit()
    guard rimeAPI.get_status(session, &status) else { return "" }
    let schema = status.schema_id.map { String(cString: $0) } ?? ""
    _ = rimeAPI.free_status(&status)
    return schema
  }

  func publishArchiveMetadata() {
    InputArchiveEngine.shared.publishMetadata { key, value in
      guard session != 0 else { return }
      key.withCString { keyPointer in
        value.withCString { valuePointer in
          rimeAPI.set_property(session, keyPointer, valuePointer)
        }
      }
    }
  }

  func archiveOperation(for event: NSEvent) -> String {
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
}

extension SquirrelInputController {
  // IMK can activate a second controller before deactivating the first.
  // Even a shortcut that never draws a new panel transfers input focus.
  private func beginRollingEvent() {
    if Self.activeController !== self {
      Self.activeController?.presentationRevision &+= 1
      Self.activeController?.cancelRollingCommit()
      Self.activeController = self
    }
    cancelRollingCommit()
  }

  func cancelRollingCommit() {
    if let observer = rollingDrainObserver {
      CFRunLoopObserverInvalidate(observer)
      rollingDrainObserver = nil
    }
    rollingCommit.cancel()
  }

  private func rollingMenu(for context: RimeContext_stdbool, deleting: Bool, offeredBeforeRefresh: Bool) -> RollingCommit.Menu {
    let delegate = NSApp.squirrelAppDelegate
    guard schemaId == "luna_pinyin", let panel = delegate.panel,
          context.menu.num_candidates > 0, context.menu.page_no == 0, context.menu.highlighted_candidate_index == 0,
          let first = context.menu.candidates[0].text, first.pointee != 0,
          rimeAPI.get_option(session, "zh_hans"), !rimeAPI.get_option(session, "ascii_mode"),
          !rimeAPI.get_option(session, "rolling_commit_off"), !rimeAPI.get_option(session, "_hide_candidate"),
          !InputArchiveSignals.secureEventInputEnabled(),
          (delegate.config?.getString(InputArchive.socketConfigKey) ?? "").isEmpty else { return .normal }
    let editing = deleting && panel.inputController === self && panel.rollingMenu.hidesChoices
    return .presentation(offer: rollingTicket("rolling_commit_offer"),
                         showList: delegate.config?.getBool("style/show_rolling_candidates") == true,
                         keepCollapsed: editing || offeredBeforeRefresh)
  }

  private func rollingDestination(for ticket: String) -> RollingCommit.Destination? {
    let delegate = NSApp.squirrelAppDelegate
    guard Self.activeController === self, delegate.rimeAvailable, session != 0, let client,
          let panel = delegate.panel, panel.inputController === self,
          !preedit.isEmpty, chordKeyCount == 0,
          panel.rollingMenu.allows(ticket, visible: panel.showsFirstCandidate(inlinePreview: inlineCandidate ? preedit : nil)),
          schemaId == "luna_pinyin",
          !InputArchiveSignals.secureEventInputEnabled(),
          (delegate.config?.getString(InputArchive.socketConfigKey) ?? "").isEmpty,
          let source = SquirrelInstaller.currentInputSourceID(),
          source == "im.rime.inputmethod.Squirrel" || SquirrelInstaller.InputMode(rawValue: source) != nil,
          rimeAPI.find_session(session), rollingTicket("rolling_commit_offer") == ticket else { return nil }
    return RollingCommit.Destination(
      session: session, client: ObjectIdentifier(client), markedLength: preedit.utf16.count, inputSource: source
    )
  }

  private func rollingTicket(_ property: String) -> String? {
    guard NSApp.squirrelAppDelegate.rimeAvailable, session != 0 else { return nil }
    // get_property may fill the whole buffer without writing a terminator.
    var buffer = [CChar](repeating: 0, count: 32)
    let found = buffer.withUnsafeMutableBufferPointer { pointer in
      rimeAPI.get_property(session, property, pointer.baseAddress, pointer.count)
    }
    return found ? RollingCommit.ticket(in: buffer) : nil
  }

  private func requestRollingCommit(after generation: UInt, timestamp: TimeInterval) {
    guard generation == rollingCommit.generation,
          let ticket = rollingTicket("rolling_commit_offer"),
          let client, let destination = rollingDestination(for: ticket) else { return }
    rollingCommit.letter(at: timestamp)
    rimeAPI.set_property(session, "rolling_commit_request", ticket)
    // Round-trip to the text client only for a complete spelling. It can
    // reenter handle(), invalidating the generation before we save the mark.
    let canExtend = rollingTicket("rolling_commit_open") == ticket
    guard canExtend || rollingTicket("rolling_commit_check") == ticket else { return }
    let marked = client.markedRange()
    guard rollingDestination(for: ticket) == destination,
          rollingCommit.request(ticket, at: destination, markedRange: marked,
                                canExtend: canExtend, after: generation) else { return }
    // Only start the final read after saving the mark. Even an immediate
    // completion cannot arrive inside the markedRange() call above.
    rimeAPI.set_property(session, "rolling_commit_project", ticket)
  }

  func finishRollingCommit(_ ticket: String, for sessionId: RimeSessionId, received: TimeInterval, signal: RollingCommit.Signal) {
    guard session == sessionId, rollingCommit.awaits(ticket, for: sessionId) else { return }
    let destination = rollingDestination(for: ticket)
    guard rollingCommit.validate(ticket, for: sessionId, at: destination), let destination, let client else { return }
    let marked = client.markedRange()
    let bundle = client.bundleIdentifier()
    let target = AppRetarget.resolveApp(bundleIdentifier: bundle, currentApp: currentApp, nextUnknownIndex: Self.unknownAppCnt)
    let current = target.appChanged ? nil : rollingDestination(for: ticket)
    guard rollingCommit.validate(ticket, for: sessionId, at: current) else { return }
    switch rollingCommit.resolve(ticket, at: destination, markedRange: marked, now: received, signal: signal) {
    case .ignore:
      return
    case .refine:
      rimeAPI.set_property(session, "rolling_commit_refine", ticket)
      return
    case .drainInput:
      rollingDrainObserver = RollingCommit.afterInputDrains { [weak self] in
        self?.rollingDrainObserver = nil
        self?.finishRollingCommit(ticket, for: sessionId, received: received, signal: .inputDrained)
      }
      return
    case .finish:
      break
    }
    // The processor rechecks the exact menu before sending. Consume through
    // the same path as a key, without synthesizing an explicit selection.
    withExtendedLifetime(client) {
      rimeAPI.set_property(session, "rolling_commit_finish", ticket)
      if let input = rimeAPI.get_input(session), input.pointee == 0 {
        rimeUpdate()
      }
    }
  }
}

private extension SquirrelInputController {

  func commitRawFinalization(_ text: String, schema: String) {
    guard let client else {
      InputArchiveEngine.shared.recordUnavailable(schema: schema)
      preedit = ""
      hidePalettes()
      return
    }
    let callStart = InputArchiveClock.now()
    client.insertText(text, replacementRange: .empty)
    InputArchiveEngine.shared.noteCommitCall(start: callStart, end: InputArchiveClock.now())
    InputArchiveEngine.shared.recordRaw(text, schema: schema)
    preedit = ""
    hidePalettes()
  }

  func onChordTimer(_: Timer) {
    var processedKeys = false
    if chordKeyCount > 0 && session != 0 {
      // Chord typing releases are synthesized after the configured timeout.
      for i in 0..<chordKeyCount {
        publishArchiveMetadata()
        let handled = rimeAPI.process_key(session, Int32(chordKeyCodes[i]), Int32(chordModifiers[i] | kReleaseMask.rawValue))
        if handled {
          processedKeys = true
        }
      }
    }
    clearChord()
    if processedKeys {
      rimeUpdate()
    }
  }

  func updateChord(keycode: UInt32, modifiers: UInt32) {
    for i in 0..<chordKeyCount where chordKeyCodes[i] == keycode {
      return
    }
    if chordKeyCount >= Self.keyRollOver {
      return
    }
    chordKeyCodes[chordKeyCount] = keycode
    chordModifiers[chordKeyCount] = modifiers
    chordKeyCount += 1
    if let timer = chordTimer, timer.isValid {
      timer.invalidate()
    }
    chordDuration = 0.1
    if let duration = NSApp.squirrelAppDelegate.config?.getDouble("chord_duration"), duration > 0 {
      chordDuration = duration
    }
    chordTimer = Timer.scheduledTimer(withTimeInterval: chordDuration, repeats: false, block: onChordTimer)
  }

  func clearChord() {
    chordKeyCount = 0
    if let timer = chordTimer {
      if timer.isValid {
        timer.invalidate()
      }
      chordTimer = nil
    }
  }

  func createSession() {
    cancelRollingCommit()
    InputArchiveEngine.shared.noteContinuityCut("session_recreation")
    appliedAppOptions = nil
    appOptionDefaults = [:]
    session = rimeAPI.create_session()
    schemaId = ""
    if session != 0, let keys = NSApp.squirrelAppDelegate.config?.allAppOptionKeys() {
      for key in keys {
        appOptionDefaults[key] = rimeAPI.get_option(session, key)
      }
    }
    applyClientAppOptions()
    InputArchiveEngine.shared.reloadConfiguration()
    print("createSession: \(currentApp)")
  }

  func applyClientAppOptions() {
    let incomingBundle = client?.bundleIdentifier()
    let identity = AppRetarget.resolveApp(
      bundleIdentifier: incomingBundle,
      currentApp: currentApp,
      nextUnknownIndex: Self.unknownAppCnt
    )
    if !identity.appChanged, appliedAppOptions != nil, session != 0 {
      currentApp = identity.name
      Self.unknownAppCnt = identity.nextUnknownIndex
      return
    }
    if identity.appChanged {
      InputArchiveEngine.shared.noteContinuityCut("retarget")
    }
    let incoming = NSApp.squirrelAppDelegate.config?.getAppOptions(identity.name) ?? [:]
    var currentValues: [String: Bool] = [:]
    if session != 0 {
      for key in incoming.keys {
        currentValues[key] = rimeAPI.get_option(session, key)
      }
    }
    let plan = AppRetarget.plan(
      for: AppRetargetState(
        currentApp: currentApp,
        incomingBundleID: incomingBundle,
        nextUnknownIndex: Self.unknownAppCnt,
        appliedOptions: appliedAppOptions,
        schemaDefaults: appOptionDefaults,
        incomingOptions: incoming,
        currentOptionValues: currentValues,
        hasSession: session != 0
      )
    )
    currentApp = plan.appName
    Self.unknownAppCnt = plan.nextUnknownIndex
    appliedAppOptions = plan.nextApplied
    appOptionDefaults = plan.nextDefaults
    if session != 0 {
      for mutation in plan.mutations {
        print("set app option: \(mutation.key) = \(mutation.value)")
        rimeAPI.set_option(session, mutation.key, mutation.value)
      }
      if plan.refreshInline {
        refreshInlinePresentation()
        if let reportBundleID = NSApp.squirrelAppDelegate.config?.getBool("unsafe/report_bundleid"), reportBundleID {
          currentApp.withCString { name in
            rimeAPI.set_property(session, "client_app", name)
          }
        }
      }
    }
  }

  func refreshInlinePresentation() {
    guard session != 0, let panel = NSApp.squirrelAppDelegate.panel else { return }
    let presentation = AppRetarget.inlinePresentation(
      panelInlinePreedit: panel.inlinePreedit,
      panelInlineCandidate: panel.inlineCandidate,
      noInline: rimeAPI.get_option(session, "no_inline"),
      inline: rimeAPI.get_option(session, "inline")
    )
    inlinePreedit = presentation.inlinePreedit
    inlineCandidate = presentation.inlineCandidate
    if rimeAPI.get_option(session, "soft_cursor") != presentation.softCursor {
      rimeAPI.set_option(session, "soft_cursor", presentation.softCursor)
    }
  }

  func destroySession() {
    cancelRollingCommit()
    if session != 0 {
      _ = rimeAPI.destroy_session(session)
      session = 0
    }
    clearChord()
  }

  func processKey(_ rimeKeycode: UInt32, modifiers rimeModifiers: UInt32) -> Bool {
    publishArchiveMetadata()
    if let panel = NSApp.squirrelAppDelegate.panel {
      if panel.linear != rimeAPI.get_option(session, "_linear") {
        rimeAPI.set_option(session, "_linear", panel.linear)
      }
      if panel.vertical != rimeAPI.get_option(session, "_vertical") {
        rimeAPI.set_option(session, "_vertical", panel.vertical)
      }
    }

    let handled = rimeAPI.process_key(session, Int32(rimeKeycode), Int32(rimeModifiers))

    if !handled {
      let isVimBackInCommandMode = rimeKeycode == XK_Escape || ((rimeModifiers & kControlMask.rawValue != 0) && (rimeKeycode == XK_c || rimeKeycode == XK_C || rimeKeycode == XK_bracketleft))
      if isVimBackInCommandMode && rimeAPI.get_option(session, "vim_mode") &&
          !rimeAPI.get_option(session, "ascii_mode") {
        rimeAPI.set_option(session, "ascii_mode", true)
      }
    } else {
      let isChordingKey = switch Int32(rimeKeycode) {
      case XK_space...XK_asciitilde, XK_Control_L, XK_Control_R, XK_Alt_L, XK_Alt_R, XK_Shift_L, XK_Shift_R:
        true
      default:
        false
      }
      if isChordingKey && rimeAPI.get_option(session, "_chord_typing") {
        updateChord(keycode: rimeKeycode, modifiers: rimeModifiers)
      } else if (rimeModifiers & kReleaseMask.rawValue) == 0 {
        clearChord()
      }
    }

    return handled
  }

  func refreshStatus() -> (schema: String, offeredBeforeRefresh: Bool) {
    var status = RimeStatus_stdbool.rimeStructInit()
    guard rimeAPI.get_status(session, &status) else { return ("", false) }
    let schema = status.schema_id.map { String(cString: $0) } ?? ""
    _ = rimeAPI.free_status(&status)
    guard !schema.isEmpty, schema != schemaId else { return (schema, false) }
    schemaId = schema
    if schema != InputArchive.supportedSchema {
      InputArchiveEngine.shared.noteContinuityCut("source_change")
    }
    NSApp.squirrelAppDelegate.loadSettings(for: schema)
    // Changing soft_cursor on the first key can withdraw the offer.
    // Keep the list collapsed for this update only. Delivery still
    // requires a live ticket after the change.
    let offered = rollingTicket("rolling_commit_offer") != nil
    refreshInlinePresentation()
    return (schema, offered)
  }
}

private extension SquirrelInputController {
  private func rimeConsumeCommittedText() -> PendingArchiveCommit? {
    var commitText = RimeCommit.rimeStructInit()
    guard rimeAPI.get_commit(session, &commitText) else { return nil }
    let owned = commitText.text.map { String(cString: $0) }
    _ = rimeAPI.free_commit(&commitText)
    guard let owned else { return nil }
    // The chord timer also reaches this path with no client check.
    guard let client else { return .unavailable }
    // A client can start another composition inside insertText, even with
    // exactly the same spelling. Clear only the old marked-text cache.
    preedit = ""
    let callStart = InputArchiveClock.now()
    client.insertText(owned, replacementRange: .empty)
    InputArchiveEngine.shared.noteCommitCall(start: callStart, end: InputArchiveClock.now())
    return .inserted(owned)
  }

  // Preserve reserved comment marks when librime requests a UI-only refresh.
  func rimeUpdate(clearReservedComments: Bool = true, deleting: Bool = false) {
    presentationRevision &+= 1
    let update = presentation
    if clearReservedComments {
      specialCommentIndices = [:]
    }
    let priorSchema = schemaId
    let pendingArchiveCommit = rimeConsumeCommittedText()
    if case .inserted = pendingArchiveCommit, update == presentation, Self.activeController === self {
      hidePalettes(immediately: false)
    }

    // Account for the insertion exactly once even if a nested update has
    // already taken over the panel or destroyed the original session.
    let current = update == presentation && Self.activeController === self
    let status = current ? refreshStatus() : (schema: priorSchema, offeredBeforeRefresh: false)
    switch pendingArchiveCommit {
    case .inserted(let text):
      InputArchiveEngine.shared.recordCommit(text, schema: status.schema)
    case .unavailable:
      InputArchiveEngine.shared.recordUnavailable(schema: status.schema)
    case nil:
      break
    }
    guard update == presentation, Self.activeController === self else { return }

    var ctx = RimeContext_stdbool.rimeStructInit()
    if rimeAPI.get_context(session, &ctx) {
      let menu = rollingMenu(for: ctx, deleting: deleting, offeredBeforeRefresh: status.offeredBeforeRefresh)
      // A client can trigger global cleanup in setMarkedText or attributes.
      // Route it to this composition before either call.
      if client != nil, let panel = NSApp.squirrelAppDelegate.panel, panel.inputController !== self {
        if panel.inputController != nil { panel.hide() }
        panel.inputController = self
      }
      let preedit = ctx.composition.preedit.map({ String(cString: $0) }) ?? ""

      let start = String.Index(preedit.utf8.index(preedit.utf8.startIndex, offsetBy: Int(ctx.composition.sel_start)), within: preedit) ?? preedit.startIndex
      let end = String.Index(preedit.utf8.index(preedit.utf8.startIndex, offsetBy: Int(ctx.composition.sel_end)), within: preedit) ?? preedit.startIndex
      let caretPos = String.Index(preedit.utf8.index(preedit.utf8.startIndex, offsetBy: Int(ctx.composition.cursor_pos)), within: preedit) ?? preedit.startIndex

      if inlineCandidate && !menu.hidesChoices {
        var candidatePreview = ctx.commit_text_preview.map { String(cString: $0) } ?? ""
        let endOfCandidatePreview = candidatePreview.endIndex
        if inlinePreedit {
          // 左移光標後的情形：
          // preedit:             ^已選某些字[xiang zuo yi dong]|guangbiao$
          // commit_text_preview: ^已選某些字向左移動$
          // candidate_preview:   ^已選某些字[向左移動]|guangbiao$
          // 繼續翻頁至指定更短字詞的情形：
          // preedit:             ^已選某些字[xiang zuo]yidong|guangbiao$
          // commit_text_preview: ^已選某些字向左yidong$
          // candidate_preview:   ^已選某些字[向左]yidong|guangbiao$
          // 光標移至當前段落最左端的情形：
          // preedit:             ^已選某些字|[xiang zuo yi dong guang biao]$
          // commit_text_preview: ^已選某些字向左移動光標$
          // candidate_preview:   ^已選某些字|[向左移動光標]$
          // 討論：
          // preedit 與 commit_text_preview 中“已選某些字”部分一致
          // 因此，選中範圍即正在翻譯的碼段“向左移動”中，兩者的 start 值一致
          // 光標位置的範圍是 start ..= endOfCandidatePreview
          if caretPos >= end && caretPos < preedit.endIndex {
            // 從 preedit 截取光標後未翻譯的編碼“guangbiao”
            candidatePreview += preedit[caretPos...]
          }
        } else {
          // 翻頁至指定更短字詞的情形：
          // preedit:             ^已選某些字[xiang zuo]yidong|guangbiao$
          // commit_text_preview: ^已選某些字向左yidongguangbiao$
          // candidate_preview:   ^已選某些字[向左???]|$
          // 光標移至當前段落最左端，繼續翻頁至指定更短字詞的情形：
          // preedit:             ^已選某些字|[xiang zuo]yidongguangbiao$
          // commit_text_preview: ^已選某些字向左yidongguangbiao$
          // candidate_preview:   ^已選某些字|[向左]???$
          // FIXME: add librime APIs to support preview candidate without remaining code.
        }
        // preedit can contain additional prompt text before start:
        // ^(prompt)[selection]$
        let start = min(start, candidatePreview.endIndex)
        let caretPos = caretPos <= start ? caretPos : endOfCandidatePreview
        show(preedit: candidatePreview,
             selRange: NSRange(location: start.utf16Offset(in: candidatePreview),
                               length: candidatePreview.utf16.distance(from: start, to: candidatePreview.endIndex)),
             caretPos: caretPos.utf16Offset(in: candidatePreview))
      } else {
        if inlinePreedit {
          show(preedit: preedit, selRange: NSRange(location: start.utf16Offset(in: preedit), length: preedit.utf16.distance(from: start, to: end)), caretPos: caretPos.utf16Offset(in: preedit))
        } else {
          // Use a full-width space placeholder to prevent iTerm2 from echoing raw preedit;
          // half-width placeholders make the Chinese composition baseline unstable.
          show(preedit: preedit.isEmpty ? "" : "　", selRange: NSRange(location: 0, length: 0), caretPos: 0)
        }
      }

      let numCandidates = Int(ctx.menu.num_candidates)
      var candidates = [String]()
      var comments = [String]()
      for i in 0..<numCandidates {
        let candidate = ctx.menu.candidates[i]
        candidates.append(candidate.text.map { String(cString: $0) } ?? "")
        comments.append(candidate.comment.map { String(cString: $0) } ?? "")
      }
      var labels = [String]()
      // swiftlint:disable identifier_name
      if let select_keys = ctx.menu.select_keys {
        labels = String(cString: select_keys).map { String($0) }
      } else if let select_labels = ctx.select_labels {
        let pageSize = Int(ctx.menu.page_size)
        for i in 0..<pageSize {
          labels.append(select_labels[i].map { String(cString: $0) } ?? "")
        }
      }
      // swiftlint:enable identifier_name
      let page = Int(ctx.menu.page_no)
      let lastPage = ctx.menu.is_last_page

      let selRange = NSRange(location: start.utf16Offset(in: preedit), length: preedit.utf16.distance(from: start, to: end))
      let highlightedIndex = Int(ctx.menu.highlighted_candidate_index)
      // setMarkedText can reenter handle() and publish a newer menu.
      if update == presentation {
        showPanel(menu: menu, preedit: inlinePreedit ? "" : preedit, selRange: selRange, caretPos: caretPos.utf16Offset(in: preedit),
                  candidates: candidates, comments: comments, labels: labels, highlighted: highlightedIndex,
                  page: page, lastPage: lastPage)
      }
      let ownedPreedit = preedit
      let ownedCandidates = candidates
      let ownedComments = comments
      let ownedCaret = caretPos.utf16Offset(in: preedit)
      _ = rimeAPI.free_context(&ctx)
      guard update == presentation else { return }
      InputArchiveEngine.shared.observe(InputArchiveSnapshot(
        schemaId: schemaId,
        preedit: ownedPreedit,
        candidates: ownedCandidates,
        comments: ownedComments,
        highlighted: highlightedIndex,
        page: page,
        lastPage: lastPage,
        caretUTF16: ownedCaret,
        inputLength: ownedPreedit.utf8.count,
        application: currentApp,
        clientPresent: client != nil,
        operation: ""
      ))
    } else {
      // No context remains after this key. Clear the panel now, but do not wait
      // for window-server removal; deactivation still hides immediately.
      hidePalettes(immediately: false)
      InputArchiveEngine.shared.observe(InputArchiveSnapshot(
        schemaId: schemaId,
        preedit: "",
        candidates: [],
        comments: [],
        highlighted: 0,
        page: 0,
        lastPage: true,
        caretUTF16: 0,
        inputLength: 0,
        application: currentApp,
        clientPresent: client != nil,
        operation: ""
      ))
    }
  }

  func show(preedit: String, selRange: NSRange, caretPos: Int) {
    guard let client = client else { return }
    if self.preedit == preedit && self.caretPos == caretPos && self.selRange == selRange {
      return
    }

    self.preedit = preedit
    self.caretPos = caretPos
    self.selRange = selRange

    let start = selRange.location
    let attrString = NSMutableAttributedString(string: preedit)
    if start > 0 {
      let attrs = mark(forStyle: kTSMHiliteConvertedText, at: NSRange(location: 0, length: start))! as! [NSAttributedString.Key: Any]
      attrString.setAttributes(attrs, range: NSRange(location: 0, length: start))
    }
    let remainingRange = NSRange(location: start, length: preedit.utf16.count - start)
    let attrs = mark(forStyle: kTSMHiliteSelectedRawText, at: remainingRange)! as! [NSAttributedString.Key: Any]
    attrString.setAttributes(attrs, range: remainingRange)
    client.setMarkedText(attrString, selectionRange: NSRange(location: caretPos, length: 0), replacementRange: .empty)
    InputArchiveEngine.shared.markEndpoint("marked_text")
  }

  // swiftlint:disable:next function_parameter_count
  func showPanel(menu: RollingCommit.Menu, preedit: String, selRange: NSRange, caretPos: Int, candidates: [String], comments: [String], labels: [String],
                 highlighted: Int, page: Int, lastPage: Bool) {
    guard let client = client else { return }
    let update = presentation
    var inputPos = NSRect()
    if !menu.hidesChoices || !preedit.isEmpty {
      client.attributes(forCharacterIndex: 0, lineHeightRectangle: &inputPos)
    }
    // A nested key during the client round-trip owns the new presentation.
    if update == presentation, let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self {
      panel.position = inputPos
      panel.update(preedit: preedit, selRange: selRange, caretPos: caretPos,
                   candidates: menu.hidesChoices ? [] : candidates, comments: menu.hidesChoices ? [] : comments,
                   labels: menu.hidesChoices ? [] : labels, highlighted: highlighted, page: page,
                   lastPage: menu.hidesChoices || lastPage, update: true, collapsed: menu.hidesChoices)
      if update == presentation && panel.inputController === self {
        panel.rollingMenu = menu
      }
      InputArchiveEngine.shared.markEndpoint("panel_update")
    }
  }

  private func handleASCIIModeToggle(_ notification: Notification) {
    cancelRollingCommit()
    guard let enableASCII = notification.object as? Bool else { return }
    guard session != 0 && rimeAPI.find_session(session) else { return }

    rimeAPI.set_option(session, "ascii_mode", enableASCII)
    rimeUpdate()
  }

  private func reportASCIIMode(_: Notification) {
    guard client != nil else { return }
    guard session != 0 && rimeAPI.find_session(session) else { return }

    let isASCIIMode = rimeAPI.get_option(session, "ascii_mode")
    let status = isASCIIMode ? "ascii" : "nascii"

    DistributedNotificationCenter.default().postNotificationName(
      .init("SquirrelASCIIModeResponse"),
      object: status
    )
  }

}
