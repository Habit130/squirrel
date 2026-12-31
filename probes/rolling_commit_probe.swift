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
    func resolve(_ ticket: String, at target: RollingCommit.Destination, markedRange: NSRange, now: TimeInterval,
                 refined: Bool = false) -> RollingCommit.Decision {
      state.resolve(ticket, at: target, markedRange: markedRange, now: now, refined: refined)
    }
    let interrupted = state.generation
    state.cancel()
    precondition(!state.request("1 1", at: source, markedRange: marked, canExtend: false, after: interrupted), "rendering reentered the controller")
    precondition(state.request("1 2", at: source, markedRange: marked, canExtend: false, after: state.generation))
    state.cancel()
    precondition(state.request("1 3", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(resolve("1 2", at: source, markedRange: marked, now: 1) == .ignore, "stale reader result")
    for other in [moved, recreated, changed, switched] {
      precondition(resolve("1 3", at: other, markedRange: marked, now: 1) == .ignore)
    }
    precondition(resolve("1 3", at: source, markedRange: marked, now: 1) == .finish)
    precondition(resolve("1 3", at: source, markedRange: marked, now: 1) == .ignore, "duplicate response")

    for invalid in [NSRange(location: NSNotFound, length: 3), NSRange(location: 0, length: NSNotFound),
                    NSRange(location: 0, length: 0), NSRange(location: 0, length: 2)] {
      precondition(!state.request("1 4", at: source, markedRange: invalid, canExtend: false, after: state.generation))
      precondition(state.request("1 4", at: source, markedRange: marked, canExtend: false, after: state.generation))
      precondition(resolve("1 4", at: source, markedRange: invalid, now: 1) == .ignore)
      precondition(!state.matches("1 4", at: source))
    }
    precondition(state.request("1 6", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(resolve("1 6", at: source, markedRange: NSRange(location: 12, length: 3), now: 1) == .ignore, "moved mark")
    precondition(state.request("1 5", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(state.matches("1 5", at: source))
    state.cancel()
    precondition(resolve("1 5", at: source, markedRange: marked, now: 1) == .ignore, "client lookup reentered")
    func letter(_ time: TimeInterval) {
      state.cancel()
      state.letter(at: time)
    }
    func request(_ ticket: String, canExtend: Bool = true) {
      precondition(state.request(ticket, at: source, markedRange: marked, canExtend: canExtend, after: state.generation))
    }
    func result(_ ticket: String, _ time: TimeInterval, refined: Bool = false) -> RollingCommit.Decision {
      resolve(ticket, at: source, markedRange: marked, now: time, refined: refined)
    }
    // A slow start followed by consecutive fast reads at xia and xian.
    for instant in [10.0, 10.75, 10.81] { letter(instant) }
    request("1 7")
    precondition(result("1 7", 10.83) == .refine)
    precondition(result("1 7", 10.84) == .ignore, "duplicate first read")
    precondition(result("1 7", 10.85, refined: true) == .ignore, "still typing")
    letter(10.87) // n
    request("1 8")
    precondition(result("1 8", 10.88, refined: true) == .ignore, "unsolicited second read")
    precondition(result("1 8", 10.91) == .refine, "previous result preserved cadence")
    letter(10.93) // g
    request("1 9", canExtend: false)
    precondition(result("1 8", 10.95, refined: true) == .ignore, "superseded by g")
    precondition(result("1 9", 10.96) == .finish, "closed spelling")
    for instant in [20.0, 20.05, 20.10, 20.15] { letter(instant) }
    request("1 10")
    precondition(result("1 10", 20.23) == .finish, "natural break after xian")
    precondition(result("1 10", 20.24) == .ignore, "delivered once")
    for instant in [21.0, 21.06, 21.12, 21.18] { letter(instant) }
    request("1 11")
    precondition(result("1 11", 21.22) == .refine)
    precondition(result("1 11", 21.26) == .ignore, "duplicate after the break")
    precondition(result("1 11", 21.26, refined: true) == .finish, "second read after a break")
    precondition(result("1 11", 21.27, refined: true) == .ignore)
    letter(21.30)
    request("1 12")
    precondition(result("1 12", 21.31) == .refine)
    precondition(resolve("1 12", at: source, markedRange: NSRange(location: 11, length: 3),
                         now: 21.45, refined: true) == .ignore, "moved during refinement")
    precondition(!state.matches("1 12", at: source))
    letter(21.46)
    request("1 13")
    precondition(result("1 13", 21.47) == .refine)
    state.cancel() // An intervening edit or session recreation breaks the cadence.
    precondition(result("1 13", 21.90, refined: true) == .ignore)
    letter(30)
    precondition(state.request("1 14", at: recreated, markedRange: marked, canExtend: true, after: state.generation))
    precondition(resolve("1 14", at: recreated, markedRange: marked, now: 30.01) == .finish, "first key of a new session")
    print("Rolling commit handoff passed")
  }
}
