//
//  SquirrelInputController.swift
//  Squirrel
//
//  Created by Leo Liu on 5/7/24.
//

import InputMethodKit

final class SquirrelInputController: IMKInputController {
  private static var unknownAppCnt: UInt = 0
  private static weak var activeController: SquirrelInputController?
  private static weak var observationController: SquirrelInputController?
  private static var action: CompositionAction?

  private weak var client: IMKTextInput?
  private weak var closingClient: IMKTextInput?
  private var resolvingRaw: (target: CompositionPresentation, mode: Bool?)?
  private let rimeAPI: RimeApi_stdbool = rime_get_api_stdbool().pointee
  private var preedit: String = ""
  private var selRange: NSRange = .empty
  private var caretPos: Int = 0

  // A shortcut cancels a read without producing a new composition.
  // Invalidate a pending display only on a refresh or a change of target.
  private var presentationRevision: UInt = 0
  private var compositionRevision: UInt = 0
  private var checkingClient: (target: CompositionPresentation, mode: Bool?)?
  private var eventRevision: UInt = 0
  private var paletteRevision: UInt = 0
  private var activationRevision: UInt = 0
  private var insertion: CompositionInsertion?
  private var parkedObservation: ObservationOwner?
  private var presentation: CompositionPresentation { snapshot(presentationRevision) }
  private var composition: CompositionPresentation { snapshot(compositionRevision) }
  private func snapshot(_ revision: UInt) -> CompositionPresentation {
    CompositionPresentation(revision: revision, session: session,
                            client: client.map(ObjectIdentifier.init), application: currentApp)
  }
  private var rollingCommit = RollingCommit()
  private var revealedRevision: UInt? // The spelling at which typing stopped and the choices opened.
  private var lastModifiers: NSEvent.ModifierFlags = .init()
  private var session: RimeSessionId = 0
  private var schemaId: String = ""
  private var inlinePreedit = false
  private var inlineCandidate = false
  private let chord = ChordReleases()
  private let dispatch = KeyDispatch()
  private var currentApp: String = ""
  private var appliedAppOptions: [String: Bool]?
  private var appOptionDefaults: [String: Bool] = [:]

  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    guard let event, NSApp.squirrelAppDelegate.acceptsInput else { return false }
    let prior = beginAction("key_handler", event: event)
    defer { finishAction(prior) }
    // A key from the closing client must not edit its outgoing spelling.
    // After insertText the same active client can start a new one.
    let receiver = sender as? IMKTextInput ?? client
    if let receiver, receiver === closingClient ||
      (ObjectIdentifier(receiver) == resolvingRaw?.target.client &&
       (Self.activeController !== self || resolvingRaw?.target == composition)) { return false }
    let resuming = Self.activeController !== self
    var generation = rollingCommit.generation
    return dispatch.handle(for: receiver.map(ObjectIdentifier.init), check: {
      guard beginRollingEvent(for: sender) else { return false }
      if session == 0 || !rimeAPI.find_session(session) { createSession() }
      guard session != 0 else { return false }
      generation = rollingCommit.generation
      return applyClientAppOptions()
    }, active: {
      let target = composition
      return stillActive(target) ? target : nil
    }, recheck: applyClientAppOptions) { [self] in
      process(event, generation: generation, resuming: resuming)
    }
  }

  private func process(_ event: NSEvent, generation: UInt, resuming: Bool) -> Bool {
    let display = presentation
    defer { if resuming && presentation == display { restoreSpelling() } }
    let operation = SquirrelKeycode.archiveOperation(for: event)
    if Self.action?.operation != operation {
      Self.action?.operation = operation
      InputArchiveEngine.shared.notePendingOperation(operation)
    }
    var handled = false
    let modifiers = event.modifierFlags
    switch event.type {
    case .flagsChanged:
      if lastModifiers == modifiers {
        handled = true
        break
      }
      SquirrelKeycode.modifierChanges(event, from: lastModifiers) { code, flags in
        _ = processKey(code, modifiers: flags)
      }
      lastModifiers = modifiers
      rimeUpdate(refresh: true)

    case .keyDown:
      guard let key = SquirrelKeycode.keyDown(event) else { return false }
      handled = processKey(key.code, modifiers: key.modifiers)
      // A pass-through key may redraw the menu without editing the
      // spelling. An actual commit still advances its identity.
      let deleting = event.keyCode == 51 || event.keyCode == 117
      rimeUpdate(refresh: !handled, deleting: deleting)
      if RollingCommit.canRequest(handled: handled, key: key.code, modifiers: key.modifiers) {
        requestRollingCommit(after: generation, timestamp: event.timestamp)
      } else if deleting, generation == rollingCommit.generation {
        rollingCommit.wait.afterPause(rollingCommit.pause) { [weak self] in self?.revealChoices(for: nil) }
      }

    default:
      break
    }

    return handled
  }

  func selectCandidate(_ index: Int) -> Bool { performPanelAction(.select(index)) }

  // swiftlint:disable:next identifier_name
  func page(up: Bool) -> Bool { performPanelAction(.page(up)) }

  func moveCaret(forward: Bool) -> Bool { performPanelAction(.moveCaret(forward)) }

  private func performPanelAction(_ action: PanelInteraction) -> Bool {
    let prior = action.operation.flatMap { beginAction($0) }
    defer { if action.operation != nil { finishAction(prior) } }
    cancelRollingCommit()
    let display = presentation
    let palette = paletteRevision
    guard let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self, panel.published == display,
          Self.activeController === self, validatesClient(), presentation == display,
          palette == paletteRevision, panel.published == display, !panel.ignoresMouseEvents else { return false }
    publishArchiveMetadata()
    guard action.perform(using: rimeAPI, session: session) else { return false }
    rimeUpdate()
    return true
  }

  override func activateServer(_ sender: Any!) {
    let resuming = Self.activeController !== self
    guard NSApp.squirrelAppDelegate.acceptsInput, beginRollingEvent(for: sender), applyClientAppOptions() else { return }
    if session != 0 { dispatch.bind(to: composition) }
    activationRevision &+= 1
    if let keyboardLayout = SquirrelKeycode.keyboardLayout(NSApp.squirrelAppDelegate.config?.getString("keyboard_layout")) {
      let target = composition
      client?.overrideKeyboard(withKeyboardNamed: keyboardLayout)
      guard stillActive(target) else { return }
    }
    if session != 0 {
      let state = rimeAPI.get_option(session, "ascii_mode")
      let label = rimeAPI.get_state_label_abbreviated(session, "ascii_mode", state, true).asString
      NSApp.squirrelAppDelegate.updateStatusIcon(asciiMode: state, schemaLabel: label)
      if resuming { restoreSpelling() }
    }
  }

  // Returning with a shortcut can be the only opportunity to restore
  // an unpublished suffix. Redraw without replaying its page or request.
  private func restoreSpelling() {
    let display = presentation
    if Self.activeController === self && hasPendingInput && validatesClient() && display == presentation {
      rimeUpdate(refresh: true, restoring: true)
    }
  }

  override init!(server: IMKServer!, delegate: Any!, client: Any!) {
    self.client = client as? IMKTextInput
    super.init(server: server, delegate: delegate, client: client)
    NSApp.squirrelAppDelegate.inputControllers.add(self)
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
    guard ownsClient(sender) else { return }
    let activation = activationRevision
    let outgoing = client
    hidePalettes()
    // Close the observed process before cutting its continuity.
    commitComposition(sender)
    // A modifier callback is not a new activation. An explicit activation
    // or a newly composed spelling still owns the client after insertText.
    guard activation == activationRevision, outgoing === client, !hasPendingInput else { return }
    if Self.activeController === self { Self.activeController = nil }
    if let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self { panel.inputController = nil }
    if Self.activeController == nil && ownsObservation {
      Self.observationController = nil
      InputArchiveEngine.shared.noteContinuityCut("deactivation")
      InputArchiveEngine.shared.invalidateMetadata()
    }
    if Self.activeController !== self { client = nil }
  }

  func compositionFinalizationState(rimeAvailable: Bool) -> CompositionFinalizationState {
    let pending = rimeAvailable && session != 0 ? rimeAPI.get_input(session).map { String(cString: $0) } : nil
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
      noteUnavailable(schema: currentOperationSchema())
      preedit = ""
      hidePalettes()
    case .clearLocalState:
      if plan.sessionDisposition == .destroyViaRime, hasPendingInput {
        commitRawFinalization("", schema: currentOperationSchema())
      } else {
        parkedObservation = nil
        preedit = ""
        hidePalettes()
      }
    }
    if plan.hidePanel { hidePalettes() }
    switch plan.sessionDisposition {
    case .keep: break
    case .destroyViaRime: destroySession()
    case .forgetLocally:
      session = 0
      chord.take()
    }
  }

  override func hidePalettes() {
    paletteRevision &+= 1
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
    guard ownsClient(sender) else { return }
    dispatch.cancel { $0 == composition.client }
    presentationRevision &+= 1
    cancelRollingCommit()
    guard NSApp.squirrelAppDelegate.rimeAvailable, session != 0 else { return }
    let observing = ownsObservation
    let prior = beginAction("raw_finalization")
    defer { finishAction(prior) }
    if observing { publishArchiveMetadata() }
    let operationSchema = currentOperationSchema()
    let input = rimeAPI.get_input(session).map { String(cString: $0) }
    if let owned = input, hasPendingInput {
      commitRawFinalization(owned, schema: operationSchema)
    } else {
      // Empty pending input is not an unavailable client. Close the boundary
      // without opening a process or persisting a terminal.
      if observing { InputArchiveEngine.shared.noteEmptyInputBoundary() }
      parkedObservation = nil
      rimeAPI.clear_composition(session)
      // This callback may have superseded the empty redraw during Esc or Backspace.
      if let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self { panel.hide() }
    }
  }

  private(set) var specialCommentIndices: [ReservedPropertyKey: Set<Int>] = [:]

  func handleReservedProperty(key rawKey: String, value rawValue: String, for sessionId: RimeSessionId) throws(ReservedPropertyError) {
    guard NSApp.squirrelAppDelegate.acceptsInput, session == sessionId, session != 0, rimeAPI.find_session(session) else { return }
    guard let key = ReservedPropertyKey(rawValue: rawKey) else { throw .unknownInput(rawKey) }
    let parsed = try ReservedPropertyValue.parse(rawValue)
    switch key {
    case .commentHighlight:
      specialCommentIndices[.commentHighlight] = try parsed.indices()
    case .commentWarning:
      specialCommentIndices[.commentWarning] = try parsed.indices()
    case .refreshUI:
      if validatesClient() { rimeUpdate(refresh: true, clearReservedComments: false) }
    }
  }

  deinit {
    destroySession()
  }
}

extension SquirrelInputController {
  private func retirePresentation() {
    presentationRevision &+= 1
    // Invalidating a cache does not clear a client's floating placeholder.
    // The next empty marked string must still reach that client.
    selRange = .empty
    preedit = ""
    if let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self { panel.hide() }
  }

  // periphery:ignore
  func archiveSelectSchema(_ schema: String) -> Bool {
    session != 0 && rimeAPI.select_schema(session, schema)
  }

  // periphery:ignore
  func archiveSessionProperty(_ key: String) -> String {
    guard let bytes = rimeAPI.propertyBytes(key, in: session, capacity: 160) else { return "" }
    return String(cString: bytes)
  }

  // periphery:ignore
  func archiveSetClientForFixture(_ client: IMKTextInput?) {
    self.client = client
  }

  func currentOperationSchema() -> String { rimeAPI.currentSchema(session) }

  private var hasPendingInput: Bool {
    guard NSApp.squirrelAppDelegate.rimeAvailable, session != 0, rimeAPI.find_session(session) else { return false }
    return chord.pending || rimeAPI.get_input(session).map { $0.pointee != 0 } == true || rimeAPI.switcherActive(session)
  }

  func publishArchiveMetadata() {
    separateInsertion()
    InputArchiveEngine.shared.publishMetadata { key, value in
      if session != 0 { rimeAPI.set_property(session, key, value) }
    }
  }
}

extension SquirrelInputController {
  // A late callback from a replaced text client cannot adopt or close
  // the current spelling. A missing weak client uses the unavailable path.
  private func ownsClient(_ sender: Any?) -> Bool {
    guard let sender = sender as? IMKTextInput, let client else { return true }
    return sender === client && sender !== closingClient
  }

  // End the old client's spelling before replacing the weak reference.
  // Keep the session and the applied options for AppRetarget's normal diff.
  private func replaceClient(with incoming: IMKTextInput) -> Bool {
    dispatch.cancel { $0 != ObjectIdentifier(incoming) }
    cancelRollingCommit()
    retirePresentation()
    if hasPendingInput, let input = rimeAPI.get_input(session) {
      let old = presentation
      let active = Self.activeController
      let event = active?.eventRevision
      let previous = closingClient
      closingClient = client
      defer { closingClient = previous }
      commitRawFinalization(String(cString: input), schema: currentOperationSchema())
      // insertText may synchronously activate the destination, start a
      // different composition or finish the entire session.
      guard NSApp.squirrelAppDelegate.acceptsInput, session == old.session,
            rimeAPI.find_session(session), !hasPendingInput else { return false }
      if client === incoming && Self.activeController === self { return true }
      guard active === Self.activeController, event == active?.eventRevision,
            presentation.client == old.client, currentApp == old.application else { return false }
    }
    if ownsObservation {
      separateInsertion()
      InputArchiveEngine.shared.noteContinuityCut("retarget")
    }
    client = incoming
    return true
  }

  // IMK can activate a second controller before deactivating the first.
  // Even a shortcut that never draws a new panel transfers input focus.
  private func beginRollingEvent(for sender: Any?) -> Bool {
    eventRevision &+= 1
    // Replacing a client can pump the main loop while closing its old
    // spelling. Invalidate the outgoing focus before that first call.
    if let active = Self.activeController, active !== self {
      active.dispatch.cancel()
      active.cancelRollingCommit()
    }
    // IMK may activate the same client during any of its own calls. It
    // cancels the read but leaves a key or display in progress intact.
    if let incoming = sender as? IMKTextInput, incoming !== client {
      guard replaceClient(with: incoming) else { return false }
    } else if Self.activeController !== self {
      retirePresentation()
    }
    if Self.activeController !== self {
      if let previous = Self.observationController, previous !== self {
        previous.parkedObservation = previous.insertion == nil ? ObservationOwner() : nil
        InputArchiveEngine.shared.noteEmptyInputBoundary()
        InputArchiveEngine.shared.noteContinuityCut("deactivation")
        // A shortcut in the new window may be the only event before
        // deactivation. Retain the old owner for raw finalization only.
        if let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === previous {
          panel.hide()
        }
      }
      // Only a continuously eligible composition can resume an observation.
      if hasPendingInput {
        if let parkedObservation, parkedObservation.canResume {
          let engine = InputArchiveEngine.shared
          engine.lock.lock()
          // Resume the process in the fresh segment. Only a late terminal
          // may refer to the update chain of the interrupted window.
          engine.processId = parkedObservation.process
          engine.processOpen = true
          engine.parentUpdateId = nil
          engine.lock.unlock()
        } else {
          InputArchiveEngine.shared.markCompositionUnobserved()
        }
      }
      parkedObservation = nil
      Self.activeController?.presentationRevision &+= 1
      Self.activeController = self
      Self.observationController = self
    }
    cancelRollingCommit()
    return true
  }

  func cancelRollingCommit() { rollingCommit.cancel() }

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
                         showList: revealedRevision == compositionRevision || delegate.config?.getBool("style/show_rolling_candidates") == true,
                         keepCollapsed: editing || offeredBeforeRefresh)
  }

  private func rollingDestination(for ticket: String) -> RollingCommit.Destination? {
    let delegate = NSApp.squirrelAppDelegate
    guard Self.activeController === self, delegate.acceptsInput, session != 0, let client,
          let panel = delegate.panel, panel.inputController === self,
          !preedit.isEmpty, !chord.pending,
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
    guard NSApp.squirrelAppDelegate.rimeAvailable, let bytes = rimeAPI.propertyBytes(property, in: session, capacity: 32) else { return nil }
    return RollingCommit.ticket(in: bytes)
  }

  private func requestRollingCommit(after generation: UInt, timestamp: TimeInterval) {
    guard generation == rollingCommit.generation,
          let ticket = rollingTicket("rolling_commit_offer"),
          let client, let destination = rollingDestination(for: ticket) else { return }
    rollingCommit.letter(at: timestamp)
    // Count from now, because a generated event can carry any timestamp.
    rollingCommit.wait.afterPause(rollingCommit.pause) { [weak self, session] in self?.advanceRollingCommit(ticket, for: session, signal: .paused) }
    rimeAPI.set_property(session, "rolling_commit_request", ticket)
    // Round-trip to the text client only for a complete spelling. It can
    // reenter handle(), invalidating the generation before we save the mark.
    guard rollingTicket("rolling_commit_open") == ticket || rollingTicket("rolling_commit_check") == ticket else { return }
    let marked = client.markedRange()
    guard rollingDestination(for: ticket) == destination,
          rollingCommit.request(ticket, at: destination, markedRange: marked, after: generation) else { return }
    // Only start the final read after saving the mark. Even an immediate
    // completion cannot arrive inside the markedRange() call above.
    rimeAPI.set_property(session, "rolling_commit_project", ticket)
  }

  // Typing stopped, and this text may not go by itself. Let the writer see
  // the choices before confirming one. The next letter collapses them again.
  private func revealChoices(for ticket: String?) {
    guard Self.activeController === self, !chord.pending, let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self,
          panel.rollingMenu == .collapsed(ticket), validatesClient(), rollingTicket("rolling_commit_offer") == ticket else { return }
    revealedRevision = compositionRevision
    rimeUpdate(refresh: true, clearReservedComments: false)
  }

  func advanceRollingCommit(_ ticket: String, for sessionId: RimeSessionId, signal: RollingCommit.Signal) {
    guard session == sessionId, rollingCommit.awaits(ticket, for: sessionId) else {
      if session == sessionId, signal == .paused { revealChoices(for: ticket) }
      return
    }
    let destination = rollingDestination(for: ticket)
    guard rollingCommit.validate(ticket, for: sessionId, at: destination), let destination, let client else { return }
    let display = presentation
    func sameApplication() -> Bool {
      let bundle = chord.checkingDestination { client.bundleIdentifier() }
      guard rollingCommit.awaits(ticket, for: sessionId) else { return false }
      if display == presentation && resolvedApp(bundle).appChanged {
        discardUnavailable(schema: currentOperationSchema())
        return false
      }
      let current = display == presentation ? rollingDestination(for: ticket) : nil
      return rollingCommit.validate(ticket, for: sessionId, at: current)
    }
    // The first lookup can move the mark. The range lookup can in turn
    // rebind an unchanged proxy. Bracket the final range with app checks.
    guard sameApplication() else { return }
    let marked = client.markedRange()
    let checked = display == presentation ? rollingDestination(for: ticket) : nil
    guard rollingCommit.validate(ticket, for: sessionId, at: checked),
          signal != .inputDrained || sameApplication() else { return }
    switch rollingCommit.resolve(ticket, at: destination, markedRange: marked, signal: signal) {
    case .ignore: return
    case .reveal: return revealChoices(for: ticket)
    case .drainInput:
      return rollingCommit.wait.afterInputDrains { [weak self] in self?.advanceRollingCommit(ticket, for: sessionId, signal: .inputDrained) }
    case .finish: break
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

  // A controller retains observation through its own finalization. A stale
  // panel may still route raw text to the client, never restore ownership.
  var ownsObservation: Bool { Self.observationController === self }

  // The first operation owns the action, including any client lookup.
  // Restore its page classification when a nested callback returns.
  func beginAction(_ name: String, event: NSEvent? = nil) -> String? {
    let engine = InputArchiveEngine.shared
    engine.beginAction(name, eventTimestamp: event?.timestamp)
    let prior = Self.action?.operation
    if Self.action == nil { Self.action = CompositionAction(self) }
    let operation = event.map(SquirrelKeycode.archiveOperation(for:)) ?? name
    Self.action?.operation = operation
    engine.notePendingOperation(operation)
    return prior
  }

  func finishAction(_ prior: String?) {
    InputArchiveEngine.shared.finishAction()
    if let prior {
      Self.action?.operation = prior
      InputArchiveEngine.shared.notePendingOperation(prior)
      return
    }
    let completed = Self.action
    Self.action = nil
    completed?.drain()
  }

  // Keep only the owning identifiers across a transfer. Never save an
  // input string, a candidate page or permission to write to another binding.
  struct ObservationOwner {
    let process, segment, update: String
    let parent: String?
    let binding, revision: String?
    let associated, open: Bool

    // Direct punctuation has no preceding page. Preserve its segment
    // and let the terminal allocate a fresh process after insertText.
    init?(standalone: Bool = false) {
      let engine = InputArchiveEngine.shared
      guard engine.producer.captureEnabled(), !engine.measurementSuppressed,
            !InputArchiveSignals.secureEventInputEnabled() else { return nil }
      let status = engine.producer.localStatus()
      binding = status["binding_generation"]
      revision = status["observed_revision"]
      engine.lock.lock()
      defer { engine.lock.unlock() }
      open = engine.processOpen
      guard (open || standalone), !engine.compositionUnobserved else { return nil }
      process = engine.processId
      segment = engine.segmentId
      update = engine.updateId
      parent = open ? engine.parentUpdateId : nil
      associated = engine.associationValid
    }

    var canResume: Bool {
      let engine = InputArchiveEngine.shared
      let status = engine.producer.localStatus()
      return engine.producer.captureEnabled() && !engine.measurementSuppressed &&
        !InputArchiveSignals.secureEventInputEnabled() && status["binding_generation"] == binding &&
        status["observed_revision"] == revision
    }

    // Called under the observer lock with a still eligible binding.
    func apply(to engine: InputArchiveEngine) {
      (engine.processId, engine.segmentId, engine.updateId, engine.parentUpdateId) = (process, segment, update, parent)
      (engine.processOpen, engine.associationValid, engine.compositionUnobserved) = (open, associated, false)
    }

    // The engine has one current composition. Run its normal terminal
    // gates with the interrupted identity, then restore the newer page.
    // No client call or engine callback occurs inside this scope.
    func finish(_ terminal: () -> Void) {
      guard canResume else { return }
      let engine = InputArchiveEngine.shared
      engine.lock.lock()
      let identifiers = (engine.processId, engine.segmentId, engine.updateId, engine.parentUpdateId)
      let state = (engine.processOpen, engine.associationValid, engine.compositionUnobserved)
      let page = (engine.lastPreedit, engine.lastInputLength, engine.lastRecordedPreedit)
      apply(to: engine)
      engine.lock.unlock()
      terminal()
      engine.lock.lock()
      let loss = engine.segmentId != segment
      (engine.processId, engine.segmentId, engine.updateId, engine.parentUpdateId) = identifiers
      (engine.processOpen, engine.associationValid, engine.compositionUnobserved) = state
      (engine.lastPreedit, engine.lastInputLength, engine.lastRecordedPreedit) = page
      engine.lock.unlock()
      if loss { engine.noteContinuityCut("loss") }
    }
  }

  func finishInterrupted(_ owner: ObservationOwner?, replaced: Bool = false, _ terminal: @escaping () -> Void) {
    guard let owner, owner.canResume else { return }
    guard let action = Self.action else { return owner.finish(terminal) }
    action.complete(for: self, replaced: replaced) { owner.finish(terminal) }
  }

  func noteUnavailable(schema: String) {
    separateInsertion()
    if ownsObservation {
      InputArchiveEngine.shared.recordUnavailable(schema: schema)
    } else {
      finishInterrupted(parkedObservation) { InputArchiveEngine.shared.recordUnavailable(schema: schema) }
    }
    parkedObservation = nil
  }

  private var observationIdentity: (String, String, String) {
    let engine = InputArchiveEngine.shared
    engine.lock.lock()
    defer { engine.lock.unlock() }
    return (engine.processId, engine.segmentId, engine.updateId)
  }

  func commitRawFinalization(_ text: String, schema: String) {
    let target = composition
    let previous = resolvingRaw
    resolvingRaw = (target, previous?.target == target ? previous?.mode : nil)
    defer { resolvingRaw = previous }
    separateInsertion()
    if let client {
      // The same proxy may now address another app. A previous key's
      // check cannot authorize this delivery. Looking up the app can
      // itself close this spelling, start another or tear down Rime.
      let bundle = chord.checkingDestination { client.bundleIdentifier() }
      guard target == composition, NSApp.squirrelAppDelegate.rimeAvailable,
            rimeAPI.find_session(session), let input = rimeAPI.get_input(session),
            String(cString: input) == text else { return }
      if resolvedApp(bundle).appChanged {
        discardUnavailable(schema: schema)
        return
      }
    }
    // Exit a menu only after verifying its owner. Both the switcher and
    // a pending chord can conceal text from the initial get_input call.
    guard rimeAPI.dismissSwitcher(session) else {
      abandonSwitcher(schema: schema)
      show(preedit: "", selRange: NSRange(location: 0, length: 0), caretPos: 0)
      return
    }
    if chord.pending { releaseChord() }
    var delivery = rimeAPI.takeCommittedText(session) ?? ""
    if let input = rimeAPI.get_input(session) { delivery += String(cString: input) }
    dispatch.cancel { $0 == composition.client }
    // The pending spelling has been copied. Consume it before insertText
    // can recursively finalize it or start the client's next composition.
    compositionRevision &+= 1
    rimeAPI.clear_composition(session)
    if let mode = resolvingRaw?.mode { rimeAPI.set_option(session, "ascii_mode", mode) }
    hidePalettes()
    if delivery.isEmpty {
      if ownsObservation { InputArchiveEngine.shared.noteEmptyInputBoundary() }
      parkedObservation = nil
      show(preedit: "", selRange: NSRange(location: 0, length: 0), caretPos: 0)
    } else {
      insert(delivery, schema: schema, raw: true)
    }
  }

  // A custom binding may intercept both cancel keys. Never transfer
  // the inaccessible underlying session to another client.
  func abandonSwitcher(schema: String) {
    destroySession()
    retirePresentation()
    noteUnavailable(schema: schema)
  }

  func discardUnavailable(schema: String) {
    cancelRollingCommit()
    guard rimeAPI.dismissSwitcher(session) else { return abandonSwitcher(schema: schema) }
    if chord.pending { releaseChord() }
    _ = rimeAPI.takeCommittedText(session)
    compositionRevision &+= 1
    rimeAPI.clear_composition(session)
    retirePresentation()
    noteUnavailable(schema: schema)
  }

  // Any operation that can publish or finish a suffix inside insertText
  // must first detach the prefix. Its call owns the previous identifiers
  // until it returns. Only exclusion follows the suffix into its process.
  func separateInsertion() {
    if insertion != nil && ownsObservation {
      finishInsertion { InputArchiveEngine.shared.noteEmptyInputBoundary() }
    }
  }

  // A terminal resets the engine's exclusion flag. Carry it across only
  // a partial insertion, including one interrupted by a nested key.
  func finishInsertion(confirmed: Bool = true, _ end: () -> Void) {
    let archive = InputArchiveEngine.shared
    let protect = insertion?.protectsRemainder(
      eligible: confirmed && !archive.compositionUnobserved && !archive.measurementSuppressed &&
        archive.producer.captureEnabled() && !InputArchiveSignals.secureEventInputEnabled()
    ) == true
    insertion = nil
    end()
    if protect { archive.markCompositionUnobserved() }
  }

  // Use the schema read for this operation and verify ownership across
  // insertText. A reentrant update must never close its successor's process.
  func insert(_ text: String, schema: String, raw: Bool) {
    let archive = InputArchiveEngine.shared
    let target = presentation
    let observing = ownsObservation
    let eligible = schema == InputArchive.supportedSchema && archive.producer.captureEnabled() &&
      !archive.measurementSuppressed && !InputArchiveSignals.secureEventInputEnabled()
    if observing {
      let remaining = !raw && rimeAPI.get_input(session).map { $0.pointee != 0 } == true
      insertion = CompositionInsertion(hasRemainder: remaining, excluded: !eligible || archive.compositionUnobserved)
      // A nested refresh or global finalization can observe the suffix
      // inside insertText, even before another key publishes metadata.
      if remaining && !eligible { archive.markCompositionUnobserved() }
    }
    preedit = ""
    guard let client else {
      finishInsertion(confirmed: false) { noteUnavailable(schema: schema) }
      return
    }
    let identity = observationIdentity
    let owner = observing ? ObservationOwner(standalone: eligible) : parkedObservation
    parkedObservation = nil
    let callStart = InputArchiveClock.now()
    client.insertText(text, replacementRange: .empty)
    let returned = InputArchiveClock.now()
    let current = observing && ownsObservation && insertion != nil && identity.0 == observationIdentity.0
    // A new client can activate inside the old client's insertText.
    // Only the interrupted owner may attest to that completed call.
    let transferred = !current && owner != nil && self.client != nil && self.client !== client
    let unchanged = self.client === client && currentApp == target.application
    let confirmed = eligible && owner?.canResume == true && (!current || identity == observationIdentity) &&
      session == target.session && (unchanged || transferred) &&
      NSApp.squirrelAppDelegate.rimeAvailable && currentOperationSchema() == schema
    func terminal() {
      archive.noteCommitCall(start: callStart, end: returned)
      if !confirmed {
        archive.recordUnknown(schema: "")
      } else if raw {
        archive.recordRaw(text, schema: schema)
      } else {
        archive.recordCommit(text, schema: schema)
      }
    }
    if current {
      finishInsertion(confirmed: confirmed, terminal)
    } else {
      insertion = nil
      if !confirmed { archive.markActionFrame(excluded: true) }
      let replaced = observing && archive.processOpen && identity.0 != observationIdentity.0
      finishInterrupted(owner, replaced: replaced, terminal)
    }
  }

  @discardableResult
  func releaseChord() -> Bool {
    guard !rimeAPI.switcherActive(session) else { return false }
    var processed = false
    for key in chord.take() {
      if ownsObservation { publishArchiveMetadata() }
      if rimeAPI.process_key(session, Int32(key.code), Int32(key.modifiers)) { processed = true }
    }
    return processed
  }

  func onChordTimer(_ timer: Timer) {
    guard !rimeAPI.switcherActive(session) else { return }
    let target = composition
    let eligible = validatesClient()
    // A new chord can start while IMK resolves the old destination.
    guard timer === chord.timer else { return }
    if eligible {
      if releaseChord() { rimeUpdate() }
    } else if client == nil && hasPendingInput {
      discardUnavailable(schema: currentOperationSchema())
    } else if target != composition && hasPendingInput {
      // A repeated key advances the revision without replacing the
      // chord or its one-shot timer. Recheck this same pending release.
      chord.retry(timer)
    }
  }

  func createSession() {
    cancelRollingCommit()
    guard NSApp.squirrelAppDelegate.acceptsInput else { return }
    if ownsObservation { InputArchiveEngine.shared.noteContinuityCut("session_recreation") }
    appliedAppOptions = nil
    appOptionDefaults = [:]
    chord.take()
    session = rimeAPI.create_session()
    schemaId = ""
    if session != 0, let keys = NSApp.squirrelAppDelegate.config?.allAppOptionKeys() {
      for key in keys {
        appOptionDefaults[key] = rimeAPI.get_option(session, key)
      }
    }
    InputArchiveEngine.shared.reloadConfiguration()
  }

  func stillActive(_ target: CompositionPresentation) -> Bool {
    NSApp.squirrelAppDelegate.acceptsInput && Self.activeController === self && ownsObservation &&
      target == composition && (session == 0 || rimeAPI.find_session(session))
  }

  func resolvedApp(_ bundle: String?) -> ResolvedAppIdentity {
    AppRetarget.resolveApp(bundleIdentifier: bundle, currentApp: currentApp, nextUnknownIndex: Self.unknownAppCnt)
  }

  // Events not accompanied by an IMK sender must never retarget the
  // existing spelling. The lookup itself can cause another event.
  func validatesClient(setting mode: Bool? = nil) -> Bool {
    let target = composition
    let previous = checkingClient
    let nested = previous?.target.sameDestination(as: target) == true
    if nested, let mode { checkingClient?.mode = mode; return false }
    guard NSApp.squirrelAppDelegate.acceptsInput, previous?.target != target, let client,
          session != 0, rimeAPI.find_session(session) else { return false }
    // Suppress recursive refreshes of the same spelling only. A nested
    // key can already own a new suffix that needs its own validation.
    let active = Self.activeController
    checkingClient = (target, mode)
    let bundle = chord.checkingDestination { client.bundleIdentifier() }
    let requested = checkingClient?.mode
    checkingClient = previous
    guard NSApp.squirrelAppDelegate.acceptsInput, target.sameDestination(as: composition), rimeAPI.find_session(session) else { return false }
    guard !resolvedApp(bundle).appChanged else {
      if target == composition && hasPendingInput { discardUnavailable(schema: currentOperationSchema()) }
      return false
    }
    // The mode belongs to the client, even if another key edited the
    // spelling. Only the outer check applies the latest setting.
    if let requested, active === Self.activeController {
      if nested { checkingClient?.mode = requested } else { applyASCIIMode(requested) }
    }
    return target == composition
  }

  func applyClientAppOptions() -> Bool {
    // A normal event queries once. A queued key also checks the proxy
    // again after the preceding key had a chance to call the client.
    var target = composition
    // Without a client there was no retarget. Let the engine consume
    // the key and report an unavailable insertion in its original segment.
    guard let client else { return stillActive(target) }
    let incomingBundle = chord.checkingDestination { client.bundleIdentifier() }
    let identity = resolvedApp(incomingBundle)
    // A nested activation may already have discarded the old app's
    // spelling. Only adopt the exact binding confirmed for this key.
    if !identity.appChanged, dispatch.confirmedHandoff(from: target, to: composition) { target = composition }
    if !identity.appChanged { target.application = identity.name }
    guard stillActive(target) else { return false }
    if !identity.appChanged, appliedAppOptions != nil, session != 0 {
      currentApp = identity.name
      Self.unknownAppCnt = identity.nextUnknownIndex
      return true
    }
    if identity.appChanged {
      // The same proxy can report a different application. It no longer
      // addresses the old app, so never deliver that spelling through it.
      if !currentApp.isEmpty && hasPendingInput {
        discardUnavailable(schema: currentOperationSchema())
      }
      if !preedit.isEmpty { retirePresentation() }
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
          rimeAPI.set_property(session, "client_app", currentApp)
        }
      }
    }
    return true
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
    dispatch.cancel()
    cancelRollingCommit()
    if session != 0 {
      if (NSApp?.delegate as? SquirrelApplicationDelegate)?.rimeAvailable == true {
        _ = rimeAPI.destroy_session(session)
      }
      session = 0
    }
    chord.take()
  }

  func processKey(_ rimeKeycode: UInt32, modifiers rimeModifiers: UInt32) -> Bool {
    // Raw delivery can close a switcher without drawing another page.
    // Its cached schema cannot own the next client's first chord.
    if schemaId == ".default" && !rimeAPI.switcherActive(session) { schemaId = "" }
    publishArchiveMetadata()
    if let panel = NSApp.squirrelAppDelegate.panel {
      rimeAPI.setLayout(session, linear: panel.linear, vertical: panel.vertical)
    }
    let handled = rimeAPI.process_key(session, Int32(rimeKeycode), Int32(rimeModifiers))

    if handled {
      if schemaId == ".default" || rimeAPI.switcherActive(session) { return handled }
      if SquirrelKeycode.isChordingKey(rimeKeycode) && rimeAPI.get_option(session, "_chord_typing") {
        let duration = NSApp.squirrelAppDelegate.config?.getDouble("chord_duration") ?? 0
        chord.add(rimeKeycode, modifiers: rimeModifiers, duration: duration) { [weak self] in self?.onChordTimer($0) }
      } else if (rimeModifiers & kReleaseMask.rawValue) == 0 {
        chord.take()
      }
    } else if SquirrelKeycode.returnsToVimCommandMode(rimeKeycode, modifiers: rimeModifiers),
              rimeAPI.get_option(session, "vim_mode"), !rimeAPI.get_option(session, "ascii_mode") {
      rimeAPI.set_option(session, "ascii_mode", true)
    }
    return handled
  }

  func refreshStatus() -> (schema: String, offeredBeforeRefresh: Bool) {
    let schema = currentOperationSchema()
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
  // Preserve reserved comment marks when librime requests a UI-only refresh.
  func rimeUpdate(refresh: Bool = false, clearReservedComments: Bool = true, deleting: Bool = false, restoring: Bool = false) {
    separateInsertion()
    presentationRevision &+= 1
    // Invalidate the previous menu before any client call can pump
    // events using its hit targets against the new engine context.
    if let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self { panel.resetInteraction() }
    let update = presentation
    let palette = paletteRevision
    if clearReservedComments {
      specialCommentIndices = [:]
    }
    if chord.pending && schemaId == ".default" && !rimeAPI.switcherActive(session) {
      releaseChord()
    }
    let committed = restoring ? nil : rimeAPI.takeCommittedText(session)
    // A UI-only redraw can supersede a menu without replacing its
    // spelling. Equal strings after a real edit are still distinct.
    if !refresh || committed != nil { compositionRevision &+= 1 }
    let status = refreshStatus()
    if let committed {
      // Clear this menu and its click targets before the client can
      // transfer focus, even if the successor only handles a shortcut.
      hidePalettes(immediately: false)
      insert(committed, schema: status.schema, raw: false)
    }
    guard update == presentation, Self.activeController === self else { return }
    // The same IMK proxy may now point into a different application.
    // Even a complete commit could otherwise clear the new app's mark.
    if committed != nil {
      guard validatesClient(), update == presentation, Self.activeController === self else { return }
    }

    var ctx = RimeContext_stdbool.rimeStructInit()
    if rimeAPI.get_context(session, &ctx) {
      let menu = rollingMenu(for: ctx, deleting: deleting, offeredBeforeRefresh: status.offeredBeforeRefresh)
      let (raw, marked) = ctx.copiedPreedit(inline: inlinePreedit, candidate: inlineCandidate && !menu.hidesChoices)
      let (candidates, comments, labels) = ctx.copiedMenu()
      let page = Int(ctx.menu.page_no)
      let lastPage = ctx.menu.is_last_page

      let highlightedIndex = Int(ctx.menu.highlighted_candidate_index)
      _ = rimeAPI.free_context(&ctx)
      // Observe the engine page before a client callback can hide it,
      // replace the composition or finalize Rime. Exclusion of an unseen
      // prefix must survive a later return to ordinary input.
      if !restoring {
        InputArchiveEngine.shared.observe(InputArchiveSnapshot(
          schemaId: status.schema, preedit: raw.text, candidates: candidates, comments: comments,
          highlighted: highlightedIndex, page: page, lastPage: lastPage,
          caretUTF16: raw.caret, inputLength: raw.text.utf8.count,
          application: currentApp, clientPresent: client != nil, operation: ""
        ))
      }

      // A client can trigger global cleanup in setMarkedText or attributes.
      // Route it to this composition before either call.
      if client != nil, let panel = NSApp.squirrelAppDelegate.panel, panel.inputController !== self {
        if panel.inputController != nil { panel.hide() }
        panel.inputController = self
      }
      // A dismissed panel must leave the suffix visible and editable.
      let display = palette == paletteRevision ? marked : raw
      show(preedit: display.text, selRange: display.selection, caretPos: display.caret)

      // setMarkedText can reenter handle() and publish a newer menu.
      if update == presentation && palette == paletteRevision {
        showPanel(menu: menu, preedit: inlinePreedit ? "" : raw.text, selRange: raw.selection, caretPos: raw.caret,
                  candidates: candidates, comments: comments, labels: labels, highlighted: highlightedIndex,
                  page: page, lastPage: lastPage)
      }
      // Hiding the panel during either IMK call can leave a full-width
      // placeholder as the only visible text. Restore the spelling once.
      if palette != paletteRevision, update == presentation, preedit != raw.text,
         validatesClient(), update == presentation {
        show(preedit: raw.text, selRange: raw.selection, caretPos: raw.caret)
      }
    } else {
      // No context remains after this key. Clear the panel now, but do not wait
      // for window-server removal; deactivation still hides immediately.
      if !restoring {
        InputArchiveEngine.shared.observe(InputArchiveSnapshot(
          schemaId: status.schema, preedit: "", candidates: [], comments: [],
          highlighted: 0, page: 0, lastPage: true, caretUTF16: 0, inputLength: 0,
          application: currentApp, clientPresent: client != nil, operation: ""
        ))
      }
      hidePalettes(immediately: false)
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
    let palette = paletteRevision
    var inputPos = NSRect()
    if !menu.hidesChoices || !preedit.isEmpty {
      client.attributes(forCharacterIndex: 0, lineHeightRectangle: &inputPos)
    }
    // A nested key during the client round-trip owns the new presentation.
    if update == presentation, palette == paletteRevision, let panel = NSApp.squirrelAppDelegate.panel, panel.inputController === self {
      panel.position = inputPos
      panel.update(preedit: preedit, selRange: selRange, caretPos: caretPos,
                   candidates: menu.hidesChoices ? [] : candidates, comments: menu.hidesChoices ? [] : comments,
                   labels: menu.hidesChoices ? [] : labels, highlighted: highlighted, page: page,
                   lastPage: menu.hidesChoices || lastPage, update: true, collapsed: menu.hidesChoices)
      if update == presentation && palette == paletteRevision && panel.inputController === self {
        panel.publish(menu, for: update)
      }
      InputArchiveEngine.shared.markEndpoint("panel_update")
    }
  }

  private func handleASCIIModeToggle(_ notification: Notification) {
    cancelRollingCommit()
    guard let enableASCII = notification.object as? Bool else { return }
    guard NSApp.squirrelAppDelegate.acceptsInput, session != 0 && rimeAPI.find_session(session) else { return }
    // Dismissing the switcher or releasing a chord can reveal a different
    // spelling. Let the raw delivery collect it before changing mode.
    if resolvingRaw?.target == composition {
      checkingClient?.mode = nil
      resolvingRaw?.mode = enableASCII
    } else if hasPendingInput || checkingClient != nil {
      _ = validatesClient(setting: enableASCII)
    } else { applyASCIIMode(enableASCII) }
  }

  private func applyASCIIMode(_ enableASCII: Bool) {
    cancelRollingCommit()
    guard rimeAPI.dismissSwitcher(session) else { return }
    if chord.pending { releaseChord() }
    rimeAPI.set_option(session, "ascii_mode", enableASCII)
    rimeUpdate(refresh: true)
  }

  private func reportASCIIMode(_: Notification) {
    guard client != nil, NSApp.squirrelAppDelegate.acceptsInput, session != 0, rimeAPI.find_session(session) else { return }
    let status = rimeAPI.get_option(session, "ascii_mode") ? "ascii" : "nascii"
    DistributedNotificationCenter.default().postNotificationName(.init("SquirrelASCIIModeResponse"), object: status)
  }
}
