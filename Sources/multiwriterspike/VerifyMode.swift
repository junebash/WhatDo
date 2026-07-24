import DatabaseClient
import Dependencies
import Foundation
import SQLiteData

/// Open the store at `path` — under ``WhatDoDatabase/defaultConfiguration``,
/// the same hardening the real app boots with, so verify's own migration
/// check-in isn't itself fail-fast under contention — and check it is
/// internally consistent and holds every writer's expected rows:
///   - `PRAGMA integrity_check` reports "ok" (no WAL/lock corruption).
///   - the outbox holds exactly the mutations a clean run would have enqueued
///     (one create + one field edit per expected row).
///   - each writer's actions are all present and live in the `actions` table.
///   - the `actions` table's total row count matches the sum of expectations
///     (nothing from one writer clobbered or hid another's rows).
///
/// Exits nonzero with a line per failing check if anything disagrees.
func runVerify(path: String, expectations: [(label: String, count: Int)]) -> Never {
  do {
    try prepareDependencies {
      try $0.bootstrapDatabase(path: path, configuration: WhatDoDatabase.defaultConfiguration)
    }
  } catch { fail("verify: could not open store at \(path): \(error)") }

  @Dependency(\.defaultDatabase) var database

  var failures: [String] = []

  do {
    let integrity = try database.read { db in try String.fetchOne(db, sql: "PRAGMA integrity_check")
    }
    if integrity != "ok" {
      failures.append("integrity_check reported \"\(integrity ?? "nil")\", expected \"ok\"")
    }
  } catch { failures.append("integrity_check query failed: \(error)") }

  let expectedMutationCount = expectations.reduce(0) { $0 + $1.count } * 2
  do {
    let outboxCount =
      try database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \"outbox\"") } ?? 0
    if outboxCount != expectedMutationCount {
      failures.append("outbox row count \(outboxCount) != expected \(expectedMutationCount)")
    }
  } catch { failures.append("outbox count query failed: \(error)") }

  var expectedActionCount = 0
  for (label, count) in expectations {
    expectedActionCount += count
    // An exact prefix comparison, not `LIKE`: a label containing SQL
    // wildcards (`_`/`%`) would otherwise be interpreted as pattern
    // metacharacters rather than literal text. `length(?)` measures the
    // prefix itself, so there's no separate character count to keep in sync.
    let prefix = "\(label)-"
    do {
      let actual =
        try database.read { db in
          try Int.fetchOne(
            db,
            sql: """
              SELECT COUNT(*) FROM "actions"
              WHERE substr("title", 1, length(?)) = ? AND "tombstoned" = 0
              """,
            arguments: [prefix, prefix]
          )
        } ?? 0
      if actual != count {
        failures.append("writer \(label): \(actual) live actions present, expected \(count)")
      }
    } catch { failures.append("writer \(label) row-count query failed: \(error)") }
  }

  do {
    let actionsTotal =
      try database.read { db in
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \"actions\" WHERE \"tombstoned\" = 0")
      } ?? 0
    if actionsTotal != expectedActionCount {
      failures.append(
        "actions table has \(actionsTotal) live rows, expected \(expectedActionCount)"
      )
    }
  } catch { failures.append("actions row-count query failed: \(error)") }

  if failures.isEmpty {
    print("VERIFY OK: \(expectations.map { "\($0.label)=\($0.count)" }.joined(separator: ", "))")
    exit(0)
  }
  print("VERIFY FAILED:")
  for failure in failures { print("  - \(failure)") }
  exit(1)
}
