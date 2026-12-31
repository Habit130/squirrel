//
//  rolling_commit_probe.swift
//  Squirrel
//

import Foundation

@main
enum RollingCommitProbe {
  static func main() {
    let first = NSObject()
    let second = NSObject()
    let source = RollingCommit.Destination(session: 1, client: ObjectIdentifier(first), markedLength: 3, inputSource: "A")
    let moved = RollingCommit.Destination(session: 1, client: ObjectIdentifier(second), markedLength: 3, inputSource: "A")
    let recreated = RollingCommit.Destination(session: 2, client: ObjectIdentifier(first), markedLength: 3, inputSource: "A")
    let changed = RollingCommit.Destination(session: 1, client: ObjectIdentifier(first), markedLength: 4, inputSource: "A")
    let switched = RollingCommit.Destination(session: 1, client: ObjectIdentifier(first), markedLength: 3, inputSource: "B")
    let marked = NSRange(location: 10, length: 3)
    func ticket(_ string: String) -> String? {
      RollingCommit.ticket(in: string.utf8CString.map { $0 })
    }

    precondition(ticket("1 42") == "1 42")
    precondition(ticket("1 \(UInt64.max)") != nil)
    for value in ["", "1", "2 42", "1 0", "1 01", "1 +3", "1 4 2", "1 18446744073709551616", "1 好"] {
      precondition(ticket(value) == nil)
    }
    precondition(RollingCommit.ticket(in: [49, 32, 50]) == nil, "unterminated buffer")
    for key in UInt32(0)...128 {
      precondition(RollingCommit.canRequest(handled: true, key: key, modifiers: 0) == (97...122).contains(key))
      precondition(!RollingCommit.canRequest(handled: false, key: key, modifiers: 0))
      precondition(!RollingCommit.canRequest(handled: true, key: key, modifiers: 1))
    }

    var state = RollingCommit()
    let interrupted = state.generation
    state.cancel()
    precondition(!state.request("1 1", at: source, markedRange: marked, canExtend: false, after: interrupted), "rendering reentered the controller")
    precondition(state.request("1 2", at: source, markedRange: marked, canExtend: false, after: state.generation))
    state.cancel()
    precondition(state.request("1 3", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(!state.take("1 2", at: source, markedRange: marked, now: 1), "stale reader result")
    for other in [moved, recreated, changed, switched] {
      precondition(!state.take("1 3", at: other, markedRange: marked, now: 1))
    }
    precondition(state.take("1 3", at: source, markedRange: marked, now: 1))
    precondition(!state.take("1 3", at: source, markedRange: marked, now: 1), "duplicate response")

    for invalid in [NSRange(location: NSNotFound, length: 3), NSRange(location: 0, length: NSNotFound),
                    NSRange(location: 0, length: 0), NSRange(location: 0, length: 2)] {
      precondition(!state.request("1 4", at: source, markedRange: invalid, canExtend: false, after: state.generation))
      precondition(state.request("1 4", at: source, markedRange: marked, canExtend: false, after: state.generation))
      precondition(!state.take("1 4", at: source, markedRange: invalid, now: 1))
      precondition(!state.matches("1 4", at: source))
    }
    precondition(state.request("1 6", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(!state.take("1 6", at: source, markedRange: NSRange(location: 12, length: 3), now: 1), "moved mark")
    precondition(state.request("1 5", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(state.matches("1 5", at: source))
    state.cancel()
    precondition(!state.take("1 5", at: source, markedRange: marked, now: 1), "client lookup reentered")
    func letter(_ time: TimeInterval) {
      state.cancel()
      state.letter(at: time)
    }
    // Simulate xian, including a long gap at the start of the word.
    for instant in [10.0, 10.75, 10.81, 10.87] { letter(instant) }
    precondition(state.request("1 7", at: source, markedRange: marked, canExtend: true, after: state.generation))
    precondition(!state.take("1 7", at: source, markedRange: marked, now: 10.91), "early answer between two keys")
    precondition(!state.take("1 7", at: source, markedRange: marked, now: 11), "no delayed retry")
    letter(10.93) // g
    precondition(state.request("1 8", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(state.take("1 8", at: source, markedRange: marked, now: 10.96), "closed spelling")
    for instant in [20.0, 20.05, 20.10, 20.15] { letter(instant) }
    precondition(state.request("1 9", at: source, markedRange: marked, canExtend: true, after: state.generation))
    precondition(state.take("1 9", at: source, markedRange: marked, now: 20.23), "natural break after xian")
    precondition(!state.take("1 9", at: source, markedRange: marked, now: 20.24), "delivered once")
    state.cancel() // An intervening edit or session recreation breaks the cadence.
    letter(30)
    precondition(state.request("1 10", at: recreated, markedRange: marked, canExtend: true, after: state.generation))
    precondition(state.take("1 10", at: recreated, markedRange: marked, now: 30.01), "first key of a new session")
    print("Rolling commit handoff passed")
  }
}
