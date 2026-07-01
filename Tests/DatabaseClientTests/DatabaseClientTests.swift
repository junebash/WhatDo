import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient

@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct DatabaseClientTests
{
  @Dependency(\.databaseClient) var databaseClient
  @Dependency(\.defaultDatabase) var database

  // MARK: Done-when acceptance

  @Test("The list UI can observe actions reactively") func observesActionsReactively() async throws
  {
    @FetchAll(ActionRecord.live) var records: [ActionRecord]

    #expect(records.isEmpty)

    let action = Action(title: "Water the plants")
    try databaseClient.enqueue(.create(action))
    try await $records.load()

    #expect(records.map(\.action) == [action])
  }

  @Test("A local mutation lands in both the materialized table and the outbox")
  func localMutationLandsInBothTables() async throws {
    let action = Action(title: "Buy milk")
    try databaseClient.enqueue(.create(action))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])

    let pending = try databaseClient.pendingMutations()
    #expect(pending.count == 1)
    #expect(pending.first?.entityID == action.id.rawValue)
    #expect(pending.first?.operation == .createAction(action))
  }

  // MARK: Materialization semantics

  @Test("setFields overwrites a materialized action field and still queues the mutation")
  func setFieldsUpdatesMaterializedField() async throws {
    let action = Action(title: "Draft")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.setActionFields(action.id, [.title("Final"), .priority(.high)]))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.count == 1)
    #expect(materialized.first?.title == "Final")
    #expect(materialized.first?.priority == .high)
    #expect(try databaseClient.pendingMutations().count == 2)
  }

  @Test("delete tombstones the action so it drops out of the live projection")
  func deleteTombstonesAction() async throws {
    let action = Action(title: "Temporary")
    try databaseClient.enqueue(.create(action))
    try databaseClient.enqueue(.deleteAction(action.id))

    let live = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(live.isEmpty)

    // The row is retained (tombstoned) so a re-create is ignored — a tombstone is
    // terminal, mirroring WorldState.
    try databaseClient.enqueue(.create(action))
    let stillGone = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(stillGone.isEmpty)
  }

  @Test("setCoefficient materializes into the coefficients table") func setCoefficientMaterializes()
    async throws
  {
    try databaseClient.enqueue(.setCoefficient(.high, to: 2.5))
    try databaseClient.enqueue(.setCoefficient(.high, to: 3.0))
    try databaseClient.enqueue(.setCoefficient(.low, to: 0.5))

    let coefficients = try await database.read {
      try CoefficientRecord.order(by: \.priority).fetchAll($0)
    }
    #expect(
      coefficients == [
        CoefficientRecord(priority: .high, value: 3.0),
        CoefficientRecord(priority: .low, value: 0.5),
      ])
  }

  // MARK: Cursor & server acknowledgement

  @Test("the pull cursor defaults to initial and round-trips") func pullCursorRoundTrips() throws {
    #expect(try databaseClient.pullCursor() == .initial)

    try databaseClient.setPullCursor(PullCursor(lastSequence: 42))
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 42))
  }

  @Test("applying server mutations advances the cursor and clears the acked outbox entry")
  func applyServerMutationsAdvancesCursorAndClearsOutbox() async throws {
    let action = Action(title: "Sync me")
    let local = Mutation.create(action)
    try databaseClient.enqueue(local)
    #expect(try databaseClient.pendingMutations().count == 1)

    var ordered = local
    ordered.sequence = 7
    try databaseClient.applyServerMutations([ordered])

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 7))

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
  }

  @Test("acknowledge removes the named mutations from the outbox")
  func acknowledgeRemovesFromOutbox() throws {
    let first = Mutation.create(Action(title: "One"))
    let second = Mutation.create(Action(title: "Two"))
    try databaseClient.enqueue(first)
    try databaseClient.enqueue(second)
    #expect(try databaseClient.pendingMutations().count == 2)

    try databaseClient.acknowledge([first.id])
    let pending = try databaseClient.pendingMutations()
    #expect(pending.map(\.id) == [second.id])
  }
}
