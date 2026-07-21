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

  public init(selection: ContainerNode? = nil) { self.selection = selection }

  /// The Areas + Projects tree, flattened in display order with each row's
  /// nesting depth: root areas first (each followed by its child areas and
  /// directly-filed projects), then top-level projects. Recomputed fresh from
  /// the fetched arrays on every read — no persisted order (matches
  /// SidebarModel.containerTree's rationale; this module owns its own copy of
  /// that flatten by deliberate choice — see design doc §3).
  public var rows: [ContainerPickerRow] {
    areaRows(under: nil, depth: 0) + projectRows(under: nil, depth: 0)
  }

  /// Force the reactive queries to reload synchronously — for tests asserting
  /// right after a direct write (mirrors SidebarModel.load()).
  public func load() async throws {
    try await $areaRecords.load()
    try await $projectRecords.load()
  }

  private func areaRows(under parentID: UUID?, depth: Int) -> [ContainerPickerRow] {
    areaRecords.filter { $0.parent == parentID }.flatMap { area in
      [
        ContainerPickerRow(
          node: .area(SharedUtilities.EntityID(rawValue: area.id)), title: area.title, depth: depth,
          isOnHold: area.status == .onHold)
      ] + areaRows(under: area.id, depth: depth + 1)
        + projectRows(under: .area(SharedUtilities.EntityID(rawValue: area.id)), depth: depth + 1)
    }
  }

  private func projectRows(under parent: ProjectParent?, depth: Int) -> [ContainerPickerRow] {
    projectRecords.filter { $0.parent == parent }.flatMap { project in
      [
        ContainerPickerRow(
          node: .project(SharedUtilities.EntityID(rawValue: project.id)), title: project.title,
          depth: depth, isOnHold: project.status == .onHold)
      ]
        + projectRows(
          under: .project(SharedUtilities.EntityID(rawValue: project.id)), depth: depth + 1)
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
    model: ContainerPickerModel, onCreateNew: @escaping (ContainerKind) -> Void,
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
          "No areas or projects yet", systemImage: "hexagon",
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
        Button("New Project…") { onCreateNew(.project) }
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
    width: 320, height: 400)
}
