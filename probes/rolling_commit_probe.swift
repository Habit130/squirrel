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
    precondition(!state.request("1 1", at: source, markedRange: marked, after: interrupted), "rendering reentered the controller")
    precondition(state.request("1 2", at: source, markedRange: marked, after: state.generation))
    state.cancel()
    precondition(state.request("1 3", at: source, markedRange: marked, after: state.generation))
    precondition(!state.take("1 2", at: source, markedRange: marked), "stale reader result")
    for other in [moved, recreated, changed, switched] {
      precondition(!state.take("1 3", at: other, markedRange: marked))
    }
    precondition(state.take("1 3", at: source, markedRange: marked))
    precondition(!state.take("1 3", at: source, markedRange: marked), "duplicate response")

    for invalid in [NSRange(location: NSNotFound, length: 3), NSRange(location: 0, length: NSNotFound),
                    NSRange(location: 0, length: 0), NSRange(location: 0, length: 2)] {
      precondition(!state.request("1 4", at: source, markedRange: invalid, after: state.generation))
      precondition(state.request("1 4", at: source, markedRange: marked, after: state.generation))
      precondition(!state.take("1 4", at: source, markedRange: invalid))
      precondition(!state.matches("1 4", at: source))
    }
    precondition(state.request("1 6", at: source, markedRange: marked, after: state.generation))
    precondition(!state.take("1 6", at: source, markedRange: NSRange(location: 12, length: 3)), "moved mark")
    precondition(state.request("1 5", at: source, markedRange: marked, after: state.generation))
    precondition(state.matches("1 5", at: source))
    state.cancel()
    precondition(!state.take("1 5", at: source, markedRange: marked), "client lookup reentered")
    print("Rolling commit handoff passed")
  }
}
