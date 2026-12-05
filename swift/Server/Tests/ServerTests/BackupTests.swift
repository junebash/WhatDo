import Foundation
import GRDB
import Server
import Testing
import WhatDoSync

struct BackupTests {
  @Test func copiesAndExportsWhatImportLoadsBack() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "backup-\(UUID())").path()
    for sub in ["live", "copy"] { try FileManager.default.createDirectory(atPath: "\(dir)/\(sub)", withIntermediateDirectories: true) }
    let live = try DatabaseQueue(path: "\(dir)/live.db")
    // Appended out of replay order, so the journal (sequence order) and the book (replay order) differ in order.
    try await Log(database: live).append([
      Entry(id: "b", at: 200, event: .taskRenamed(id: "t", title: "Renamed")),
      Entry(id: "a", at: 100, event: .taskCreated(id: "t", title: "Made", placement: .inbox)),
    ])
    try await live.write { db in try db.execute(sql: "CREATE TABLE whatdo_account (user TEXT PRIMARY KEY, sync_key TEXT NOT NULL)") }
    try await live.write { db in try db.execute(sql: "INSERT INTO whatdo_account VALUES ('june', 'secret')") }

    try Backup.copy("\(dir)/live.db", to: "\(dir)/copy.db")
    #expect(try Backup.export("\(dir)/live.db", into: "\(dir)/live").hasPrefix("2 events: 1 tasks"))
    _ = try Backup.export("\(dir)/copy.db", into: "\(dir)/copy")
    for file in ["journal.ndjson", "book.json"] {
      #expect(try Data(contentsOf: URL(fileURLWithPath: "\(dir)/live/\(file)"))
        == Data(contentsOf: URL(fileURLWithPath: "\(dir)/copy/\(file)")))
    }
    let journal = try String(contentsOfFile: "\(dir)/copy/journal.ndjson", encoding: .utf8)
    #expect(journal.split(separator: "\n").map { $0.contains("\"id\":\"b\"") } == [true, false])
    // The export is what import reads: it rebuilds the same book, and the copy kept the account.
    let report = try Import.load(
      journal: journal, from: DatabaseQueue(path: "\(dir)/copy.db"),
      expected: try String(contentsOfFile: "\(dir)/live/book.json", encoding: .utf8),
      into: DatabaseQueue(path: "\(dir)/restored.db"))
    #expect(report.contains("account rows: 1"))
    #expect(report.contains("matches"))
  }
}
