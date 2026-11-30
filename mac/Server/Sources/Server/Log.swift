import Foundation
import GRDB
import WhatDoCore
import WhatDoSync

/// The account's events, as the server owns them: each new id gets the next sequence number, is stored, and goes to
/// every connected device. The server isn't a device; it keeps the book the events make so MCP can read it.
public actor Log {
  private let database: DatabaseQueue
  private var replica = Replica()
  private var through: Int64 = 0
  private var subscribers: [UUID: AsyncStream<[Message.Sequenced]>.Continuation] = [:]

  public init(database: DatabaseQueue) throws {
    self.database = database
    try database.write { db in
      try db.execute(
        sql: """
          CREATE TABLE IF NOT EXISTS events (
            seq INTEGER PRIMARY KEY AUTOINCREMENT,
            id TEXT NOT NULL UNIQUE,
            at INTEGER NOT NULL,
            body TEXT NOT NULL,
            received_at INTEGER NOT NULL
          )
          """)
    }
    let stored = try database.read { db in try Self.rows(db, after: 0) }
    replica.insert(stored.map(\.entry))
    through = stored.last?.seq ?? 0
  }

  public var book: TaskBook { replica.book }
  public var count: Int { replica.entries.count }

  /// Stores the entries the log doesn't have yet, in the order given, and sends them to every subscriber. Answers
  /// the ids it now has, new or not, which is what a device gets acked.
  @discardableResult
  public func append(_ entries: [Entry], now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> [String] {
    var seen = Set<String>()
    let fresh = entries.filter { !replica.contains($0.id) && seen.insert($0.id).inserted }
    guard !fresh.isEmpty else { return entries.map(\.id) }
    let sequenced = try database.write { db in
      try fresh.map { entry in
        try db.execute(
          sql: "INSERT INTO events (id, at, body, received_at) VALUES (?, ?, ?, ?)",
          arguments: [entry.id, entry.at, entry.body, now])
        return Message.Sequenced(seq: db.lastInsertedRowID, entry: entry)
      }
    }
    replica.insert(fresh)
    through = sequenced.last!.seq
    for subscriber in subscribers.values { subscriber.yield(sequenced) }
    return entries.map(\.id)
  }

  /// Records an event made here (by MCP): stamped later than everything the log has, as a device stamps its writes,
  /// so it replays after what it was decided on.
  public func write(_ event: TaskEvent, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws {
    try append([Entry(id: uuidV7(now), at: max(now, replica.latest + 1), event: event)], now: now)
  }

  /// Everything after `after`, and every new event from then on, with nothing missed or sent twice in between.
  public func subscribe(after: Int64) throws -> (
    backlog: [Message.Sequenced], through: Int64, live: AsyncStream<[Message.Sequenced]>
  ) {
    let backlog = try database.read { db in try Self.rows(db, after: after) }
    let id = UUID()
    let (stream, continuation) = AsyncStream<[Message.Sequenced]>.makeStream(bufferingPolicy: .unbounded)
    subscribers[id] = continuation
    continuation.onTermination = { _ in Task { await self.unsubscribe(id) } }
    return (backlog, through, stream)
  }

  private func unsubscribe(_ id: UUID) {
    subscribers[id] = nil
  }

  private static func rows(_ db: Database, after: Int64) throws -> [Message.Sequenced] {
    try Row.fetchAll(db, sql: "SELECT seq, id, at, body FROM events WHERE seq > ? ORDER BY seq", arguments: [after])
      .map { row in
        let body: String = row["body"]
        guard let entry = Entry(id: row["id"], at: row["at"], body: body) else {
          throw DatabaseError(message: "events row \(row["seq"] as Int64) doesn't decode")
        }
        return Message.Sequenced(seq: row["seq"], entry: entry)
      }
  }
}

/// A UUIDv7: time-ordered, like the ids devices give their entries.
func uuidV7(_ millis: Int64) -> String {
  var bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
  for i in 0..<6 { bytes[i] = UInt8(truncatingIfNeeded: millis >> (8 * (5 - i))) }
  bytes[6] = 0x70 | (bytes[6] & 0x0F)
  bytes[8] = 0x80 | (bytes[8] & 0x3F)
  let hex = bytes.map { String($0, radix: 16).leftPadded(2) }.joined()
  let parts = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { r in
    String(hex[hex.index(hex.startIndex, offsetBy: r.lowerBound)..<hex.index(hex.startIndex, offsetBy: r.upperBound)])
  }
  return parts.joined(separator: "-")
}

extension String {
  fileprivate func leftPadded(_ width: Int) -> String { String(repeating: "0", count: max(0, width - count)) + self }
}
