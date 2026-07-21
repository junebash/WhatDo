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
}
