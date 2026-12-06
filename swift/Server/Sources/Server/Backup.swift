import Foundation
import GRDB
import WhatDoSync
import WhatDoWire

/// `whatdo-server copy <dest.db>` and `whatdo-server export <dir>`, which deploy/backup.sh runs against DB_SWIFT.
public enum Backup {
  /// A consistent copy of the database at `source`, taken while the server runs (VACUUM INTO), that passes SQLite's
  /// integrity check. The copy carries everything: events, the account's secret and the OAuth grants.
  public static func copy(_ source: String, to destination: String) throws {
    try DatabaseQueue(path: source, configuration: readOnly).inDatabase { db in
      try db.execute(sql: "VACUUM INTO ?", arguments: [destination])
    }
    let check = try DatabaseQueue(path: destination, configuration: readOnly).read { db in
      try String.fetchAll(db, sql: "PRAGMA integrity_check")
    }
    guard check == ["ok"] else {
      throw Import.Failure(description: "the copy fails SQLite's integrity check: \(check.joined(separator: "; "))")
    }
  }

  /// Writes the database's events to `<dir>/journal.ndjson`, in sequence order and in the form `whatdo-server import`
  /// reads, and the book they make to `<dir>/book.json`. Opens the database read-only. Answers a summary.
  public static func export(_ database: String, into directory: String) throws -> String {
    let rows = try DatabaseQueue(path: database, configuration: readOnly).read { db in
      try Row.fetchAll(db, sql: "SELECT seq, id, at, body FROM events ORDER BY seq")
    }
    var entries: [Entry] = []
    var journal = ""
    for row in rows {
      guard let entry = Entry(id: row["id"], at: row["at"], body: row["body"]) else {
        throw Import.Failure(description: "events row \(row["seq"] as Int64) doesn't decode")
      }
      var writer = JSONWriter()
      writer.entry(entry)
      journal += String(decoding: writer.bytes, as: UTF8.self) + "\n"
      entries.append(entry)
    }
    var replica = Replica()
    replica.insert(entries)
    var writer = JSONWriter()
    writer.book(replica.book)
    try journal.write(toFile: "\(directory)/journal.ndjson", atomically: true, encoding: .utf8)
    try Data(writer.bytes).write(to: URL(fileURLWithPath: "\(directory)/book.json"))
    return """
      \(entries.count) events: \(replica.book.tasks.count) tasks, \(replica.book.projects.count) projects, \
      \(replica.book.routines.count) routines
      """
  }

  static var readOnly: GRDB.Configuration {
    var configuration = GRDB.Configuration()
    configuration.readonly = true
    return configuration
  }
}
