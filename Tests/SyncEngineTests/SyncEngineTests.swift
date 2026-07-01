import ApiClient
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient
@testable import SyncEngine

@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }) struct SyncEngineTests
{
  @Dependency(\.databaseClient) var databaseClient
  @Dependency(\.defaultDatabase) var database

  // MARK: Optimistic apply

  @Test("write applies a mutation optimistically and queues it, without any network call")
  func optimisticApply() async throws {
    @Dependency(\.syncEngine) var syncEngine

    let action = Action(title: "Water the plants")
    try syncEngine.write(.create(action))

    // Materialized immediately for the UI to observe...
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])

    // ...and queued for the next push.
    let pending = try databaseClient.pendingMutations()
    #expect(pending.map(\.entityID) == [action.id.rawValue])
  }

  // MARK: Push / pull round-trip

  @Test(
    "an offline write survives a push/pull round-trip: cleared from the outbox, cursor advances")
  func pushPullRoundTrip() async throws {
    let action = Action(title: "Buy milk")
    let mutation = Mutation.create(action)

    let pushed = LockIsolated<[Mutation]>([])
    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [
          .success(
            PushResponse(accepted: [mutation.id], rejected: [], cursor: PullCursor(lastSequence: 1))
          )
        ],
        pullResponses: [
          // Everything the client pushed is already known optimistically and the
          // cursor jumped past it, so the tail after it is empty.
          .success(PullResponse(mutations: [], cursor: PullCursor(lastSequence: 1)))
        ], onPush: { mutations in pushed.withValue { $0 = mutations } })
    } operation: {
      @Dependency(\.syncEngine) var syncEngine

      try syncEngine.write(mutation)
      let outcome = try await syncEngine.sync()

      #expect(outcome == SyncOutcome(accepted: 1, pulled: 0, rejections: []))
      #expect(outcome.didRollBack == false)
      #expect(outcome.rejectionMessage == nil)
    }

    // The server saw exactly the pushed mutation.
    #expect(pushed.value.map(\.id) == [mutation.id])

    // The action persists, the outbox is drained, and the cursor advanced.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 1))
  }

  @Test("a pull with no pending writes folds the server tail in by LWW and advances the cursor")
  func pullAppliesServerTail() async throws {
    let first = Action(title: "From the server")
    let second = Action(title: "Also from the server")
    var createFirst = Mutation.create(first)
    createFirst.sequence = 1
    var renameFirst = Mutation.setActionFields(first.id, [.title("Renamed by server")])
    renameFirst.sequence = 2
    var createSecond = Mutation.create(second)
    createSecond.sequence = 3

    try await withDependencies {
      $0.apiClient = .mock(pullResponses: [
        .success(
          PullResponse(
            mutations: [createFirst, renameFirst, createSecond], cursor: PullCursor(lastSequence: 3)
          )), .success(PullResponse(mutations: [], cursor: PullCursor(lastSequence: 3))),
      ])
    } operation: {
      @Dependency(\.syncEngine) var syncEngine

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 0)
      #expect(outcome.pulled == 3)
      #expect(outcome.rejections.isEmpty)
    }

    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.count == 2)
    // The per-field LWW rename applied on top of the create.
    #expect(materialized.first { $0.id == first.id.rawValue }?.title == "Renamed by server")
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 3))
  }

  // MARK: Reject → rollback

  @Test("a rejected mutation rolls back while an accepted sibling survives; reason is surfaced")
  func rejectRollsBack() async throws {
    let kept = Action(title: "Accepted")
    let doomed = Action(title: "Rejected")
    let keptMutation = Mutation.create(kept)
    let doomedMutation = Mutation.create(doomed)

    var orderedKept = keptMutation
    orderedKept.sequence = 1

    try await withDependencies {
      $0.apiClient = .mock(
        pushResponses: [
          .success(
            PushResponse(
              accepted: [keptMutation.id],
              rejected: [RejectedMutation(id: doomedMutation.id, reason: .tombstonedReference)],
              cursor: PullCursor(lastSequence: 1)))
        ],
        pullResponses: [
          // drainPull after the push (cursor already at 1): empty tail.
          .success(PullResponse(mutations: [], cursor: PullCursor(lastSequence: 1))),
          // rollback re-pulls the authoritative log from the beginning: only the
          // accepted mutation is in it — the rejected one never made the log.
          .success(PullResponse(mutations: [orderedKept], cursor: PullCursor(lastSequence: 1))),
          .success(PullResponse(mutations: [], cursor: PullCursor(lastSequence: 1))),
        ])
    } operation: {
      @Dependency(\.syncEngine) var syncEngine

      try syncEngine.write(keptMutation)
      try syncEngine.write(doomedMutation)
      // Both are optimistically visible before the sync.
      let before = try await database.read { try ActionRecord.live.fetchAll($0) }
      #expect(before.count == 2)

      let outcome = try await syncEngine.sync()
      #expect(outcome.accepted == 1)
      #expect(
        outcome.rejections == [
          RejectedMutation(id: doomedMutation.id, reason: .tombstonedReference)
        ])
      #expect(outcome.didRollBack)
      #expect(outcome.rejectionMessage == "1 change was rolled back: references a deleted item.")
    }

    // The rejected action is gone; the accepted one survives from authoritative
    // state; the outbox is empty.
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [kept])
    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(try databaseClient.pullCursor() == PullCursor(lastSequence: 1))
  }

  @Test("a transport failure on push surfaces as an error and leaves the outbox intact")
  func pushTransportFailurePreservesOutbox() async throws {
    let action = Action(title: "Offline")
    let mutation = Mutation.create(action)

    try await withDependencies {
      $0.apiClient = .mock(pushResponses: [.failure(.transport("offline"))])
    } operation: {
      @Dependency(\.syncEngine) var syncEngine

      try syncEngine.write(mutation)
      await #expect(throws: ApiClientError.transport("offline")) { _ = try await syncEngine.sync() }
    }

    // Nothing lost: the optimistic write stays queued for a later retry.
    #expect(try databaseClient.pendingMutations().map(\.id) == [mutation.id])
    let materialized = try await database.read { try ActionRecord.live.fetchAll($0) }
    #expect(materialized.map(\.action) == [action])
  }
}
