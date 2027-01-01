//
//  rolling_commit_probe.swift
//  Squirrel
//

import CoreFoundation
import Foundation

@main
enum RollingCommitProbe {
  static func main() {
    let first = NSObject()
    let second = NSObject()
    checkKeyDispatch(ObjectIdentifier(first), ObjectIdentifier(second))
    // Model synchronous IMK callbacks. The outer action can finish its own
    // observation immediately. Neither a late deactivation nor a replaced
    // process can overwrite the owning action before it returns.
    let action = CompositionAction(first)
    var delivered = [Int]()
    action.complete(for: second, replaced: false) { delivered.append(2) }
    action.complete(for: first, replaced: true) { delivered.append(3) }
    action.complete(for: first, replaced: false) { delivered.append(1) }
    precondition(delivered == [1])
    action.drain()
    action.drain()
    precondition(delivered == [1, 2, 3])
    for eligible in [false, true] {
      for excluded in [false, true] {
        let done = CompositionInsertion(hasRemainder: false, excluded: excluded)
        let partial = CompositionInsertion(hasRemainder: true, excluded: excluded)
        precondition(!done.protectsRemainder(eligible: eligible))
        precondition(partial.protectsRemainder(eligible: eligible) == (excluded || !eligible))
      }
    }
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
    let quiet = RollingCommit.Menu.presentation(offer: "1 22", showList: false, keepCollapsed: false)
    precondition(quiet.hidesChoices && quiet.allows("1 22", visible: false))
    precondition(!quiet.allows("1 23", visible: true), "a later menu owns a different offer")
    let editing = RollingCommit.Menu.presentation(offer: nil, showList: false, keepCollapsed: true)
    precondition(editing.hidesChoices && !editing.allows("1 22", visible: true))
    let refreshed = RollingCommit.Menu.presentation(offer: nil, showList: true, keepCollapsed: true)
    precondition(!refreshed.hidesChoices && !refreshed.allows("1 22", visible: true))
    let manual = RollingCommit.Menu.presentation(offer: nil, showList: false, keepCollapsed: false)
    precondition(!manual.hidesChoices && !manual.allows("1 22", visible: true))
    let listed = RollingCommit.Menu.presentation(offer: "1 22", showList: true, keepCollapsed: false)
    precondition(!listed.hidesChoices && listed.allows("1 22", visible: true))
    precondition(!listed.allows("1 22", visible: false) && !listed.allows("1 23", visible: true))
    for format in ["[label]", "[comment]", "[label]. [comment]"] {
      let body = CandidateLine.Body(format: format, textAlpha: 1)
      precondition(!body.displays("我们", inlinePreview: nil))
      precondition(!body.displays("我们", inlinePreview: "women"))
      precondition(body.displays("我们", inlinePreview: "我们"))
    }
    for format in ["", "[candidate]", "[label]. [candidate] [comment]"] {
      let body = CandidateLine.Body(format: format, textAlpha: 1)
      precondition(body.displays("我们", inlinePreview: nil))
      precondition(!body.displays("", inlinePreview: nil))
      let transparent = CandidateLine.Body(format: format, textAlpha: 0)
      precondition(!transparent.displays("我们", inlinePreview: nil))
      precondition(!transparent.displays("我们", inlinePreview: "我"))
      precondition(transparent.displays("我们", inlinePreview: "我们"))
    }
    for key in UInt32(0)...128 {
      precondition(RollingCommit.canRequest(handled: true, key: key, modifiers: 0) == (97...122).contains(key))
      precondition(!RollingCommit.canRequest(handled: false, key: key, modifiers: 0))
      precondition(!RollingCommit.canRequest(handled: true, key: key, modifiers: 1))
    }

    var state = RollingCommit()
    var revision: UInt = 1
    func display(_ destination: RollingCommit.Destination, _ app: String = "editor") -> CompositionPresentation {
      CompositionPresentation(revision: revision, session: destination.session, client: destination.client, application: app)
    }
    let original = display(source)
    func resolve(_ ticket: String, at target: RollingCommit.Destination, markedRange: NSRange,
                 signal: RollingCommit.Signal = .ready) -> RollingCommit.Decision {
      state.resolve(ticket, at: target, markedRange: markedRange, signal: signal)
    }
    let interrupted = state.generation
    state.cancel()
    precondition(original == display(source), "a shortcut leaves an unfinished display current")
    precondition(original != display(moved) && original != display(recreated) && original != display(source, "chat"))
    revision &+= 1
    precondition(original != display(source), "another update supersedes an identical spelling")
    precondition(!state.request("1 1", at: source, markedRange: marked, after: interrupted), "rendering reentered the controller")
    precondition(state.request("1 2", at: source, markedRange: marked, after: state.generation))
    state.cancel()
    precondition(state.request("1 3", at: source, markedRange: marked, after: state.generation))
    precondition(resolve("1 2", at: source, markedRange: marked) == .ignore, "stale reader result")
    for other in [moved, recreated, changed, switched] {
      precondition(resolve("1 3", at: other, markedRange: marked) == .ignore)
    }
    precondition(resolve("1 3", at: source, markedRange: marked, signal: .inputDrained) == .ignore,
                 "an empty queue cannot authorize delivery without a read")
    precondition(resolve("1 3", at: source, markedRange: marked) == .ignore, "a finished read is not a pause")
    precondition(resolve("1 3", at: source, markedRange: marked, signal: .inputDrained) == .ignore,
                 "an idle main loop is not a pause")
    precondition(resolve("1 3", at: source, markedRange: marked, signal: .paused) == .drainInput)
    precondition(resolve("1 3", at: source, markedRange: marked, signal: .paused) == .ignore, "one pause per letter")
    precondition(resolve("1 3", at: source, markedRange: marked, signal: .inputDrained) == .finish)
    precondition(resolve("1 3", at: source, markedRange: marked) == .ignore, "duplicate response")
    precondition(resolve("1 3", at: source, markedRange: marked, signal: .inputDrained) == .ignore, "delivered once")

    precondition(state.request("1 9", at: source, markedRange: marked, after: state.generation))
    precondition(resolve("1 9", at: source, markedRange: marked, signal: .paused) == .reveal, "no read before the pause")
    precondition(!state.matches("1 9", at: source))
    precondition(resolve("1 9", at: source, markedRange: marked) == .ignore, "a late read under an open menu")

    for invalid in [nil, moved, recreated, changed, switched] {
      precondition(state.request("1 21", at: source, markedRange: marked, after: state.generation))
      precondition(!state.validate("1 20", for: 1, at: invalid), "stale request")
      precondition(!state.validate("1 21", for: 2, at: invalid), "foreign session")
      precondition(state.validate("1 21", for: 1, at: source))
      precondition(!state.validate("1 21", for: 1, at: invalid))
      precondition(!state.validate("1 21", for: 1, at: source), "a restored target cannot revive an invalidated ticket")
    }

    for invalid in [NSRange(location: NSNotFound, length: 3), NSRange(location: 0, length: NSNotFound),
                    NSRange(location: 0, length: 0), NSRange(location: 0, length: 2)] {
      precondition(!state.request("1 4", at: source, markedRange: invalid, after: state.generation))
      precondition(state.request("1 4", at: source, markedRange: marked, after: state.generation))
      precondition(resolve("1 4", at: source, markedRange: invalid) == .ignore)
      precondition(!state.matches("1 4", at: source))
    }
    precondition(state.request("1 6", at: source, markedRange: marked, after: state.generation))
    precondition(resolve("1 6", at: source, markedRange: NSRange(location: 12, length: 3)) == .ignore, "moved mark")
    precondition(state.request("1 5", at: source, markedRange: marked, after: state.generation))
    precondition(state.matches("1 5", at: source))
    state.cancel()
    precondition(resolve("1 5", at: source, markedRange: marked) == .ignore, "client lookup reentered")
    func letter(_ time: TimeInterval) {
      state.cancel()
      state.letter(at: time)
    }
    func request(_ ticket: String) {
      precondition(state.request(ticket, at: source, markedRange: marked, after: state.generation))
    }
    func result(_ ticket: String, signal: RollingCommit.Signal = .ready) -> RollingCommit.Decision {
      resolve(ticket, at: source, markedRange: marked, signal: signal)
    }
    func pause(after times: [TimeInterval]) -> Int {
      state = RollingCommit()
      for time in times { letter(time) }
      return Int((state.pause * 1000).rounded())
    }
    // Nothing is known about this writer yet.
    precondition(pause(after: []) == 600 && pause(after: [10]) == 600)
    // #234: reads finished 54 ms after a letter, and the next one came after 100 ms.
    precondition(pause(after: [10, 10.1, 10.2, 10.3]) == 400)
    precondition(pause(after: [10, 10.2, 10.4, 10.6]) == 600)
    precondition(pause(after: [10, 10.5, 11, 11.5]) == 1000)
    // One hesitation does not slow down the next word.
    precondition(pause(after: [10, 10.1, 12, 12.1]) == 400)
    // A clock that does not advance says nothing about speed.
    precondition(pause(after: [0, 0, 0]) == 600)
    // Another event between two letters starts over.
    letter(13)
    state.cancel()
    letter(13.1)
    precondition(state.pause == 0.6)

    letter(14)
    request("1 7")
    precondition(result("1 7") == .ignore)
    letter(14.1)
    request("1 8")
    precondition(result("1 7", signal: .paused) == .ignore, "the next letter superseded a finished read")
    precondition(result("1 8") == .ignore)
    precondition(result("1 8", signal: .paused) == .drainInput)
    letter(14.6)
    precondition(result("1 8", signal: .inputDrained) == .ignore, "new key before delivery")
    for step in 0...2 {
      // Once observed, a moved mark cancels the request at every stage.
      request("1 15")
      if step > 0 { precondition(result("1 15") == .ignore) }
      if step > 1 { precondition(result("1 15", signal: .paused) == .drainInput) }
      let signal: RollingCommit.Signal = step == 0 ? .ready : step == 1 ? .paused : .inputDrained
      precondition(resolve("1 15", at: source, markedRange: NSRange(location: 11, length: 3), signal: signal) == .ignore)
      precondition(!state.matches("1 15", at: source))
      precondition(result("1 15", signal: signal) == .ignore)
    }
    letter(31.3)
    request("1 16")
    precondition(result("1 16") == .ignore)
    precondition(result("1 16", signal: .paused) == .drainInput)
    var completions = 0
    func spin(_ seconds: TimeInterval = 0.01) { CFRunLoopRunInMode(.defaultMode, seconds, false) }
    state.wait.afterInputDrains { preconditionFailure("a later wait replaces this one") }
    state.wait.afterInputDrains {
      precondition(result("1 16", signal: .inputDrained) == .finish)
      completions += 1
      CFRunLoopStop(CFRunLoopGetMain())
    }
    precondition(completions == 0)
    spin()
    spin()
    precondition(completions == 1 && result("1 16", signal: .inputDrained) == .ignore)
    // The pause is real time. Another letter before its end starts it again.
    var stops = 0
    state.wait.afterPause(0.02) { preconditionFailure("delivered between two letters") }
    letter(31.35)
    state.wait.afterPause(0.02) { stops += 1 }
    spin(0.01)
    precondition(stops == 0)
    spin(0.1)
    precondition(stops == 1)
    letter(31.4)
    request("1 17")
    precondition(result("1 17") == .ignore)
    precondition(result("1 17", signal: .paused) == .drainInput)
    state.cancel() // Manual selection, dismissal or focus change.
    precondition(result("1 17", signal: .inputDrained) == .ignore)
    letter(33)
    request("1 20")
    precondition(result("1 20") == .ignore)
    precondition(result("1 20", signal: .paused) == .drainInput)
    var edited = false
    state.wait.afterInputDrains { preconditionFailure("delivered over queued edit") }
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
      state.cancel()
      edited = true
    }
    spin()
    precondition(edited && result("1 20", signal: .inputDrained) == .ignore)
    print("Rolling commit handoff passed")
  }

  private static func checkKeyDispatch(_ client: ObjectIdentifier, _ other: ObjectIdentifier) {
    let queue = KeyDispatch()
    let original = CompositionPresentation(revision: 1, session: 12, client: client, application: "A")
    var active: CompositionPresentation? = original

    // A synchronous lookup may receive another key before it returns.
    // Vary the engine's per-key answers independently of arrival order.
    for length in 1...7 {
      for mask in 0..<(1 << length) {
        active = original
        var order: [Int] = []
        var rechecks = 0
        func enter(_ index: Int) {
          let consumed = (mask & (1 << index)) != 0
          let handled = queue.handle(for: client, check: {
            if index + 1 < length { enter(index + 1) }
            return true
          }, active: { active }, recheck: {
            rechecks += 1
            return true
          }) {
            order.append(index)
            active = CompositionPresentation(revision: UInt(index + 2), session: 12, client: client, application: "A")
            return consumed
          }
          precondition(handled == consumed)
        }
        enter(0)
        precondition(order == Array(0..<length) && rechecks == length - 1)
      }
    }

    // The second key has already been bound. A callback from processing
    // the first key cannot transfer it to a new destination.
    for replacement in [nil,
                        CompositionPresentation(revision: 1, session: 13, client: client, application: "A"),
                        CompositionPresentation(revision: 1, session: 12, client: client, application: "B"),
                        CompositionPresentation(revision: 1, session: 12, client: other, application: "A")] {
      active = original
      var order: [Int] = []
      let first = queue.handle(for: client, check: {
        let second = queue.handle(for: client, check: { true }, active: { active }, recheck: { true }) {
          preconditionFailure("a bound key reached another destination")
        }
        precondition(!second)
        return true
      }, active: { active }, recheck: { true }) {
        order.append(1)
        active = replacement
        if let replacement {
          let third = queue.handle(for: replacement.client, check: { true }, active: { active }, recheck: { true }) {
            order.append(3)
            return true
          }
          precondition(third)
        }
        return true
      }
      precondition(first && order == (replacement == nil ? [1] : [1, 3]))
    }

    active = original
    let earlier = queue.handle(for: client, check: {
      let later = queue.handle(for: client, check: { true }, active: { active }, recheck: { false }) {
        preconditionFailure("queued key ran after a failed application check")
      }
      precondition(!later)
      return true
    }, active: { active }, recheck: { true }) { true }
    precondition(earlier)

    for cancelAll in [false, true] {
      let result = queue.handle(for: client, check: {
        if cancelAll { queue.cancel() } else { queue.cancel { $0 == other } }
        return true
      }, active: { active }, recheck: { true }) {
        precondition(!cancelAll)
        return true
      }
      precondition(result != cancelAll)
    }
  }
}
