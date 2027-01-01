//
//  RollingCommit.swift
//  Squirrel
//

import CoreFoundation
import Foundation

/// Identifies the composition being published across text-client callbacks.
/// Cancelling a read alone leaves this snapshot current.
struct CompositionPresentation: Equatable {
  let revision: UInt
  let session: UInt
  let client: ObjectIdentifier?
  var application: String

  func sameDestination(as other: Self) -> Bool {
    session == other.session && client == other.client && application == other.application
  }
}

/// Finalizing the previous client or looking up the incoming app can
/// enter another key handler before the first key reaches Rime. Keep the
/// arrival order and return each IMK call's own engine result.
/// No event survives the synchronous call that supplied it.
final class KeyDispatch {
  private final class Entry {
    let client: ObjectIdentifier?
    let perform: () -> Bool
    var destination: CompositionPresentation?
    var result: Bool?

    init(_ client: ObjectIdentifier?, perform: @escaping () -> Bool) {
      self.client = client
      self.perform = perform
    }
  }

  private var waiting: [Entry] = []

  func cancel(where matches: (ObjectIdentifier?) -> Bool = { _ in true }) {
    waiting.removeAll { entry in
      guard matches(entry.client) else { return false }
      entry.result = false
      return true
    }
  }

  // An activation can resolve the app while the original key's lookup
  // is still on the stack. Never reassign a confirmed key, even if the
  // same client proxy switches back to the first app later.
  func bind(to target: CompositionPresentation) {
    waiting.removeAll { key in
      guard key.client == target.client else { return false }
      if let bound = key.destination {
        guard !bound.sameDestination(as: target) else { return false }
        key.result = false
        return true
      }
      key.destination = target
      return false
    }
  }

  func confirmedHandoff(from old: CompositionPresentation, to target: CompositionPresentation) -> Bool {
    old.session == target.session && old.client == target.client && old.application != target.application &&
      waiting.contains { $0.destination == target }
  }

  func handle(for client: ObjectIdentifier?, check: () -> Bool, active: () -> CompositionPresentation?,
              recheck: () -> Bool, perform: @escaping () -> Bool) -> Bool {
    let key = Entry(client, perform: perform)
    waiting.append(key)
    let valid = check()
    if let result = key.result { return result }
    guard valid, let target = active(), target.client == client else {
      waiting.removeAll { $0 === key }
      return false
    }

    bind(to: target)
    var processed = false
    while key.result == nil, let next = waiting.first {
      if processed {
        // The preceding key may have crossed an IMK callback. Keep the
        // next key queued during the lookup, which can itself receive
        // another key and drain this queue in the original order.
        let valid = recheck()
        if next.result != nil { continue }
        guard valid else {
          cancel { $0 == next.client }
          break
        }
      }
      // Detach before calling the engine. A marked-text callback may
      // synchronously drain the remaining keys before this call returns.
      waiting.removeFirst()
      if let destination = next.destination, let current = active(), destination.sameDestination(as: current) {
        next.result = next.perform()
        processed = true
      } else {
        next.result = false
      }
    }
    return key.result ?? false
  }
}

/// A prefix can be inserted while the engine still owns part of the same
/// spelling. An excluded suffix stays excluded through the next callback.
struct CompositionInsertion {
  let hasRemainder: Bool
  let excluded: Bool

  func protectsRemainder(eligible: Bool) -> Bool {
    hasRemainder && (excluded || !eligible)
  }
}

/// A synchronous controller entry can receive a late deactivation from a
/// different client. Finish the outer action before reporting that other
/// outcome, still on this stack and before returning to IMK.
final class CompositionAction {
  let controller: ObjectIdentifier
  var operation: String?
  private var completions: [() -> Void] = []

  init(_ controller: AnyObject) {
    self.controller = ObjectIdentifier(controller)
  }

  func complete(for sender: AnyObject, replaced: Bool, _ body: @escaping () -> Void) {
    if controller == ObjectIdentifier(sender) && !replaced {
      body()
    } else {
      completions.append(body)
    }
  }

  func drain() {
    let work = completions
    completions.removeAll()
    for completion in work { completion() }
  }
}

/// One outstanding read for a Rime menu. The plugin owns the word
/// boundaries and candidate. This handoff contains neither text nor a timer.
struct RollingCommit {
  // A deliberately collapsed menu still has an engine choice. An absent
  // window or a transparent theme in normal list mode grants no such consent.
  enum Menu: Equatable {
    case normal
    case listed(String)
    case collapsed(String?)

    static func presentation(offer: String?, showList: Bool, keepCollapsed: Bool) -> Menu {
      if let offer { return showList ? .listed(offer) : .collapsed(offer) }
      return keepCollapsed && !showList ? .collapsed(nil) : .normal
    }

    var hidesChoices: Bool {
      if case .collapsed = self { return true }
      return false
    }

    func allows(_ ticket: String, visible: Bool) -> Bool {
      switch self {
      case .normal: return false
      case .listed(let offer): return ticket == offer && visible
      case .collapsed(let offer): return ticket == offer
      }
    }
  }

  enum Decision {
    case ignore, refine, drainInput, finish
  }

  enum Signal {
    case ready, refined, inputDrained
  }

  struct Destination: Equatable {
    let session: UInt
    let client: ObjectIdentifier
    let markedLength: Int
    let inputSource: String
  }

  private(set) var generation: UInt = 0
  private struct Request {
    let ticket: String
    let destination: Destination
    let marked: NSRange
    let canExtend: Bool
    var expected = Signal.ready
  }

  private var pending: Request?
  private var lastLetter: (time: TimeInterval, generation: UInt)?
  private var intervals = [TimeInterval]()

  mutating func cancel() {
    generation &+= 1
    pending = nil
  }

  // Give edits queued during the read a chance to cancel delivery. This
  // observes the current turn once. It cannot detect a pause in typing.
  static func afterInputDrains(_ action: @escaping @MainActor () -> Void) -> CFRunLoopObserver? {
    let activity = CFRunLoopActivity.beforeWaiting.rawValue
    guard let observer = CFRunLoopObserverCreateWithHandler(nil, activity, false, 0, { _, _ in
      MainActor.assumeIsolated { action() }
    }) else { return nil }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
    return observer
  }

  static func canRequest(handled: Bool, key: UInt32, modifiers: UInt32) -> Bool {
    handled && modifiers == 0 && (97...122).contains(key)
  }

  // Version 1 carries only a nonzero monotonically allocated identifier.
  static func ticket(in buffer: [CChar]) -> String? {
    guard let end = buffer.firstIndex(of: 0), end > 2, end <= 22 else { return nil }
    let value = String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    guard let serial = UInt64(value.dropFirst(2)), serial > 0, value == "1 \(serial)" else { return nil }
    return value
  }

  mutating func letter(at time: TimeInterval) {
    if let lastLetter, lastLetter.generation &+ 1 == generation, time > lastLetter.time {
      intervals.append(time - lastLetter.time)
      if intervals.count > 3 { intervals.removeFirst() }
    } else {
      intervals.removeAll(keepingCapacity: true)
    }
    lastLetter = (time, generation)
  }

  mutating func request(_ ticket: String, at destination: Destination, markedRange: NSRange,
                        canExtend: Bool, after event: UInt) -> Bool {
    guard event == generation, pending == nil,
          destination.session != 0, destination.markedLength > 0,
          markedRange.location != NSNotFound, markedRange.location >= 0,
          markedRange.length == destination.markedLength else { return false }
    pending = Request(ticket: ticket, destination: destination, marked: markedRange, canExtend: canExtend)
    return true
  }

  func matches(_ ticket: String, at destination: Destination) -> Bool {
    pending?.ticket == ticket && pending?.destination == destination
  }

  func awaits(_ ticket: String, for session: UInt) -> Bool {
    pending?.ticket == ticket && pending?.destination.session == session
  }

  // Once this request has observed an invalid target, a duplicate result
  // cannot revive it. A stale callback must leave a newer request alone.
  mutating func validate(_ ticket: String, for session: UInt, at destination: Destination?) -> Bool {
    guard awaits(ticket, for: session) else { return false }
    guard pending?.destination == destination else {
      cancel()
      return false
    }
    return true
  }

  // The IMK call that obtains the marked range can reenter the controller.
  // Only a new event interrupts the cadence. Consuming a result between two
  // keystrokes must not make the next key look like a fresh session.
  mutating func resolve(_ ticket: String, at destination: Destination, markedRange: NSRange,
                        now: TimeInterval, signal: Signal) -> Decision {
    guard var request = pending, matches(ticket, at: destination) else { return .ignore }
    // A duplicate can still reveal that the mark moved. Once observed,
    // that change cancels the whole request even if the mark later returns.
    guard request.marked == markedRange else {
      pending = nil
      return .ignore
    }
    guard request.expected == signal else { return .ignore }
    pending = nil
    if signal == .inputDrained { return .finish }
    // Cadence selects useful work, never a minimum delay. A fast open
    // spelling can also prepare the next clause. The last actual read is
    // decisive even when another letter might arrive in a future turn.
    if signal == .ready, request.canExtend, let lastLetter, !intervals.isEmpty,
       now - lastLetter.time <= intervals.sorted()[(intervals.count - 1) / 2] {
      request.expected = .refined
      pending = request
      return .refine
    }
    request.expected = .inputDrained
    pending = request
    return .drainInput
  }
}
