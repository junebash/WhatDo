import Foundation
import SQLite3
import WhatDoSync

/// Where this Mac keeps the account's entries, which ones the server hasn't acked, and how far it has read the
/// server: one SQLite file, written as the store's commands say.
final class Disk: @unchecked Sendable {
  struct Stored: Sendable {
    var entries: [Entry]
    var pending: [String]
    var cursor: Int64
  }

  private var db: OpaquePointer?

  /// Opens the file, creating it and its tables when it's new. `":memory:"` for one that's gone when it closes.
  init(path: String) throws {
    guard sqlite3_open(path, &db) == SQLITE_OK else {
      defer { sqlite3_close(db) }
      throw DiskError(message: String(cString: sqlite3_errmsg(db)))
    }
    try execute(
      """
      PRAGMA journal_mode = WAL;
      CREATE TABLE IF NOT EXISTS entries (
        id TEXT PRIMARY KEY, at INTEGER NOT NULL, body TEXT NOT NULL, pending INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL);
      """)
  }

  deinit { sqlite3_close(db) }

  func load() throws -> Stored {
    var stored = Stored(entries: [], pending: [], cursor: 0)
    try query("SELECT id, at, body, pending FROM entries") { row in
      let id = String(cString: sqlite3_column_text(row, 0))
      // An entry this build can't read stays on disk: a later build may know it.
      if let entry = Entry(id: id, at: sqlite3_column_int64(row, 1), body: String(cString: sqlite3_column_text(row, 2)))
      {
        stored.entries.append(entry)
      }
      if sqlite3_column_int(row, 3) != 0 { stored.pending.append(id) }
    }
    try query("SELECT value FROM meta WHERE key = 'cursor'") { stored.cursor = sqlite3_column_int64($0, 0) }
    return stored
  }

  func run(_ command: Store.Command) throws {
    switch command {
    case let .save(entries, pending):
      try transaction {
        for entry in entries {
          try change(
            "INSERT OR REPLACE INTO entries (id, at, body, pending) VALUES (?, ?, ?, ?)",
            .text(entry.id), .int(entry.at), .text(entry.body), .int(pending ? 1 : 0))
        }
      }
    case .acked(let ids):
      try transaction {
        for id in ids { try change("UPDATE entries SET pending = 0 WHERE id = ?", .text(id)) }
      }
    case .saveCursor(let cursor):
      try change("INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', ?)", .int(cursor))
    case .send, .bookChanged:
      break
    }
  }

  // MARK: SQLite

  private enum Value {
    case text(String)
    case int(Int64)
  }

  private func transaction(_ work: () throws -> Void) throws {
    try execute("BEGIN")
    do {
      try work()
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
  }

  private func change(_ sql: String, _ values: Value...) throws {
    try query(sql, values) { _ in }
  }

  private func query(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) throws -> Void) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
    defer { sqlite3_finalize(statement) }
    for (index, value) in values.enumerated() {
      let position = Int32(index + 1)
      switch value {
      case .text(let text): sqlite3_bind_text(statement, position, text, -1, transient)
      case .int(let int): sqlite3_bind_int64(statement, position, int)
      }
    }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: try row(statement)
      case SQLITE_DONE: return
      default: throw failure()
      }
    }
  }

  private func failure() -> DiskError { DiskError(message: String(cString: sqlite3_errmsg(db))) }
}

/// SQLite copies the text, since Swift's buffer for it doesn't outlive the call.
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct DiskError: Error, LocalizedError {
  var message: String
  var errorDescription: String? { "This device couldn't save your tasks: \(message)" }
}
