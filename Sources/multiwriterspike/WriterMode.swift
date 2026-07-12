import DatabaseClient
import Dependencies
import Foundation
import SharedModels
import SharedMutations
import SharedUtilities

/// Open the store at `path` under `config`'s hardening and append `iterations`
/// pairs of real mutations (a create, then a field edit) through the real
/// ``DatabaseClient/enqueue(_:)`` path — the same optimistic write the app
/// makes, so this exercises the identical validation and materialization the
/// real writer does, not a bare SQLite insert.
///
/// Every write is attempted even after a prior one fails, so one process
/// always completes its full iteration count and reports a complete tally.
/// Exits nonzero if any write failed.
func runWriter(path: String, label: String, iterations: Int, config: ConfigKind) -> Never {
  do {
    try prepareDependencies {
      try $0.bootstrapDatabase(path: path, configuration: config.configuration)
    }
  } catch { fail("writer \(label): could not open store at \(path): \(error)") }

  @Dependency(\.databaseClient) var databaseClient

  var succeeded = 0
  var failureDescriptions: [String] = []

  for iteration in 0..<iterations {
    let action = Action(title: "\(label)-\(iteration)")
    do {
      try databaseClient.enqueue(.create(action))
      succeeded += 1
    } catch { failureDescriptions.append("iteration \(iteration) create: \(error)") }
    do {
      try databaseClient.enqueue(.setActionFields(action.id, [.priority(.high)]))
      succeeded += 1
    } catch { failureDescriptions.append("iteration \(iteration) setFields: \(error)") }
  }

  let attempted = iterations * 2
  print(
    "SUMMARY label=\(label) config=\(config.rawValue) attempted=\(attempted) succeeded=\(succeeded) failed=\(failureDescriptions.count)"
  )
  for description in failureDescriptions { print("  FAIL label=\(label): \(description)") }

  exit(failureDescriptions.isEmpty ? 0 : 1)
}
