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

/// The steps between a letter and an automatic delivery that only time can
/// take. A new event cancels whichever is waiting.
final class RollingWait {
  private var pause: DispatchWorkItem?
  private var observer: CFRunLoopObserver?

  func cancel() {
    pause?.cancel()
    pause = nil
    if let observer { CFRunLoopObserverInvalidate(observer) }
    observer = nil
  }

  func afterPause(_ interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
    cancel()
    let item = DispatchWorkItem { [weak self] in
      self?.pause = nil
      MainActor.assumeIsolated { action() }
    }
    pause = item
    DispatchQueue.main.asyncAfter(deadline: .now() + interval, execute: item)
  }

  // Give edits queued during the pause a chance to cancel delivery. This
  // observes the current turn once. It cannot detect a pause in typing.
  func afterInputDrains(_ action: @escaping @MainActor () -> Void) {
    cancel()
    let activity = CFRunLoopActivity.beforeWaiting.rawValue
    observer = CFRunLoopObserverCreateWithHandler(nil, activity, false, 0) { [weak self] _, _ in
      self?.observer = nil
      MainActor.assumeIsolated { action() }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
  }
}

/// One outstanding read for a Rime menu. The plugin owns the word
/// boundaries and the candidate, and decides whether the text is certain. Only
/// the frontend sees the keys, so it decides whether typing has stopped.
/// This handoff contains no text.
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
    case ignore, reveal, drainInput, finish
  }

  enum Signal {
    case ready, paused, inputDrained
  }

  struct Destination: Equatable {
    let session: UInt
    let client: ObjectIdentifier
    let markedLength: Int
    let inputSource: String
  }

  let wait = RollingWait()
  private(set) var generation: UInt = 0
  private struct Request {
    let ticket: String
    let destination: Destination
    let marked: NSRange
    var answered = false
    var paused = false
  }

  private var pending: Request?
  private var lastLetter: (time: TimeInterval, generation: UInt)?
  private var intervals = [TimeInterval]()

  mutating func cancel() {
    generation &+= 1
    pending = nil
    wait.cancel()
  }

  /// How long after the last letter typing counts as stopped. Text in the client
  /// cannot be taken back, and the spelling stays visible meanwhile, so leave
  /// room for a hesitation between two letters at the writer's recent speed.
  var pause: TimeInterval {
    guard !intervals.isEmpty else { return 0.6 }
    return min(max(3 * intervals.sorted()[(intervals.count - 1) / 2], 0.4), 1)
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
                        after event: UInt) -> Bool {
    guard event == generation, pending == nil,
          destination.session != 0, destination.markedLength > 0,
          markedRange.location != NSNotFound, markedRange.location >= 0,
          markedRange.length == destination.markedLength else { return false }
    pending = Request(ticket: ticket, destination: destination, marked: markedRange)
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
  // Delivery needs a finished read and a pause after the last letter. A read can
  // finish between two letters, so it never stands for the pause. A pause
  // without a read hands the decision back to the writer.
  mutating func resolve(_ ticket: String, at destination: Destination, markedRange: NSRange, signal: Signal) -> Decision {
    guard var request = pending, matches(ticket, at: destination) else { return .ignore }
    // A duplicate can still reveal that the mark moved. Once observed,
    // that change cancels the whole request even if the mark later returns.
    guard request.marked == markedRange else {
      pending = nil
      return .ignore
    }
    switch signal {
    case .ready:
      request.answered = true
      pending = request
      return .ignore
    case .paused:
      guard !request.paused else { return .ignore }
      request.paused = true
      pending = request.answered ? request : nil
      return request.answered ? .drainInput : .reveal
    case .inputDrained:
      guard request.answered && request.paused else { return .ignore }
      pending = nil
      return .finish
    }
  }
}
