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
  static func checkRollingNotifications(_ first: SquirrelInputController) {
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
    client.reset()
    type("nihao")
    let ticket = first.archiveSessionProperty("rolling_commit_offer")
    expect(!ticket.isEmpty, "missing rolling offer")
    expect(NSApp.squirrelAppDelegate.panel?.rollingMenu.hidesChoices == true, "typing did not collapse choices")
    expect(first.archiveSessionProperty("rolling_commit_request") == ticket, "missing frontend request")
    expect(first.archiveSessionProperty("rolling_commit_project") == ticket, "missing read request")
    spin { !client.inserts.isEmpty }
    expect(client.inserts == ["你好"], "reader completion did not insert once")
    expect(first.archiveSessionProperty("rolling_commit_finish") == ticket, "wrong completion ticket")
    guard !client.inserts.isEmpty else { return }

    client.reset()
    type("nihao")
    let next = first.archiveSessionProperty("rolling_commit_offer")
    // The first read schedules delivery. The final bundle query moves the
    // mark without an intervening key or a different application identity.
    client.bundleBarrier = { client.bundleBarrier = { location += 1 } }
    spin { location != 0 }
    expect(location == 1 && !next.isEmpty && next != ticket, "missing delivery callback")
    expect(client.inserts.isEmpty && first.archiveSessionProperty("rolling_commit_finish") != next,
           "delivered to a moved mark")
    expect(first.compositionFinalizationState(rimeAvailable: true).pendingInput == "nihao", "lost editable suffix")
    sendKey(49, " ")
    expect(client.inserts == ["你好"], "manual selection after cancellation did not insert once")
  }
}
