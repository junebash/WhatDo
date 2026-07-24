// SyncEngine
//
// The client-side sync orchestrator that closes the loop (PRD §8.10,
// Cornerstone 2). It sits above ``DatabaseClient`` (the local materialized store
// + outbox + cursor) and ``ApiClient`` (the server transport), both resolved via
// `swift-dependencies`, and coordinates the four-step dance:
//
//   1. Local write — record a mutation, apply it optimistically, enqueue it.
//   2. Push — drain the outbox to the server; on accept, clear it and advance.
//   3. Pull — fetch the server-ordered tail after the cursor, fold it in (LWW),
//      advance the cursor.
//   4. Reject → rollback — undo a rejected mutation's optimistic effect by
//      re-pulling authoritative state and rebuilding, then surface the reason
//      non-blockingly (the caller shows it; sync itself never throws on a reject).
//
// The engine is a struct-of-closures dependency, matching ``DatabaseClient`` and
// ``ApiClient``: `.live` holds the real orchestration and captures its two
// collaborators from `@Dependency` at call time, so tests exercise the exact
// same logic against the mock ``ApiClient`` and an in-memory database.

import ApiClient
import DatabaseClient
import Dependencies
import Foundation
import SharedAPI
import SharedMutations
import SharedUtilities
import Tagged

/// What one ``SyncEngine/sync`` pass did — returned so the caller can surface a
/// non-blocking summary (PRD §8.10: rejects are never silent, but they also
/// never block the user).
public struct SyncOutcome: Sendable, Equatable {
  /// How many pushed mutations the server accepted and totally-ordered.
  public var accepted: Int

  /// How many server-ordered mutations were folded in from the pull.
  public var pulled: Int

  /// The mutations the server refused, each with its reason. Non-empty means the
  /// engine rolled their optimistic effect back.
  public var rejections: [RejectedMutation]

  /// A user-facing label naming each rejected mutation's target, keyed by
  /// mutation id: the affected action's quoted title, or a short entity-id
  /// fallback. The reject path (``RejectedMutation``) carries only ids, so the
  /// engine populates this by reading each rejected mutation back out of the
  /// pushed batch — letting the message say *which* item rolled back.
  public var rejectionLabels: [EntityID<Mutation>: String]

  public init(
    accepted: Int = 0,
    pulled: Int = 0,
    rejections: [RejectedMutation] = [],
    rejectionLabels: [EntityID<Mutation>: String] = [:]
  ) {
    self.accepted = accepted
    self.pulled = pulled
    self.rejections = rejections
    self.rejectionLabels = rejectionLabels
  }

  /// Whether this pass rolled anything back.
  public var didRollBack: Bool { !rejections.isEmpty }

  /// A short, user-facing summary of any rejections, or `nil` if the pass was
  /// clean — the non-blocking message the UI can show. Names the affected item
  /// (e.g. `"Water the plants" was rolled back: targets an unknown item.`),
  /// falling back to a generic phrase only when the label can't be resolved.
  public var rejectionMessage: String? {
    guard !rejections.isEmpty else { return nil }
    func label(_ rejection: RejectedMutation) -> String {
      rejectionLabels[rejection.id] ?? "A change"
    }
    if rejections.count == 1, let only = rejections.first {
      return "\(label(only)) was rolled back: \(only.reason.userDescription)."
    }
    let items = rejections.map { "\(label($0)): \($0.reason.userDescription)" }
    return "\(rejections.count) changes were rolled back: \(items.joined(separator: "; "))."
  }
}

/// The client sync orchestrator (PRD §8.10). See the module doc for the loop.
public struct SyncEngine: Sendable {
  /// Optimistic local write: apply the mutation to the materialized tables and
  /// enqueue it in the outbox in one step, so it shows in the UI immediately and
  /// is queued for the next push. Does not touch the network — the caller
  /// triggers ``sync`` (on launch, after a local change, or on a manual
  /// "sync now").
  public var write: @Sendable (_ mutation: Mutation) throws -> Void

  /// Push the outbox, then pull the server tail, rolling back any rejects.
  /// Returns a ``SyncOutcome`` describing the pass. Throws only on a transport /
  /// server / decoding failure (``ApiClientError``) — a per-mutation reject is
  /// data in the outcome, not an error, so it never blocks the user.
  public var sync: @Sendable () async throws -> SyncOutcome

  public init(
    write: @escaping @Sendable (Mutation) throws -> Void,
    sync: @escaping @Sendable () async throws -> SyncOutcome
  ) {
    self.write = write
    self.sync = sync
  }
}

// MARK: - Live implementation

extension SyncEngine {
  /// The real orchestrator. Resolves ``DatabaseClient`` and ``ApiClient`` from
  /// `@Dependency` inside each closure, so overriding either (e.g. the mock API
  /// client + in-memory DB under tests) transparently reroutes the same logic.
  public static let live = SyncEngine(
    write: { mutation in
      @Dependency(\.databaseClient) var databaseClient
      try databaseClient.enqueue(mutation)
    },
    sync: {
      @Dependency(\.databaseClient) var databaseClient
      @Dependency(\.apiClient) var apiClient

      var accepted = 0
      var rejections: [RejectedMutation] = []
      var rejectionLabels: [EntityID<Mutation>: String] = [:]

      // 1. Push — drain the outbox. On accept, clear it and advance the cursor
      //    past our own just-ordered writes so the pull below doesn't re-fetch
      //    them (single-writer slice: the accepted sequences are contiguous with
      //    what this client has already seen).
      let pending = try databaseClient.pendingMutations()
      if !pending.isEmpty {
        let response = try await apiClient.push(pending)
        accepted = response.accepted.count
        rejections = response.rejected
        // Name each rejected mutation from the batch we just pushed, so the
        // rollback message can say which item it undid (the reject only has ids).
        let pendingByID = Dictionary(
          pending.map { ($0.id, $0) },
          uniquingKeysWith: { first, _ in first }
        )
        for rejection in rejections {
          rejectionLabels[rejection.id] = pendingByID[rejection.id].map(rollbackLabel(for:))
        }
        if !response.accepted.isEmpty { try databaseClient.acknowledge(response.accepted) }
        var cursor = try databaseClient.pullCursor()
        if let pushed = response.cursor.lastSequence, pushed > (cursor.lastSequence ?? .min) {
          cursor.lastSequence = pushed
          try databaseClient.setPullCursor(cursor)
        }
      }

      // 2. Pull — fold the server-ordered tail after the cursor. The pull is
      //    page-bounded (JB-259), so drain until a page comes back empty.
      let pulled = try await drainPull(databaseClient: databaseClient, apiClient: apiClient)

      // 3. Reject → rollback — re-pull the authoritative log and rebuild, so the
      //    rejected mutation's optimistic effect is discarded. The reason is
      //    returned (non-blocking), never thrown.
      if !rejections.isEmpty {
        try await rollBack(rejections, databaseClient: databaseClient, apiClient: apiClient)
      }

      return SyncOutcome(
        accepted: accepted,
        pulled: pulled,
        rejections: rejections,
        rejectionLabels: rejectionLabels
      )
    }
  )

  /// A user-facing label naming a rejected mutation's target: the affected
  /// action's quoted title when the op carries one, else a short prefix of the
  /// entity id so the message still points at *something* concrete.
  private static func rollbackLabel(for mutation: Mutation) -> String {
    if let title = mutation.targetTitle, !title.isEmpty { return "\"\(title)\"" }
    return "item \(mutation.entityID.uuidString.prefix(8))"
  }

  /// Pull and apply the server-ordered tail after the current cursor until a page
  /// comes back empty (or fails to advance), returning how many mutations were
  /// applied. ``DatabaseClient/applyServerMutations`` advances the cursor as it
  /// folds each batch, so each iteration reads the freshly-advanced cursor.
  private static func drainPull(
    databaseClient: DatabaseClient,
    apiClient: ApiClient
  ) async throws -> Int {
    var applied = 0
    while true {
      let cursor = try databaseClient.pullCursor()
      let response = try await apiClient.pull(cursor)
      if response.mutations.isEmpty { break }
      try databaseClient.applyServerMutations(response.mutations)
      applied += response.mutations.count
      // Guard against a page that fails to move the cursor forward (e.g. all
      // unordered), so a misbehaving server can't spin us forever.
      if try databaseClient.pullCursor() == cursor { break }
    }
    return applied
  }

  /// Roll a batch of rejected mutations back (PRD §8.10). Drops them from the
  /// outbox so they are never retried, then re-pulls the entire authoritative log
  /// from the beginning and rebuilds the materialized projection — the simplest
  /// correct undo, since a rejected write leaves no compensating entry in the log
  /// to fold forward.
  private static func rollBack(
    _ rejections: [RejectedMutation],
    databaseClient: DatabaseClient,
    apiClient: ApiClient
  ) async throws {
    try databaseClient.acknowledge(rejections.map(\.id))

    var serverLog: [Mutation] = []
    var cursor = PullCursor.initial
    while true {
      let response = try await apiClient.pull(cursor)
      if response.mutations.isEmpty { break }
      serverLog.append(contentsOf: response.mutations)
      if response.cursor == cursor { break }
      cursor = response.cursor
    }
    try databaseClient.rebuildFromServerLog(serverLog, cursor)
  }
}

// MARK: - Dependency registration

extension SyncEngine: DependencyKey {
  public static var liveValue: SyncEngine { .live }

  /// The orchestration is collaborator-agnostic; under tests it runs against the
  /// overridden mock ``ApiClient`` and the in-memory ``DatabaseClient``.
  public static var testValue: SyncEngine { .live }
}

extension DependencyValues {
  public var syncEngine: SyncEngine {
    get { self[SyncEngine.self] }
    set { self[SyncEngine.self] = newValue }
  }
}

// MARK: - Reason phrasing

extension SyncRejectionReason {
  /// A short, human-readable phrase for a non-blocking rollback message.
  fileprivate var userDescription: String {
    switch self {
    case .cycle: return "would create a cycle"
    // Not always literally "deleted": a same-id convert (action→project) vacates
    // the old kind's slot, so a reference naming the entity by its OLD kind reads
    // as absent to the kind-keyed reference check and is rejected here even
    // though the entity is alive under the new kind. "No longer available" stays
    // accurate for both that case and the common genuinely-deleted one.
    case .tombstonedReference: return "references an item that's no longer available"
    case .unknownEntity: return "targets an unknown item"
    case .malformedOperation: return "was not a valid change"
    case .missingParent: return "needs a parent unless it is in Triage"
    case .kindConflict: return "conflicts with an existing item of a different kind"
    case .wouldOrphanChildren: return "would orphan the items filed under it"
    case .terminalRequiresResolvedDescendants:
      return "can't complete while it still has unfinished items — cancel the remaining items first"
    case .other(let detail): return detail
    }
  }
}
