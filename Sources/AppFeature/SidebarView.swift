// The shell's left rail (design handoff: Capture button, the Views group,
// the Areas + Projects tree, and a bottom-left sync indicator). Colors and
// spacing are light approximations built from system SwiftUI styles
// (`.secondary`/`.tertiary`, `Color.accentColor`) per DO-92's scope — the
// formal design-tokens module (DO-97) and shared status components (DO-98)
// are separate, parked issues this view does not anticipate.
import ListFeature
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI

/// The left rail: the Capture button, the four-item Views group bound to
/// ``AppModel/selectedView``, the Areas + Projects tree (DO-92, browsable and,
/// since DO-22, tap-to-select), and the bottom-left sync indicator.
struct SidebarView: View {
  @Binding var selectedView: SidebarDestination
  var sidebar: SidebarModel
  var list: ListModel

  /// The DO-25 needs-review count, rendered as an unobtrusive trailing badge on
  /// the Review nav row (0 renders nothing). Passed in from the composition
  /// root's ``AppFeature/AppModel/review`` rather than read here, so this view
  /// stays decoupled from the review model's concrete type.
  var reviewDueCount: Int

  /// The container currently shown in the inspector (DO-22), so the tree can
  /// highlight the selected row — mirrors ``ListFeature/ListView``'s
  /// selection binding one level up (a plain read, not a `@Binding`: the
  /// write path is ``onSelectContainer``, routed back through
  /// ``AppFeature/AppModel/selectedContainerNode`` so a tap can also clear
  /// the mutually-exclusive action selection).
  var selectedContainerNode: ContainerNode?

  var onCapture: () -> Void
  var onCreateContainer: (ContainerCreateModel.Kind) -> Void

  /// Fired when a tree row is tapped — DO-22's browsing entry point into the
  /// inspector's container detail.
  var onSelectContainer: (ContainerNode) -> Void

  /// DO-19: a row's live descendant count, for its context menu's delete
  /// confirmation — resolved by ``AppFeature/AppModel/liveDescendantCount(of:)``,
  /// the same source ``ContainerDetailView``'s identical dialog reads.
  var descendantCount: (ContainerNode) -> Int

  /// The DO-19 cascade-delete intent for a row, fired once its own
  /// confirmation dialog is accepted.
  var onDeleteContainer: (ContainerNode) -> Void

  var body: some View {
    VStack(spacing: 0) {
      CaptureButton(onCapture: onCapture)

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          ViewsSection(selectedView: $selectedView, reviewDueCount: reviewDueCount)
          ContainerTreeSection(
            rows: sidebar.containerTree,
            selection: selectedContainerNode,
            onCreateContainer: onCreateContainer,
            onSetProjectStatus: sidebar.setProjectStatus,
            onSelect: onSelectContainer,
            descendantCount: descendantCount,
            onDeleteContainer: onDeleteContainer
          )
        }.padding(.vertical, 12)
      }

      // Never silent (PRD §8.10): a project-status-toggle write failure that
      // can't reach the root banner (`AppModel.bannerMessage` reads only
      // `list`) surfaces here instead.
      if let errorMessage = sidebar.errorMessage {
        Text(errorMessage).font(.caption).foregroundStyle(.red).padding(.horizontal, 12).padding(
          .bottom,
          4
        )
      }

      Divider()
      SyncIndicator(list: list)
    }
  }
}

/// The prominent top-of-rail Capture affordance. Presents the DO-32
/// quick-capture sheet via ``AppModel/presentCapture()``, threaded in from the
/// one ``SidebarView`` call site so this view stays decoupled from
/// `AppModel`'s concrete type. The global (system-wide) ⌥Space summon
/// shortcut landed in DO-30 (see `AppModel.startGlobalHotKey()`); the in-app
/// ⌘N via `CommandGroup` is wired in `WhatDoApp`.
private struct CaptureButton: View {
  var onCapture: () -> Void

  var body: some View {
    Button(action: onCapture) {
      HStack {
        Image(systemName: "plus.circle.fill")
        Text("Capture")
        Spacer()
        Text("⌘N").foregroundStyle(.secondary).font(.caption.monospaced())
      }
    }.buttonStyle(.borderedProminent).controlSize(.large).padding(12)
  }
}

/// The collapsible "Views" nav group: Engage / Planning / Inbox / Review.
/// Every row routes to real content; the Review row also carries the DO-25
/// needs-review badge.
private struct ViewsSection: View {
  @Binding var selectedView: SidebarDestination
  let reviewDueCount: Int
  @State private var isExpanded = true

  var body: some View {
    DisclosureGroup(isExpanded: $isExpanded) {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(SidebarDestination.allCases) { destination in
          SidebarNavRow(
            destination: destination,
            selection: $selectedView,
            badgeCount: destination == .review ? reviewDueCount : 0
          )
        }
      }.padding(.top, 4)
    } label: {
      SectionLabel("Views")
    }.padding(.horizontal, 12)
  }
}

/// One selectable row in the Views group: the selected row gets the design's
/// tint background plus a 2pt indigo leading bar; unselected rows are plain.
private struct SidebarNavRow: View {
  let destination: SidebarDestination
  @Binding var selection: SidebarDestination

  /// An unobtrusive trailing count (DO-25's needs-review badge on the Review
  /// row). `0` renders nothing, so every other row stays badge-free.
  var badgeCount: Int = 0

  private var isSelected: Bool { selection == destination }

  var body: some View {
    Button {
      selection = destination
    } label: {
      HStack(spacing: 8) {
        Image(systemName: destination.systemImage).frame(width: 16)
        Text(destination.title)
        Spacer()
        if badgeCount > 0 {
          Text("\(badgeCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1).background(
              Color.secondary.opacity(0.15),
              in: Capsule()
            ).accessibilityLabel("\(badgeCount) due for review")
        }
      }.padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
    }.buttonStyle(.plain).background(alignment: .leading) {
      if isSelected {
        RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12))
        Rectangle().fill(Color.accentColor).frame(width: 2)
      }
    }
  }
}

/// The Areas + Projects tree. The section header carries the DO-93 "+" menu
/// ("New Area…" / "New Project…", opening ``ContainerCreateSheet`` via
/// ``AppFeature/AppModel/presentContainerCreate(_:)``); a row tap selects it,
/// driving the DO-22 inspector's container detail; project rows also carry
/// the DO-95 on-hold ⇄ active toggle via a right-click context menu
/// (duplicated, not replaced, by DO-22's inspector-side toggle — a quick
/// right-click stays faster than opening the inspector for this one gesture);
/// every row (area or project) also carries the DO-19 cascade-delete item the
/// same way.
private struct ContainerTreeSection: View {
  let rows: [ContainerTreeRow]
  let selection: ContainerNode?
  let onCreateContainer: (ContainerCreateModel.Kind) -> Void
  let onSetProjectStatus: (ProjectStatusCategory, SharedUtilities.EntityID<Project>) -> Void
  let onSelect: (ContainerNode) -> Void
  let descendantCount: (ContainerNode) -> Int
  let onDeleteContainer: (ContainerNode) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        SectionLabel("Areas & Projects")
        Spacer()
        Menu {
          Button("New Area…") { onCreateContainer(.area) }
          Button("New Project…") { onCreateContainer(.project) }
        } label: {
          Image(systemName: "plus")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(
          "New area or project"
        )
      }.padding(.horizontal, 12)

      if rows.isEmpty {
        Text("No areas or projects yet.").font(.callout).foregroundStyle(.tertiary).padding(
          .horizontal,
          12
        )
      } else {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(rows) { row in
            ContainerTreeRowView(
              row: row,
              isSelected: row.node == selection,
              onSetProjectStatus: onSetProjectStatus,
              onSelect: onSelect,
              descendantCount: { descendantCount(row.node) },
              onDeleteContainer: onDeleteContainer
            )
          }
        }
      }
    }
  }
}

private struct ContainerTreeRowView: View {
  let row: ContainerTreeRow
  let isSelected: Bool
  let onSetProjectStatus: (ProjectStatusCategory, SharedUtilities.EntityID<Project>) -> Void
  let onSelect: (ContainerNode) -> Void

  /// This row's live descendant count (DO-19), resolved lazily — only the
  /// instant this row's own confirmation dialog is actually presented, never
  /// eagerly per render. Each call rebuilds ``AppFeature/AppModel``'s whole
  /// cascade ``SharedMutations/WorldState`` snapshot and walks it (see
  /// ``AppFeature/AppModel/liveDescendantCount(of:)``'s doc), so invoking it
  /// unconditionally for every visible row on every render — as a plain
  /// `Int` computed at the `ForEach` call site once did — was a real,
  /// avoidable per-render cost with a tree of any size. The tree can hold
  /// many rows; this is the one row whose dialog is actually up.
  let descendantCount: () -> Int
  let onDeleteContainer: (ContainerNode) -> Void

  @State private var isConfirmingDelete = false

  var body: some View {
    Button {
      onSelect(row.node)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: row.kind == .area ? "hexagon" : "shippingbox").foregroundStyle(
          row.isOnHold ? .tertiary : .secondary
        ).frame(width: 16)
        Text(row.title).foregroundStyle(row.isOnHold ? .tertiary : .primary)
        Spacer()
      }.padding(.vertical, 4).padding(.leading, 12 + CGFloat(row.depth) * 14).padding(.trailing, 12)
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
      // Selection highlight mirrors `SidebarNavRow`'s tint + leading bar, so
      // the two selectable-row treatments in this rail read as one system.
      .background(alignment: .leading) {
        if isSelected {
          RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.12))
          Rectangle().fill(Color.accentColor).frame(width: 2)
        }
      }.contextMenu {
        projectStatusMenu
        Button("Delete…", systemImage: "trash", role: .destructive) { isConfirmingDelete = true }
      }.confirmationDialog(
        "Delete \u{201C}\(row.title)\u{201D}?",
        isPresented: $isConfirmingDelete,
        titleVisibility: .visible
      ) {
        Button("Delete", role: .destructive) { onDeleteContainer(row.node) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(containerDeleteWarning(title: row.title, descendantCount: descendantCount()))
      }
  }

  /// The DO-95 on-hold ⇄ active toggle, populated only for project rows —
  /// area rows fall through to an empty `@ViewBuilder` here, but the DO-19
  /// delete item above keeps the context menu non-empty for both kinds
  /// (area lifecycle status itself is out of scope; DO-22's inspector
  /// carries the Area equivalent instead — see `ContainerDetail.swift`). The
  /// single item's verb flips on `row.isOnHold` rather than always showing
  /// both, so the menu never offers the no-op of "Activate" on an
  /// already-active project.
  @ViewBuilder private var projectStatusMenu: some View {
    if row.kind == .project, let projectID = row.projectID {
      if row.isOnHold {
        Button("Activate", systemImage: "play.circle") { onSetProjectStatus(.active, projectID) }
      } else {
        Button("Put On Hold", systemImage: "pause.circle") {
          onSetProjectStatus(.onHold, projectID)
        }
      }
    }
  }
}

/// The bottom-left sync indicator: a filled dot (the design system's only
/// filled dot) plus a short status word, both driven by the single
/// ``SyncIndicatorStatus`` computed below (DO-106) so they can never disagree
/// — see that type's doc comment for the bug this replaced. Reads
/// ``ListModel/lastSyncedAt``/``ListModel/lastWriteErrorMessage`` rather than
/// ``ListModel/syncSummary`` — the summary is a *transient* banner message
/// that auto-clears a few seconds after a successful sync (and clears
/// immediately if the user dismisses the root banner), so deriving a
/// persistent indicator from it would regress to "Not yet synced" moments
/// after every real sync. `lastSyncedAt`/`lastWriteErrorMessage` are the
/// model's actual persistent status fields and never auto-clear — see
/// ``ListModel/lastWriteErrorMessage``'s doc for why "sync indicator" and
/// "sync-status field" is imprecise: that field tracks local write failures,
/// not sync failures (DO-111).
private struct SyncIndicator: View {
  var list: ListModel

  private var status: SyncIndicatorStatus {
    SyncIndicatorStatus(
      lastWriteErrorMessage: list.lastWriteErrorMessage,
      lastSyncedAt: list.lastSyncedAt
    )
  }

  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(status.dotColor).frame(width: 6, height: 6)
      Text(status.text).font(.caption).foregroundStyle(.secondary)
      Spacer()
    }.padding(12)
  }
}

/// The ALL-CAPS, faint section-label style shared by the Views and Areas +
/// Projects group headers.
private struct SectionLabel: View {
  let title: String
  init(_ title: String) { self.title = title }

  var body: some View {
    Text(title.uppercased()).font(.system(size: 11, weight: .medium)).tracking(0.4).foregroundStyle(
      .tertiary
    )
  }
}
