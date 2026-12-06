import Crypto
import Foundation
import GRDB
import WhatDoCore
import WhatDoSync
import WhatDoWire

/// `whatdo-server import <journal.ndjson> --from <old.db> [--expect <book.json>]`
///
/// Loads an exported journal (one `{"id","at","event"}` per line: `whatdo-server export`'s, or the retired Bun
/// server's) into this server's database, which must have no events yet, and copies the account's key and OAuth
/// grants from the old database, opened read-only, so connected clients keep working. With `--expect`, the book the old server reported
/// must equal the one these events make here, or nothing is written.
public enum Import {
  public struct Failure: Error, CustomStringConvertible {
    public var description: String
    public init(description: String) { self.description = description }
  }

  public static func run(_ arguments: [String], config: Configuration) throws {
    var journal: String?
    var from: String?
    var expect: String?
    var rest = arguments[...]
    while let argument = rest.popFirst() {
      switch argument {
      case "--from": from = rest.popFirst()
      case "--expect": expect = rest.popFirst()
      default: journal = argument
      }
    }
    guard let journal, let from else {
      throw Failure(description: "usage: whatdo-server import <journal.ndjson> --from <old.db> [--expect <book.json>]")
    }
    let report = try load(
      journal: String(contentsOfFile: journal, encoding: .utf8),
      from: DatabaseQueue(path: from, configuration: readOnly),
      expected: try expect.map { try String(contentsOfFile: $0, encoding: .utf8) },
      into: DatabaseQueue(path: config.database))
    print(report)
  }

  private static var readOnly: GRDB.Configuration {
    var configuration = GRDB.Configuration()
    configuration.readonly = true
    return configuration
  }

  /// Answers what it imported. Throws, having written nothing, when the target has events, a line is malformed, or
  /// the book differs from `expected`.
  public static func load(journal: String, from old: DatabaseQueue, expected: String?, into target: DatabaseQueue)
    throws -> String
  {
    var entries: [Entry] = []
    for (number, line) in journal.split(whereSeparator: \.isNewline).enumerated() {
      guard let json = JSON.parse(String(line)), let entry = Entry(json) else {
        throw Failure(description: "line \(number + 1) isn't an entry: \(line.prefix(200))")
      }
      entries.append(entry)
    }
    var replica = Replica()
    replica.insert(entries)
    guard replica.entries.count == entries.count else {
      throw Failure(description: "the journal repeats \(entries.count - replica.entries.count) entry ids")
    }
    var writer = JSONWriter()
    writer.book(replica.book)
    let book = String(decoding: writer.bytes, as: UTF8.self)
    if let expected {
      guard let want = JSON.parse(expected), let got = JSON.parse(book), equal(want, got) else {
        throw Failure(description: "the book these events make differs from the one the old server reported")
      }
    }

    let account = try old.read { db in
      try Row.fetchAll(db, sql: "SELECT user, sync_key FROM whatdo_account")
    }
    let grants = try old.read { db -> [Row] in
      guard try db.tableExists("whatdo_mcp_grants") else { return [] }
      return try Row.fetchAll(db, sql: "SELECT * FROM whatdo_mcp_grants")
    }
    let log = try Log(database: target)
    try target.write { db in
      guard try Int.fetchOne(db, sql: "SELECT count(*) FROM events")! == 0 else {
        throw Failure(description: "this database already has events: import only into an empty one")
      }
      try db.execute(sql: "CREATE TABLE IF NOT EXISTS whatdo_account (user TEXT PRIMARY KEY, sync_key TEXT NOT NULL)")
      try db.execute(
        sql: """
          CREATE TABLE IF NOT EXISTS whatdo_mcp_grants (id TEXT PRIMARY KEY, client_name TEXT,
            redirect_host TEXT NOT NULL, generation INTEGER NOT NULL, created_at INTEGER NOT NULL,
            used_at INTEGER NOT NULL)
          """)
      for row in account {
        try db.execute(
          sql: "INSERT OR REPLACE INTO whatdo_account (user, sync_key) VALUES (?, ?)",
          arguments: [row["user"], row["sync_key"]])
      }
      for row in grants {
        try db.execute(
          sql: """
            INSERT OR REPLACE INTO whatdo_mcp_grants (id, client_name, redirect_host, generation, created_at, used_at)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
          arguments: [
            row["id"], row["client_name"], row["redirect_host"], row["generation"], row["created_at"], row["used_at"],
          ])
      }
    }
    // In replay order, so sequence order is replay order too.
    let ordered = replica.entries
    try runBlocking { try await log.append(ordered) }

    let digest = SHA256.hash(data: Data(book.utf8)).map { String(format: "%02x", $0) }.joined()
    return """
      imported \(entries.count) events: \(replica.book.tasks.count) tasks, \(replica.book.projects.count) projects, \
      \(replica.book.routines.count) routines
      account rows: \(account.count), OAuth grants: \(grants.count)
      book sha256: \(digest)\(expected == nil ? "" : " (matches the old server's)")
      """
  }

  /// Equal as JSON values: object keys in any order, everything else exactly.
  static func equal(_ a: JSON, _ b: JSON) -> Bool {
    switch (a, b) {
    case (.null, .null): true
    case let (.bool(x), .bool(y)): x == y
    case let (.int(x), .int(y)): x == y
    case let (.string(x), .string(y)): x == y
    case let (.array(x), .array(y)): x.count == y.count && zip(x, y).allSatisfy(equal)
    case let (.object(x), .object(y)):
      x.count == y.count && x.allSatisfy { key, value in y.contains { $0.0 == key && equal(value, $0.1) } }
    default: false
    }
  }
}

/// For the command line, which has nothing else to do while it waits.
private func runBlocking<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
  let done = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var result: Result<T, any Error>!
  Task {
    do { result = .success(try await work()) } catch { result = .failure(error) }
    done.signal()
  }
  done.wait()
  return try result.get()
}
