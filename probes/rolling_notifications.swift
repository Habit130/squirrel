// Only linked by the optional reader probe, in place of InputSource.swift.
// The controller and the notification handler are the production versions.
import AppKit

enum SquirrelInstaller {
  enum InputMode: String {
    case hans = "im.rime.inputmethod.Squirrel.Hans"
    case hant = "im.rime.inputmethod.Squirrel.Hant"
  }

  static func currentInputSourceID() -> String? { InputMode.hans.rawValue }
}

extension InputArchiveFrontendHarness {
  static func checkRollingNotifications(_ first: SquirrelInputController, _ second: SquirrelInputController,
                                        _ other: RecordingTextClient) {
    // Only the simulated text client is present in this process.
    let previousSignal = InputArchiveSignals.secureEventInputEnabled
    var secure = true
    InputArchiveSignals.secureEventInputEnabled = { secure }
    defer { InputArchiveSignals.secureEventInputEnabled = previousSignal }
    var location = 0
    client.markProvider = {
      NSRange(location: location, length: client.marked.last?.utf16.count ?? 0)
    }
    defer { client.markProvider = nil }
    func spin(until condition: () -> Bool) {
      let limit = Date().addingTimeInterval(5)
      while !condition() && Date() < limit {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
      }
    }
    client.reset()
    type("nihao")
    let protected = first.archiveSessionProperty("rolling_commit_offer")
    expect(!protected.isEmpty && first.archiveSessionProperty("rolling_commit_request") != protected,
           "a secure input started a read")
    clearComposition()
    secure = false
    func menu() -> RollingCommit.Menu { NSApp.squirrelAppDelegate.panel?.rollingMenu ?? .normal }
    // These two characters have no record. A stop opens the choices and sends nothing.
    client.reset()
    type("haohao")
    let unsure = first.archiveSessionProperty("rolling_commit_offer")
    expect(!unsure.isEmpty && menu() == .collapsed(unsure), "typing did not collapse choices")
    expect(first.archiveSessionProperty("rolling_commit_project") != unsure, "read for an uncertain word")
    spin { !menu().hidesChoices || !client.inserts.isEmpty }
    expect(menu() == .listed(unsure) && NSApp.squirrelAppDelegate.panel?.showsFirstCandidate(inlinePreview: nil) == true,
           "a stop did not open the choices")
    expect(client.inserts.isEmpty, "an uncertain word was sent")
    type("n")
    expect(menu().hidesChoices, "the next letter left the choices open")
    // An edited spelling is never sent, so a stop there opens the choices too.
    sendKey(51, "\u{8}")
    expect(menu() == .collapsed(nil), "deleting opened the choices at once")
    spin { !menu().hidesChoices }
    expect(menu() == .normal && client.inserts.isEmpty, "a stop after deleting did not open the choices")
    sendKey(49, " ")
    expect(client.inserts.count == 1, "manual selection did not insert once")
    // One explicit choice is enough of a record for a word without rivals.
    client.reset()
    type("nihao")
    sendKey(49, " ")
    expect(client.inserts == ["你好"], "the word could not be chosen")
    client.reset()
    type("nihao")
    let ticket = first.archiveSessionProperty("rolling_commit_offer")
    expect(!ticket.isEmpty, "missing rolling offer")
    expect(NSApp.squirrelAppDelegate.panel?.rollingMenu.hidesChoices == true, "typing did not collapse choices")
    expect(first.archiveSessionProperty("rolling_commit_request") == ticket, "missing frontend request")
    expect(first.archiveSessionProperty("rolling_commit_project") == ticket, "missing read request")
    // The test reader answers at once. That says nothing about typing.
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    expect(client.inserts.isEmpty, "a finished read was taken for a stop")
    spin { !client.inserts.isEmpty }
    expect(client.inserts == ["你好"], "a stop did not insert once")
    expect(first.archiveSessionProperty("rolling_commit_finish") == ticket, "wrong completion ticket")
    guard !client.inserts.isEmpty else { return }

    checkRollingHandoff(first, second, other)
    client.reset()
    type("nihao")
    let next = first.archiveSessionProperty("rolling_commit_offer")
    // Bracket the order-zero delivery observer. A duplicate or refined
    // read can add more client queries before this run loop phase.
    var draining = false
    let activity = CFRunLoopActivity.beforeWaiting.rawValue
    let start = CFRunLoopObserverCreateWithHandler(nil, activity, true, -1) { _, _ in draining = true }
    let end = CFRunLoopObserverCreateWithHandler(nil, activity, true, 1) { _, _ in draining = false }
    CFRunLoopAddObserver(CFRunLoopGetMain(), start, .defaultMode)
    CFRunLoopAddObserver(CFRunLoopGetMain(), end, .defaultMode)
    defer {
      CFRunLoopObserverInvalidate(start)
      CFRunLoopObserverInvalidate(end)
      client.bundleBarrier = nil
    }
    func moveBeforeRangeCheck() {
      if draining { location += 1 } else { client.bundleBarrier = moveBeforeRangeCheck }
    }
    client.bundleBarrier = moveBeforeRangeCheck
    spin { location != 0 }
    expect(location == 1 && !next.isEmpty && next != ticket, "missing delivery callback")
    expect(client.inserts.isEmpty && first.archiveSessionProperty("rolling_commit_finish") != next,
           "delivered to a moved mark")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput == "nihao", "lost editable suffix")
    sendKey(49, " ")
    expect(client.inserts == ["你好"], "manual selection after cancellation did not insert once")

    client.bundleBarrier = nil
    client.reset()
    let bundle = client.bundle
    type("nihao")
    let rebound = first.archiveSessionProperty("rolling_commit_offer")
    let original = client.markProvider
    var recheckedApplication = false
    client.markProvider = {
      if draining {
        client.bundle = "org.rime.changed"
        client.bundleBarrier = { recheckedApplication = true }
      }
      return original?() ?? NSRange(location: NSNotFound, length: 0)
    }
    spin { client.bundle != bundle }
    client.markProvider = original
    expect(recheckedApplication && client.bundle != bundle && client.inserts.isEmpty &&
           first.archiveSessionProperty("rolling_commit_finish") != rebound,
           "the same marked range in a different application received the last word")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput?.isEmpty == true,
           "changed target retained a pending last word")
    client.bundle = bundle
    client.reset()
    var marks = -1
    client.insertBarrier = {
      marks = client.marked.count
      client.bundle = "org.rime.rebound"
    }
    for key in "nihaonihaonihao" {
      type(String(key))
      if marks >= 0 { break }
    }
    expect(client.inserts == ["你好"] && marks == client.marked.count,
           "inserted a prefix and marked its suffix in a different app")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput?.isEmpty == true,
           "rebound client inherited the suffix")
    client.insertBarrier = nil
    client.bundle = bundle

    client.reset()
    type("n")
    marks = -1
    client.bundleBarrier = {
      client.insertBarrier = { marks = client.marked.count }
      for key in "ihaonihaonihao" {
        type(String(key))
        if marks >= 0 { break }
      }
    }
    NotificationCenter.default.post(name: .init("SquirrelSetASCIIModeNotification"), object: false)
    let suffix = first.compositionFinalizationState(rimeAvailable: true).pendingInput ?? ""
    expect(marks >= 0 && client.marked.count > marks && !suffix.isEmpty && client.inserts == ["你好"],
           "an outer application lookup suppressed the new marked spelling")
    client.bundleBarrier = nil
    client.insertBarrier = nil
    first.commitComposition(client)
    expect(client.inserts == ["你好", suffix], "nested prefix lost or duplicated the remainder")

    // The prefix already replaced the old marked text. The other
    // controller takes focus before the new mark can be published.
    for shortcut in [false, true] {
      client.reset()
      marks = -1
      client.insertBarrier = {
        marks = client.marked.count
        second.activateServer(other)
      }
      for key in "nihaonihaonihao" {
        type(String(key))
        if marks >= 0 { break }
      }
      client.insertBarrier = nil
      let pending = first.compositionFinalizationState(rimeAvailable: true).pendingInput ?? ""
      expect(marks == client.marked.count && !pending.isEmpty && client.inserts == ["你好"],
             "missing interrupted suffix")
      let request = first.archiveSessionProperty("rolling_commit_request")
      if shortcut {
        let command = keyEvent(keyCode: 8, characters: "c", flags: .command)
        expect(!first.handle(command, client: client), "shortcut swallowed on return")
      } else {
        first.activateServer(client)
      }
      expect(client.marked.count > marks && client.marked.last?.isEmpty == false,
             "return left the suffix invisible")
      expect(first.archiveSessionProperty("rolling_commit_request") == request,
             "restoring the suffix started a new read")
      first.commitComposition(client)
      expect(client.inserts == ["你好", pending], "return lost or duplicated the suffix")
    }
  }

  static func checkRollingHandoff(_ first: SquirrelInputController, _ second: SquirrelInputController,
                                  _ other: RecordingTextClient) {
    let incoming = RecordingTextClient()
    incoming.bundle = "org.rime.incoming"
    for lookup in [true, false] {
      for shortcut in [false, true] {
        other.reset()
        second.activateServer(other)
        let letter = keyEvent(keyCode: 45, characters: "n", flags: [])
        expect(second.handle(letter, client: other), "previous client could not compose")
        first.activateServer(client)
        client.reset()
        type("nihao")
        let ticket = first.archiveSessionProperty("rolling_commit_offer")
        expect(!ticket.isEmpty && first.archiveSessionProperty("rolling_commit_project") == ticket,
               "expected a pending read before reusing the other controller")
        var entered = false
        let pump = {
          entered = true
          // Longer than the pause of a writer without a known rhythm.
          RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        }
        if lookup { other.bundleBarrier = pump } else { other.insertBarrier = pump }
        if shortcut {
          let command = keyEvent(keyCode: 8, characters: "c", flags: .command)
          expect(!second.handle(command, client: incoming), "incoming shortcut swallowed")
        } else {
          second.activateServer(incoming)
        }
        expect(entered && other.inserts == ["n"] && incoming.inserts.isEmpty, "previous client did not finish once")
        expect(client.inserts.isEmpty && first.archiveSessionProperty("rolling_commit_finish") != ticket,
               "automatic delivery ran inside the other controller's handoff")
        first.commitComposition(client)
        expect(client.inserts == ["nihao"], "cancelled spelling was unavailable for raw delivery")
      }
    }
    first.activateServer(client)
  }
}
