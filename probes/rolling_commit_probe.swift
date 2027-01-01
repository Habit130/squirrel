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
    func resolve(_ ticket: String, at target: RollingCommit.Destination, markedRange: NSRange, now: TimeInterval,
                 signal: RollingCommit.Signal = .ready) -> RollingCommit.Decision {
      state.resolve(ticket, at: target, markedRange: markedRange, now: now, signal: signal)
    }
    let interrupted = state.generation
    state.cancel()
    precondition(original == display(source), "a shortcut leaves an unfinished display current")
    precondition(original != display(moved) && original != display(recreated) && original != display(source, "chat"))
    revision &+= 1
    precondition(original != display(source), "another update supersedes an identical spelling")
    precondition(!state.request("1 1", at: source, markedRange: marked, canExtend: false, after: interrupted), "rendering reentered the controller")
    precondition(state.request("1 2", at: source, markedRange: marked, canExtend: false, after: state.generation))
    state.cancel()
    precondition(state.request("1 3", at: source, markedRange: marked, canExtend: false, after: state.generation))
    precondition(resolve("1 2", at: source, markedRange: marked, now: 1) == .ignore, "stale reader result")
    for other in [moved, recreated, changed, switched] {
      precondition(resolve("1 3", at: other, markedRange: marked, now: 1) == .ignore)
    }
    precondition(resolve("1 3", at: source, markedRange: marked, now: 1, signal: .inputDrained) == .ignore,
                 "an empty queue cannot authorize delivery without a read")
    precondition(resolve("1 3", at: source, markedRange: marked, now: 1) == .drainInput)
    precondition(resolve("1 3", at: source, markedRange: marked, now: 1, signal: .inputDrained) == .finish)
    precondition(resolve("1 3", at: source, markedRange: marked, now: 1) == .ignore, "duplicate response")

    for invalid in [nil, moved, recreated, changed, switched] {
      precondition(state.request("1 21", at: source, markedRange: marked, canExtend: false, after: state.generation))
      precondition(!state.validate("1 20", for: 1, at: invalid), "stale request")
      precondition(!state.validate("1 21", for: 2, at: invalid), "foreign session")
      precondition(state.validate("1 21", for: 1, at: source))
      precondition(!state.validate("1 21", for: 1, at: invalid))
      precondition(!state.validate("1 21", for: 1, at: source), "a restored target cannot revive an invalidated ticket")
    }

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
    func result(_ ticket: String, _ time: TimeInterval, signal: RollingCommit.Signal = .ready) -> RollingCommit.Decision {
      resolve(ticket, at: source, markedRange: marked, now: time, signal: signal)
    }
    // A slow start followed by consecutive fast reads at xia and xian.
    for instant in [10.0, 10.75, 10.81] { letter(instant) }
    request("1 7")
    precondition(result("1 7", 10.83) == .refine)
    precondition(result("1 7", 10.84) == .ignore, "duplicate first read")
    precondition(result("1 7", 10.85, signal: .refined) == .drainInput)
    letter(10.87) // n
    request("1 8")
    precondition(result("1 7", 10.88, signal: .inputDrained) == .ignore, "new key before delivery")
    precondition(result("1 8", 10.88, signal: .refined) == .ignore, "unsolicited second read")
    precondition(result("1 8", 10.91) == .refine, "previous result preserved cadence")
    letter(10.93) // g
    request("1 9", canExtend: false)
    precondition(result("1 8", 10.95, signal: .refined) == .ignore, "superseded by g")
    precondition(result("1 9", 10.96) == .drainInput, "closed spelling")
    precondition(result("1 9", 10.96, signal: .inputDrained) == .finish)
    for instant in [20.0, 20.05, 20.10, 20.15] { letter(instant) }
    request("1 10")
    precondition(result("1 10", 20.23) == .drainInput, "a slow read does not ask for refinement")
    precondition(result("1 10", 20.23, signal: .inputDrained) == .finish)
    precondition(result("1 10", 20.24) == .ignore, "delivered once")
    for instant in [21.0, 21.06, 21.12, 21.18] { letter(instant) }
    request("1 11")
    precondition(result("1 11", 21.22) == .refine)
    precondition(result("1 11", 21.26) == .ignore, "duplicate after the break")
    precondition(result("1 11", 21.26, signal: .refined) == .drainInput)
    precondition(result("1 11", 21.26, signal: .inputDrained) == .finish)
    precondition(result("1 11", 21.27, signal: .refined) == .ignore)
    letter(21.30)
    request("1 12")
    precondition(result("1 12", 21.31) == .refine)
    precondition(resolve("1 12", at: source, markedRange: NSRange(location: 11, length: 3),
                         now: 21.45, signal: .refined) == .ignore, "moved during refinement")
    precondition(!state.matches("1 12", at: source))
    letter(21.46)
    request("1 13")
    precondition(result("1 13", 21.47) == .refine)
    state.cancel() // An intervening edit or session recreation breaks the cadence.
    precondition(result("1 13", 21.90, signal: .refined) == .ignore)
    letter(30)
    precondition(state.request("1 14", at: recreated, markedRange: marked, canExtend: true, after: state.generation))
    precondition(resolve("1 14", at: recreated, markedRange: marked, now: 30.01) == .drainInput)
    precondition(resolve("1 14", at: recreated, markedRange: marked, now: 30.01, signal: .inputDrained) == .finish)
    for instant in [31.0, 31.1, 31.2] { letter(instant) }
    request("1 15")
    precondition(result("1 15", 31.21) == .refine)
    precondition(result("1 15", 31.22, signal: .inputDrained) == .ignore)
    precondition(result("1 15", 31.23, signal: .refined) == .drainInput)
    precondition(result("1 15", 31.24, signal: .refined) == .ignore)
    precondition(resolve("1 15", at: source, markedRange: NSRange(location: 11, length: 3),
                         now: 31.25, signal: .inputDrained) == .ignore, "moved before delivery")
    precondition(!state.matches("1 15", at: source))
    for extending in [false, true] {
      var duplicate = RollingCommit()
      for time in [1.0, 1.1] {
        duplicate.cancel()
        duplicate.letter(at: time)
      }
      precondition(duplicate.request("1 31", at: source, markedRange: marked, canExtend: extending, after: duplicate.generation))
      func receive(_ range: NSRange, _ signal: RollingCommit.Signal) -> RollingCommit.Decision {
        duplicate.resolve("1 31", at: source, markedRange: range, now: 1.11, signal: signal)
      }
      precondition(receive(marked, .ready) == (extending ? .refine : .drainInput))
      precondition(receive(NSRange(location: 11, length: 3), .ready) == .ignore)
      precondition(!duplicate.matches("1 31", at: source), "a duplicate observed a moved mark")
      precondition(receive(marked, extending ? .refined : .inputDrained) == .ignore)
    }
    letter(31.3)
    request("1 16")
    precondition(result("1 16", 31.31) == .refine)
    precondition(result("1 16", 31.32, signal: .refined) == .drainInput)
    var completions = 0
    let cancelled = RollingCommit.afterInputDrains { preconditionFailure("cancelled observer fired") }
    CFRunLoopObserverInvalidate(cancelled)
    // Both real reads can beat the normal key interval. Do not add a delay
    // for a future keystroke after the current turn has been processed.
    let active = RollingCommit.afterInputDrains {
      precondition(result("1 16", 31.33, signal: .inputDrained) == .finish)
      completions += 1
      CFRunLoopStop(CFRunLoopGetMain())
    }
    precondition(active != nil && completions == 0)
    CFRunLoopRunInMode(.defaultMode, 0.01, false)
    CFRunLoopRunInMode(.defaultMode, 0.01, false)
    precondition(completions == 1 && result("1 16", 31.34, signal: .inputDrained) == .ignore)
    letter(31.4)
    request("1 17")
    precondition(result("1 17", 31.41) == .refine)
    precondition(result("1 17", 31.42, signal: .refined) == .drainInput)
    state.cancel() // Manual selection, dismissal or focus change.
    precondition(result("1 17", 31.43, signal: .inputDrained) == .ignore)
    letter(32)
    request("1 18", canExtend: false)
    precondition(result("1 18", 32.01) == .drainInput)
    letter(32.02)
    request("1 19", canExtend: false)
    precondition(result("1 18", 32.03, signal: .inputDrained) == .ignore, "queued edit after one read")
    precondition(result("1 19", 32.04) == .drainInput)
    precondition(result("1 19", 32.04, signal: .inputDrained) == .finish)
    letter(33)
    request("1 20", canExtend: false)
    precondition(result("1 20", 33.01) == .drainInput)
    var edited = false
    let obsolete = RollingCommit.afterInputDrains { preconditionFailure("delivered over queued edit") }
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
      CFRunLoopObserverInvalidate(obsolete)
      state.cancel()
      edited = true
    }
    CFRunLoopRunInMode(.defaultMode, 0.01, false)
    precondition(edited && result("1 20", 33.02, signal: .inputDrained) == .ignore)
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
