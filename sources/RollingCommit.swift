//
//  RollingCommit.swift
//  Squirrel
//

import Foundation

/// One outstanding read for a displayed Rime menu. The plugin owns the word
/// boundaries and candidate. This handoff contains neither text nor a timer.
struct RollingCommit {
  struct Destination: Equatable {
    let session: UInt
    let client: ObjectIdentifier
    let markedLength: Int
    let inputSource: String
  }

  private(set) var generation: UInt = 0
  private var pending: (ticket: String, destination: Destination, marked: NSRange)?

  mutating func cancel() {
    generation &+= 1
    pending = nil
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

  mutating func request(_ ticket: String, at destination: Destination, markedRange: NSRange, after event: UInt) -> Bool {
    guard event == generation, pending == nil,
          destination.session != 0, destination.markedLength > 0,
          markedRange.location != NSNotFound, markedRange.location >= 0,
          markedRange.length == destination.markedLength else { return false }
    pending = (ticket, destination, markedRange)
    return true
  }

  func matches(_ ticket: String, at destination: Destination) -> Bool {
    pending?.ticket == ticket && pending?.destination == destination
  }

  // The IMK call that obtains the marked range can reenter the controller.
  // Recheck ownership and take the ticket before touching the engine.
  mutating func take(_ ticket: String, at destination: Destination, markedRange: NSRange) -> Bool {
    guard matches(ticket, at: destination) else { return false }
    let unchanged = pending?.marked == markedRange
    cancel()
    return unchanged
  }
}
