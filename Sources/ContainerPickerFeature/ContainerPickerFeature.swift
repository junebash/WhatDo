// ContainerPickerFeature
//
// The reusable "pick a Project or Area" tree component (DO-28, PRD §8.7): a
// live, depth-annotated Areas+Projects tree with native single-selection, plus a
// "New Area…"/"New Project…" escape hatch surfaced as a closure — this module
// never writes anything itself (mirrors InboxFeature: DatabaseClient but no
// SyncEngine). AppFeature's ClarifyModel is today's one host; PlanningFeature
// (P13) is the reuse this shape is built for. The module deliberately cannot own
// container *creation* (ContainerCreateModel lives in AppFeature, above this
// module in the graph) — hence the onCreateNew closure seam.

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI

// MARK: - Model

@MainActor @Observable public final class ContainerPickerModel {
  /// Live (non-tombstoned) areas — the identical query SidebarModel uses.
  @ObservationIgnored @FetchAll(AreaRecord.live) public var areaRecords: [AreaRecord]
  /// Live (non-tombstoned) projects.
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  /// The currently-picked container, or `nil` before any pick. `nil` is a legal
  /// steady state — the host decides whether a selection is required (DO-28's
  /// plain assign-parent path requires one; its convert-to-project path does
  /// not, since a top-level Project is legal).
  public var selection: ContainerNode?

  /// Restrict ``rows``/the "New…" menu to a single kind, or `nil` for no
  /// restriction (every existing host: DO-28's clarify picker, DO-94's action
  /// parent field). DO-22's Area reparent affordance is the one caller that
  /// sets this to ``ContainerKind/area``: an ``SharedModels/Area``'s `parent`
  /// is type-enforced to be another area (PRD §8.1), so a project row would be
  /// an always-illegal pick — filtering it out of the tree entirely reads as
  /// "this container can't go there" without needing a reject round-trip to
  /// say so. `var`, not an init-only `let`, so a single long-lived
  /// `ContainerPickerModel` (DO-22's inspector reparent picker) can be
  /// re-seeded per selection alongside ``selection`` rather than reconstructed.
  public var kindFilter: ContainerKind?

  public init(selection: ContainerNode? = nil, kindFilter: ContainerKind? = nil) {
    self.selection = selection
    self.kindFilter = kindFilter
  }

  /// The Areas + Projects tree, flattened in display order with each row's
  /// nesting depth: root areas first (each followed by its child areas and
  /// directly-filed projects), then top-level projects. Recomputed fresh from
  /// the fetched arrays on every read — no persisted order (matches
  /// SidebarModel.containerTree's rationale; this module owns its own copy of
  /// that flatten by deliberate choice — see design doc §3). Projects are
  /// omitted entirely when ``kindFilter`` is ``ContainerKind/area``.
  public var rows: [ContainerPickerRow] {
    areaRows(under: nil, depth: 0) + (includesProjects ? projectRows(under: nil, depth: 0) : [])
  }

  /// Force the reactive queries to reload synchronously — for tests asserting
  /// right after a direct write (mirrors SidebarModel.load()).
  public func load() async throws {
    try await $areaRecords.load()
    try await $projectRecords.load()
  }

  /// Whether project rows belong in ``rows`` at all — `false` only when
  /// ``kindFilter`` pins the tree to areas.
  private var includesProjects: Bool { kindFilter != .area }

  private func areaRows(under parentID: UUID?, depth: Int) -> [ContainerPickerRow] {
    areaRecords.filter { $0.parent == parentID }.flatMap { area in
      [
        ContainerPickerRow(
          node: .area(SharedUtilities.EntityID(rawValue: area.id)),
          title: area.title,
          depth: depth,
          isOnHold: area.status == .onHold
        )
      ] + areaRows(under: area.id, depth: depth + 1)
        + (includesProjects
          ? projectRows(under: .area(SharedUtilities.EntityID(rawValue: area.id)), depth: depth + 1)
          : [])
    }
  }

  private func projectRows(under parent: ProjectParent?, depth: Int) -> [ContainerPickerRow] {
    projectRecords.filter { $0.parent == parent }.flatMap { project in
      [
        ContainerPickerRow(
          node: .project(SharedUtilities.EntityID(rawValue: project.id)),
          title: project.title,
          depth: depth,
          isOnHold: project.status == .onHold
        )
      ]
        + projectRows(
          under: .project(SharedUtilities.EntityID(rawValue: project.id)),
          depth: depth + 1
        )
    }
  }

  /// The nearest node — starting at `node` itself and climbing every ancestor
  /// above it — whose lifecycle status is not Active, or `nil` when `node` and
  /// its ENTIRE ancestor chain are Active. Backs DO-109 (extending DO-105's
  /// Clarify caption): PRD §8.5's engage gate requires every node in a filed
  /// item's containment chain to be Active, so a non-Active link two or three
  /// levels up hides descendants exactly as effectively as a non-Active
  /// immediate parent — a caption that only inspected `node` itself (DO-105's
  /// original scope) missed that, and also missed the terminal statuses
  /// (a Done/Cancelled project, a Retired area) that are equally blocking but
  /// aren't "on hold."
  ///
  /// This is a second ancestor walk alongside
  /// ``UrgencyEngine/Availability``'s (DO-42) — normally a smell this
  /// codebase avoids — but not a redundant one: that walk is shaped around an
  /// `Action` and lives in a lower module this one cannot import upward from
  /// (`ContainerPickerFeature` sits below `ListFeature`/`UrgencyEngine` in the
  /// dependency graph), and it answers "is this action visible," not "which
  /// specific node in the chain is the problem" — a different question this
  /// caption needs answered by name. (The DO-112 gap that walk used to have —
  /// stopping the instant it reached an Area without checking that Area's own
  /// status — is fixed as of DO-42; this walk always covered areas.)
  ///
  /// Reads the SAME `areaRecords`/`projectRecords` `rows` is built from — one
  /// source of truth for "what does the tree look like right now," not a
  /// second query. Reports only the FIRST offending node (closest to `node`):
  /// naming every non-Active ancestor in a long chain would be noise, and
  /// resolving the nearest one is always the user's actionable next step.
  public func statusIssue(for node: ContainerNode) -> ContainerStatusIssue? {
    var current: ContainerNode? = node
    // Cycle guard: the DAG forbids a containment cycle, but a bad local state
    // (e.g. mid-sync) must not hang the caption in an infinite climb.
    var visited: Set<UUID> = []
    while let walking = current {
      switch walking {
      case .area(let id):
        guard visited.insert(id.rawValue).inserted else { return nil }
        guard let area = areaRecords.first(where: { $0.id == id.rawValue }) else { return nil }
        if let issue = area.status.statusIssue(title: area.title) { return issue }
        current = area.parent.map { .area(SharedUtilities.EntityID(rawValue: $0)) }
      case .project(let id):
        guard visited.insert(id.rawValue).inserted else { return nil }
        guard let project = projectRecords.first(where: { $0.id == id.rawValue }) else {
          return nil
        }
        if let issue = project.status.statusIssue(title: project.title) { return issue }
        current = project.parent.map(ContainerNode.init)
      }
    }
    return nil  // every node in the chain (down to the root) is Active
  }
}

/// The nearest non-Active node in a ``ContainerPickerModel/statusIssue(for:)``
/// walk: names which container has the problem, in human terms, so a caller
/// can say "which ancestor, and why" rather than a bare boolean.
public struct ContainerStatusIssue: Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case area, project }

  public let kind: Kind
  public let title: String

  /// Human status word ("On Hold", "Retired", "Done", "Cancelled") rather than
  /// the raw ``SharedModels/AreaStatusCategory``/``SharedModels/ProjectStatusCategory``
  /// case, so a caller never needs its own status → text mapping.
  public let statusWord: String

  /// `true` for a terminal status (Done/Cancelled/Retired), `false` for the
  /// reversible On Hold. Callers use this to phrase the fix differently — "until
  /// it's Active" reads correctly for On Hold but not for a project that is
  /// actually finished.
  public let isTerminal: Bool
}

extension AreaStatusCategory {
  /// This status as the ``ContainerStatusIssue`` a caller should caption, or
  /// `nil` for `.active` (the non-issue case). Presentation-adjacent mapping
  /// kept local to this module rather than on ``SharedModels/AreaStatusCategory``
  /// itself, mirroring how `ActionStatusCategory.displayName` lives in
  /// `AppFeature/ActionFields.swift` rather than in `SharedModels` — the wire
  /// model stays free of display text.
  fileprivate func statusIssue(title: String) -> ContainerStatusIssue? {
    switch self {
    case .active: return nil
    case .onHold:
      return ContainerStatusIssue(
        kind: .area,
        title: title,
        statusWord: "On Hold",
        isTerminal: false
      )
    case .retired:
      return ContainerStatusIssue(
        kind: .area,
        title: title,
        statusWord: "Retired",
        isTerminal: true
      )
    }
  }
}

extension ProjectStatusCategory {
  /// See ``AreaStatusCategory/statusIssue(title:)``.
  fileprivate func statusIssue(title: String) -> ContainerStatusIssue? {
    switch self {
    case .active: return nil
    case .onHold:
      return ContainerStatusIssue(
        kind: .project,
        title: title,
        statusWord: "On Hold",
        isTerminal: false
      )
    case .done:
      return ContainerStatusIssue(
        kind: .project,
        title: title,
        statusWord: "Done",
        isTerminal: true
      )
    case .cancelled:
      return ContainerStatusIssue(
        kind: .project,
        title: title,
        statusWord: "Cancelled",
        isTerminal: true
      )
    }
  }
}

/// One selectable row: enough to render an indented, dimmed-when-on-hold row and
/// to drive `List(selection:)` — `node` is BOTH the row's identity and its
/// selection value (`ContainerNode` is already `Hashable`), so identity and
/// "what would I file into" can never disagree.
public struct ContainerPickerRow: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable { case area, project }

  public let node: ContainerNode
  public var id: ContainerNode { node }
  public let title: String
  public let depth: Int
  public let isOnHold: Bool

  public var kind: Kind {
    switch node {
    case .area: return .area
    case .project: return .project
    }
  }

  public init(node: ContainerNode, title: String, depth: Int, isOnHold: Bool) {
    self.node = node
    self.title = title
    self.depth = depth
    self.isOnHold = isOnHold
  }
}

/// Which kind the picker's "New…" affordance should mint — the payload of the
/// escape-hatch closure. Deliberately NOT `AppFeature.ContainerCreateModel.Kind`
/// (unreachable from this lower module) and not worth unifying: both are
/// two-case self-explanatory area/project enums, and forcing one shared type
/// across the boundary would buy nothing but an import. The host maps
/// `ContainerKind → ContainerCreateModel.Kind` in one line.
public enum ContainerKind: Sendable, Hashable, CaseIterable { case area, project }

// MARK: - View

/// The reusable tree-picker: a native single-selection `List` over
/// `ContainerPickerModel.rows`, auto-focused so arrow keys work the instant the
/// host presents it, plus a "New…" menu that fires `onCreateNew` rather than
/// creating anything itself (the module cannot — see design doc §2).
///
/// `onDoubleClickCommit` is optional: a host wanting the standard macOS
/// "double-click a row to choose and commit" gesture passes its own gated
/// commit closure; a host that doesn't passes `nil` and gets a plain picker.
public struct ContainerTreePicker: View {
  @Bindable var model: ContainerPickerModel
  var onCreateNew: (ContainerKind) -> Void
  var onDoubleClickCommit: (() -> Void)?
  @FocusState private var listFocused: Bool

  public init(
    model: ContainerPickerModel,
    onCreateNew: @escaping (ContainerKind) -> Void,
    onDoubleClickCommit: (() -> Void)? = nil
  ) {
    self.model = model
    self.onCreateNew = onCreateNew
    self.onDoubleClickCommit = onDoubleClickCommit
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if model.rows.isEmpty {
        // The empty tree is the P6 exit-criterion path ("create a new Area →
        // file the item into it"), not a rare edge case — the "New…" menu below
        // stays visible so the user can act on it directly.
        ContentUnavailableView(
          "No areas or projects yet",
          systemImage: "hexagon",
          description: Text("Create one below to file this item into.")
        ).frame(maxWidth: .infinity)
      } else {
        List(selection: $model.selection) {
          ForEach(model.rows) { row in
            ContainerPickerRowView(row: row).tag(row.node).onTapGesture(count: 2) {
              onDoubleClickCommit?()
            }
          }
        }.focused($listFocused).task { listFocused = true }
      }

      Menu {
        Button("New Area…") { onCreateNew(.area) }
        // Hidden under an area-only filter (DO-22 Area reparent): offering to
        // create a Project here would mint an always-illegal pick — an
        // Area's parent is type-enforced to be another Area (PRD §8.1) — only
        // to have the write rejected a moment later.
        if model.kindFilter != .area { Button("New Project…") { onCreateNew(.project) } }
      } label: {
        Label("New…", systemImage: "plus")
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
  }
}

private struct ContainerPickerRowView: View {
  let row: ContainerPickerRow

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: row.kind == .area ? "hexagon" : "shippingbox").foregroundStyle(
        row.isOnHold ? .tertiary : .secondary
      ).frame(width: 16)
      Text(row.title).foregroundStyle(row.isOnHold ? .tertiary : .primary)
      Spacer()
    }.padding(.leading, CGFloat(row.depth) * 14)
  }
}

// MARK: - Preview

#Preview("Container picker") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    try? $0.defaultDatabase.write { db in
      let area = Area(title: "Health")
      try AreaRecord.upsert { AreaRecord(area) }.execute(db)
      try ProjectRecord.upsert {
        ProjectRecord(Project(title: "Run a 5k", status: .active, parent: .area(area.id)))
      }.execute(db)
    }
  }
  ContainerTreePicker(model: ContainerPickerModel(), onCreateNew: { _ in }).frame(
    width: 320,
    height: 400
  )
}
