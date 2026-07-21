// The sidebar's read-only Areas + Projects tree (design handoff, sidebar
// Group 2). Reads ``AreaRecord``/``ProjectRecord`` reactively — the identical
// `@FetchAll(...live)` pattern ``ListFeature/ListModel`` already uses for
// ``DatabaseClient/ActionRecord`` — and derives a flat, depth-annotated tree
// client-side from each record's `parent` field. No new query and no
// persisted ordering: MVP data volumes make an in-memory group-by cheap, and
// recomputing fresh off the fetched arrays means the tree can never drift out
// of sync with a pull/rollback the way a separately-maintained order could.
//
// DO-92 shipped the tree as display-only shell scaffolding; DO-93 (create) and
// DO-95 (project on-hold ⇄ active toggle) have since added the write surface
// below. The tree itself still has no tap-to-select/rename (DO-94's fields
// panel is action-only), and it deliberately omits the design mock's per-row
// counts, since a real count would require pulling in action-level data this
// model has no other reason to fetch, and a fabricated one would be worse than
// none.

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine

@MainActor @Observable public final class SidebarModel {
  /// Live (non-tombstoned) areas, observed reactively from the local store.
  @ObservationIgnored @FetchAll(AreaRecord.live) public var areaRecords: [AreaRecord]

  /// Live (non-tombstoned) projects, observed reactively from the local store.
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  /// The last project-status-toggle write failure, surfaced inline in the
  /// sidebar (PRD §8.10: never silent, never thrown to the UI). Realistically
  /// only a local-store failure — a status write breaks no §8.1 containment
  /// invariant, so the mutation layer never rejects it (DO-95 design §0).
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init() {}

  /// The Areas + Projects tree, flattened in display order with each row's
  /// nesting depth: root areas first, each area's child areas and
  /// directly-filed projects beneath it, then top-level projects (and any
  /// sub-projects nested under those).
  public var containerTree: [ContainerTreeRow] {
    areaRows(under: nil, depth: 0) + projectRows(under: nil, depth: 0)
  }

  /// Force the reactive queries to reload synchronously — for tests that
  /// assert on the tree right after a write, without waiting on the
  /// observation scheduler (mirrors ``ListFeature/ListModel/load()``).
  public func load() async throws {
    try await $areaRecords.load()
    try await $projectRecords.load()
  }

  /// Move a project to `status` (DO-95, PRD §8.4). One optimistic
  /// `setProjectFields([.projectStatus(...)])` through the sync engine —
  /// synchronous, surfacing (not throwing) any failure via ``errorMessage``,
  /// mirroring ``AppFeature/ActionFieldsModel/setStatus(_:for:)``. Deliberately
  /// *general* (sets any category, not a hard-coded flip): the view decides the
  /// toggle direction from the row's current state, so this same intent serves a
  /// fuller status control in P16 (DO-40) without change.
  public func setProjectStatus(_ status: ProjectStatusCategory, for id: SharedUtilities.EntityID<Project>)
  {
    do {
      try syncEngine.write(.setProjectFields(id, [.projectStatus(status)]))
      errorMessage = nil
    } catch { errorMessage = error.localizedDescription }
  }

  /// This area's direct child areas, each followed by its own subtree
  /// (child areas, then that area's directly-filed projects).
  private func areaRows(under parentID: UUID?, depth: Int) -> [ContainerTreeRow] {
    areaRecords.filter { $0.parent == parentID }.flatMap { area in
      [
        ContainerTreeRow(
          id: "area-\(area.id.uuidString)", title: area.title, kind: .area, depth: depth,
          isOnHold: area.status == .onHold, projectID: nil)
      ] + areaRows(under: area.id, depth: depth + 1)
        + projectRows(under: .area(SharedUtilities.EntityID(rawValue: area.id)), depth: depth + 1)
    }
  }

  /// This container's direct child projects, each followed by its own
  /// sub-projects.
  private func projectRows(under parent: ProjectParent?, depth: Int) -> [ContainerTreeRow] {
    projectRecords.filter { $0.parent == parent }.flatMap { project in
      [
        ContainerTreeRow(
          id: "project-\(project.id.uuidString)", title: project.title, kind: .project,
          depth: depth, isOnHold: project.status == .onHold,
          projectID: SharedUtilities.EntityID(rawValue: project.id))
      ] + projectRows(under: .project(SharedUtilities.EntityID(rawValue: project.id)), depth: depth + 1)
    }
  }
}

/// One row of the flattened Areas + Projects tree: enough to render an
/// indented, dimmed-when-on-hold list row, and nothing else — no selection
/// state, no counts (see file header).
public struct ContainerTreeRow: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case area, project }

  public let id: String
  public let title: String
  public let kind: Kind
  public let depth: Int
  public let isOnHold: Bool

  /// The typed project id for a `.project` row — the toggle target (DO-95).
  /// `nil` for `.area` rows (areas have no on-hold toggle in DO-95; area
  /// lifecycle is out of scope — see Half B non-goal). Carried rather than
  /// re-parsed from `id` so the context menu writes a real `EntityID<Project>`.
  public let projectID: SharedUtilities.EntityID<Project>?
}
