// ReviewFeature
//
// The Review surfaces (PRD §8.8): a passive "needs review" view plus an
// unobtrusive badge count (DO-25), and a step-through review session (DO-26).
// Review is a tool the user picks up, never a nag — it surfaces due nodes
// passively and is *never* pushed as a notification, and it contributes **no
// urgency** (this module has no ``UrgencyEngine`` dependency at all).
//
// Like ``SidebarFeature``/``PlanningFeature``, the model reads the same live
// ``DatabaseClient`` records the rest of the app observes (areas + projects)
// and derives everything fresh on each read — no stored order, so a synced pull
// or a mark-reviewed write re-derives the due set with nothing to invalidate.

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine

/// The observable model behind the Review surfaces. Projects the live area and
/// project records into ``ReviewNode``s, exposes the due set and its count (the
/// needs-review view and the badge, DO-25), and — for DO-26 — mints the
/// mark-reviewed / configure mutations.
@MainActor @Observable public final class ReviewModel {
  /// Live (non-tombstoned) areas, observed reactively (matches
  /// ``SidebarFeature/SidebarModel/areaRecords``).
  @ObservationIgnored @FetchAll(AreaRecord.live) public var areaRecords: [AreaRecord]

  /// Live (non-tombstoned) projects, observed reactively.
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  /// The active review session (DO-26), or `nil` when the user is on the list.
  /// Holds a snapshot of the due set captured when the session began plus a
  /// cursor, so marking a node reviewed (which drops it out of ``dueNodes``)
  /// still advances predictably through the rest — see ``ReviewSession``.
  public var session: ReviewSession?

  /// The last local-write failure, surfaced inline rather than thrown (PRD
  /// §8.10: never silent, never blocks the user) — mirrors
  /// ``PlanningFeature/PlanningModel/errorMessage``.
  public var errorMessage: String?

  public init() {}

  /// Every reviewable container as a ``ReviewNode`` — the whole set the review
  /// config surface (DO-26) offers to schedule, regardless of whether each is
  /// currently due. Areas first, then projects; within each, by title then id
  /// for a stable order.
  public var allNodes: [ReviewNode] {
    let nodes =
      areaRecords.map { ReviewNode(area: $0.area) }
      + projectRecords.map { ReviewNode(project: $0.project) }
    return nodes.sorted(by: Self.byTitle)
  }

  /// Every node the review config editor should offer scheduling controls for
  /// (DO-26) — ``allNodes`` minus terminal ones (Done/Cancelled projects,
  /// Retired areas). ``SharedModels/Reviewable/needsReview(now:)`` permanently
  /// excludes a terminal node regardless of frequency/date, so surfacing it in
  /// the editor would let a user configure settings that can never actually
  /// make it due — silently inert effort. Session/lookup code keeps using
  /// ``allNodes``/``node(for:)`` directly, unfiltered: a session's queue is
  /// already restricted to (non-terminal) ``dueNodes``, so this filter only
  /// needs to reach the editor's list.
  public var configurableNodes: [ReviewNode] { allNodes.filter { !$0.isReviewStatusTerminal } }

  /// The nodes due for review right now (PRD §8.8's `reviewDate ≤ now` filter),
  /// most overdue first (then title), so the list and the session step through
  /// the same order. Uses the shared ``SharedModels/Reviewable/needsReview(now:)``
  /// predicate, so "shown here" always agrees with the badge count.
  public var dueNodes: [ReviewNode] {
    let now = date.now
    return allNodes.filter { $0.needsReview(now: now) }.sorted { lhs, rhs in
      switch (lhs.reviewDate, rhs.reviewDate) {
      case (let left?, let right?) where left != right: return left < right
      default: return Self.byTitle(lhs, rhs)
      }
    }
  }

  /// The unobtrusive badge count (DO-25): how many nodes are due for review. A
  /// passive number the shell renders beside the Review destination — never a
  /// notification.
  public var dueCount: Int { dueNodes.count }

  /// Force the reactive queries to reload synchronously — for tests that assert
  /// right after a write, without waiting on the observation scheduler (mirrors
  /// ``SidebarFeature/SidebarModel/load()``).
  public func load() async throws {
    try await $areaRecords.load()
    try await $projectRecords.load()
  }

  /// Deterministic order: title (case/diacritic-insensitive), ties broken by
  /// raw id so equal-titled siblings never reorder between reads.
  private static func byTitle(_ lhs: ReviewNode, _ rhs: ReviewNode) -> Bool {
    switch lhs.title.localizedStandardCompare(rhs.title) {
    case .orderedAscending: return true
    case .orderedDescending: return false
    case .orderedSame: return lhs.node.id.uuidString < rhs.node.id.uuidString
    }
  }

  /// Re-resolve a node fresh from the live records — never a cached snapshot, so
  /// a concurrent edit/sync can't leave a session or an editor pointing at stale
  /// data (mirrors ``AppFeature/AppModel/selectedContainer``).
  public func node(for id: ContainerNode) -> ReviewNode? { allNodes.first { $0.node == id } }

  // MARK: - Session (DO-26)

  /// Begin a review session over the current due set (PRD §8.8's "step through
  /// the due set"), starting at `node` if given (a tapped row) or the first due
  /// node otherwise. A no-op when nothing is due.
  public func beginSession(startingAt node: ReviewNode? = nil) {
    let queue = dueNodes.map(\.node)
    guard !queue.isEmpty else { return }
    let index = node.flatMap { queue.firstIndex(of: $0.node) } ?? 0
    session = ReviewSession(queue: queue, index: index)
  }

  /// The node the session is currently presenting, re-resolved live. `nil` once
  /// the session has stepped past the end (``ReviewSession/isComplete``) or when
  /// no session is active.
  ///
  /// A queue entry can stop resolving mid-session — the project/area it names
  /// was tombstoned by a sync pull or an outbox reconciliation while this
  /// device still has it queued. Silently advancing past such entries (rather
  /// than returning `nil` for them, which ``ReviewSessionView`` can't tell
  /// apart from "session complete") keeps a vanished node from masquerading as
  /// the end of the pass and abandoning everything still queued after it.
  public var currentSessionNode: ReviewNode? {
    while let current = session?.currentNode, node(for: current) == nil { session?.index += 1 }
    guard let current = session?.currentNode else { return nil }
    return node(for: current)
  }

  /// Mark the session's current node reviewed and step to the next. Advancing
  /// its ``SharedModels/Reviewable/reviewDate`` (by frequency, or clearing it
  /// for a one-off) drops it out of ``dueNodes`` — the session steps over its
  /// own frozen queue, so the rest still advance regardless.
  public func markCurrentReviewed() {
    if let current = currentSessionNode { markReviewed(current) }
    advanceSession()
  }

  /// Step past the current node without marking it reviewed (leaves it due).
  public func skipCurrent() { advanceSession() }

  /// End the session, returning to the needs-review list.
  public func endSession() { session = nil }

  private func advanceSession() {
    guard session != nil else { return }
    session?.index += 1
  }

  // MARK: - Review intents (DO-26 / DO-27)

  /// Mark a node reviewed: advance its next-review date by its frequency, or
  /// clear it for a one-off node with no cadence (PRD §8.8, DO-27). One
  /// optimistic write through the sync engine, surfacing (not throwing) any
  /// failure — mirrors ``PlanningFeature/PlanningModel/complete(_:)``.
  public func markReviewed(_ node: ReviewNode) {
    let next = node.nextReviewDate(reviewedAt: date.now)
    write(node, project: { .projectReviewDate(next) }, area: { .areaReviewDate(next) })
  }

  /// Set (or clear) a node's review frequency (DO-27). When a cadence is set on
  /// a node that has no scheduled review yet, this also seeds ``reviewDate`` to
  /// now so the node becomes due for its first review immediately — otherwise a
  /// freshly-configured node would silently never surface until manually dated.
  /// Conversely, clearing the cadence ("No reviews") also clears any pending
  /// ``ReviewNode/reviewDate``: ``SharedModels/Reviewable/needsReview(now:)``
  /// ignores `reviewFrequency` entirely, so a leftover past *or* future date
  /// would otherwise keep the node in ``dueNodes``/``dueCount`` forever after
  /// the user just asked to stop reviewing it.
  public func setFrequency(_ frequency: ReviewFrequency?, for node: ReviewNode) {
    // Clearing the cadence clears an existing date; setting one seeds an
    // absent date to now. Either way, an unchanged date (already-nil on
    // clear, already-set on setting a cadence) needs no write.
    let shouldWriteDate: Bool
    let dateValue: Date?
    if frequency == nil {
      shouldWriteDate = node.reviewDate != nil
      dateValue = nil
    } else {
      shouldWriteDate = node.reviewDate == nil
      dateValue = date.now
    }
    write(
      node,
      project: {
        var changes: [FieldChange] = [.projectReviewFrequency(frequency)]
        if shouldWriteDate { changes.append(.projectReviewDate(dateValue)) }
        return changes
      },
      area: {
        var changes: [FieldChange] = [.areaReviewFrequency(frequency)]
        if shouldWriteDate { changes.append(.areaReviewDate(dateValue)) }
        return changes
      }
    )
  }

  /// Replace a node's flat review checklist (DO-27).
  public func setChecklist(_ items: [String], for node: ReviewNode) {
    write(node, project: { .projectReviewChecklist(items) }, area: { .areaReviewChecklist(items) })
  }

  /// Mint the correct per-kind `setFields` for `node` from a single field
  /// change, so an intent names the field once instead of duplicating the
  /// project/area routing at every call site.
  private func write(_ node: ReviewNode, project: () -> FieldChange, area: () -> FieldChange) {
    write(node, project: { [project()] }, area: { [area()] })
  }

  /// The multi-field variant: some intents (setting a frequency that also seeds
  /// a date) write more than one field in one mutation.
  private func write(_ node: ReviewNode, project: () -> [FieldChange], area: () -> [FieldChange]) {
    let mutation: Mutation
    switch node.node {
    case .project(let id): mutation = .setProjectFields(id, project())
    case .area(let id): mutation = .setAreaFields(id, area())
    }
    do {
      try syncEngine.write(mutation)
      errorMessage = nil
    } catch { errorMessage = error.localizedDescription }
  }
}

/// A step-through pass over a snapshot of the due set (PRD §8.8, DO-26).
///
/// The queue is frozen when the session begins rather than re-read live: marking
/// a node reviewed advances its date and drops it out of ``ReviewModel/dueNodes``,
/// so a live-driven "current = first due" would skip unpredictably. A fixed
/// queue plus a cursor steps through exactly the set the user opened, in order,
/// whether they mark each reviewed or skip it.
public struct ReviewSession: Equatable, Sendable {
  /// The due nodes captured at session start, in list order.
  public var queue: [ContainerNode]
  /// The cursor into ``queue``; equals `queue.count` once the pass is complete.
  public var index: Int

  public init(queue: [ContainerNode], index: Int = 0) {
    self.queue = queue
    self.index = index
  }

  /// The node id currently under review, or `nil` once complete.
  public var currentNode: ContainerNode? {
    guard index >= 0, index < queue.count else { return nil }
    return queue[index]
  }

  /// Whether the pass has stepped past the last node.
  public var isComplete: Bool { index >= queue.count }

  /// One-based position and total, for a "3 of 7" progress caption.
  public var position: Int { min(index + 1, queue.count) }
  public var total: Int { queue.count }
}
