// ContainerDetail.swift
//
// DO-22: the inspector's container surface — rename, reparent, and the
// verified-wired Active ⇄ On Hold toggle for a selected Area or Project, plus
// the read-only browsing facts (status, parent, child counts) the ticket asks
// for. Mirrors ActionFields.swift's shape deliberately: a long-lived
// `@Observable` model (one instance for the app's lifetime, reset per
// selection via `reset(for:)`, matching `ActionFieldsModel.reset(currentParent:)`)
// hosting a chromeless field-grid `View`, both driven by
// `AppFeature/AppModel/selectedContainerNode`, the sidebar-selection analogue
// of `AppModel/selectedActionID`.
//
// Parent editing reuses DO-28/DO-94's `ContainerPickerFeature` tree-picker,
// exactly as `ActionFieldsModel` does — including its own embedded DO-93
// create-and-file sub-session — with one addition: an Area's `parent` is
// type-enforced to another Area (PRD §8.1), so the picker seeds
// `kindFilter: .area` for an Area target, hiding every project row (and the
// "New Project…" menu item) rather than offering a pick the domain would only
// reject a moment later.
//
// Status is deliberately NOT a free-ranging picker over every
// `ProjectStatusCategory`/`AreaStatusCategory` case. `SharedMutations.
// MutationValidation` imposes no transition-legality rule at all for
// containers (unlike actions' §8.4 parent-required check) — it happily
// applies a `projectStatus`/`areaStatus` write to any value. Exposing the
// full enum here would therefore not be "surfacing a rejection" (the brief's
// license for reparenting); it would silently *invent* a lifecycle model (any
// state reachable from any state) that is DO-40's job to design, not this
// ticket's. So this file wires exactly the one gesture already shipped and
// exercised (DO-95's Project On Hold ⇄ Active toggle, `SidebarModel.
// setProjectStatus`) plus its verified-symmetric Area equivalent — `AreaField.
// status`/`applyAreaField` are fully wired end-to-end (client fold, server
// fold, `WorldState`'s reference fold), so the *mechanism* is exactly as
// proven as the Project one, even though no gesture reached it before now.
// Terminal states (Done/Cancelled/Retired) get a read-only note pointing at
// DO-40 instead of a button.
//
// DO-19 adds this surface's other write affordance: cascade delete. The
// mutation-minting itself is NOT wired into `ContainerDetailModel` — see
// `ContainerDetailView.onDelete`'s doc — because it needs the full
// containment graph plus every reference table, which only
// `AppFeature/AppModel` (via `ListFeature/ListModel`'s own already-fetched
// tables) has on hand without adding fetches this per-selection model has no
// other reason to own. This file's job is only the confirmation UX: the
// destructive button, the count-naming dialog (`containerDeleteWarning`,
// shared verbatim with the sidebar row's identical affordance), and handing
// the confirmed intent back up via `onDelete`.

import ContainerPickerFeature
import Dependencies
import DesignSystem
import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine

// MARK: - Target

/// The entity DO-22's inspector detail pane is showing: exactly one of the two
/// container kinds. A wrapper enum, not a shared protocol — `Project` and
/// `Area` diverge in their status/parent payload types (``ProjectStatusCategory``
/// vs ``AreaStatusCategory``, ``ProjectParent`` vs a bare `EntityID<Area>?`), so a
/// `switch` here is what lets every derived fact below stay fully typed with no
/// casting, mirroring ``SharedMutations/FieldChange/Routed``'s routing-by-kind
/// shape one layer up.
public enum ContainerDetailTarget: Equatable, Sendable {
  case project(Project)
  case area(Area)

  /// This target's identity in the containment graph — the row's ``node`` a
  /// tap-to-select set, round-tripped back for the write paths below.
  public var node: ContainerNode {
    switch self {
    case .project(let project): return .project(project.id)
    case .area(let area): return .area(area.id)
    }
  }

  public var title: String {
    switch self {
    case .project(let project): return project.title
    case .area(let area): return area.title
    }
  }

  /// The presentation-layer status this target renders as a ``StatusPill``.
  public var statusStyle: StatusStyle {
    switch self {
    case .project(let project): return StatusStyle(project.status)
    case .area(let area): return StatusStyle(area.status)
    }
  }

  /// The container this target sits under, if any — `nil` means top-level.
  public var parentNode: ContainerNode? {
    switch self {
    case .project(let project): return project.parent.map(ContainerNode.init)
    case .area(let area): return area.parent.map { .area($0) }
    }
  }

  /// The container's current review cadence (PRD §8.8, DO-27) — read-only
  /// here; ``ReviewFeature/ReviewConfigView`` (via the Review destination) is
  /// where it's actually set.
  public var reviewFrequency: ReviewFrequency? {
    switch self {
    case .project(let project): return project.reviewFrequency
    case .area(let area): return area.reviewFrequency
    }
  }
}

/// The direct-child counts DO-22's browsing requirement asks for: how many
/// live sub-areas, sub-projects, and actions are filed directly under a
/// container. Computed by ``AppFeature/AppModel/selectedContainerChildCounts``
/// from data ``AppFeature/SidebarModel``/``ListFeature/ListModel`` already
/// fetch for other reasons (the tree, the engage list) — deliberately NOT a
/// query ``AppFeature/SidebarModel`` itself exposes per-row: that model's own
/// doc explicitly declines to carry counts on every tree row (a real count
/// there would pull in action-level data with no other reason to be fetched
/// there). The *selected* row is a different surface with a genuine reason: an
/// inspector showing one container at a time, where the cost of computing one
/// container's counts against already-materialized arrays is negligible.
public struct ContainerChildCounts: Equatable, Sendable {
  public var areas: Int
  public var projects: Int
  public var actions: Int

  public init(areas: Int, projects: Int, actions: Int) {
    self.areas = areas
    self.projects = projects
    self.actions = actions
  }
}

/// The DO-19 cascade-delete confirmation copy, shared verbatim by the
/// inspector's delete button (``ContainerDetailView``) and the sidebar row's
/// context-menu delete (`SidebarView.swift`) so the two entry points into the
/// identical ``AppFeature/AppModel/deleteContainer(_:)`` operation can never
/// phrase its consequences differently. States the ticket's own worked
/// example ("This deletes X and its N descendants") — singular/plural and a
/// zero-descendant leaf case handled inline rather than left for each call
/// site to reinvent.
func containerDeleteWarning(title: String, descendantCount: Int) -> String {
  switch descendantCount {
  case 0: return "This deletes \u{201C}\(title)\u{201D}. This can't be undone."
  case 1: return "This deletes \u{201C}\(title)\u{201D} and its 1 descendant. This can't be undone."
  default:
    return
      "This deletes \u{201C}\(title)\u{201D} and its \(descendantCount) descendants. This can't be undone."
  }
}

// MARK: - Model

/// DO-22 write intents for the selected container's title / On Hold ⇄ Active
/// status / parent, plus the embedded DO-93 create-and-file sub-session — the
/// container analogue of ``AppFeature/ActionFieldsModel``. One long-lived
/// instance for the app's lifetime (see that type's doc for why): every field
/// writes immediately, so there is no draft to leak between selections: only
/// the picker's seed and any stale error/sub-session need resetting, via
/// ``reset(for:)``.
@MainActor @Observable public final class ContainerDetailModel {
  /// The reparent picker, re-seeded to the selected container's current
  /// parent — and, for an Area target, filtered to areas-only — on every
  /// selection change.
  public let picker: ContainerPickerModel

  /// The in-progress "New Area"/"New Project" sub-session, or `nil` — DO-93's
  /// ``ContainerCreateModel``, duplicated from ``ActionFieldsModel``/
  /// ``ClarifyModel`` by the same deliberate choice those two make (design doc
  /// §2.3): each host's hosting constraints differ enough that extracting a
  /// shared trio would buy an abstraction, not a simplification.
  public var containerCreate: ContainerCreateModel?

  /// The last local-write failure, surfaced inline (PRD §8.10: never silent,
  /// never thrown to the UI) — covers a rename, a status toggle, or a reparent
  /// (including a §8.1/§8.10 cycle reject, which the caller shows via this
  /// same field rather than a bespoke path).
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init() { self.picker = ContainerPickerModel() }

  /// Reset transient session state for a newly-selected container (or a
  /// deselect, `target == nil`): drop any in-progress create sub-session and
  /// stale error, and re-seed the picker's selection/kind-filter to the new
  /// target. Called from ``AppFeature/AppModel/selectedContainerNode``'s
  /// `didSet` — the one place this invariant lives, mirroring
  /// ``ActionFieldsModel/reset(currentParent:)``.
  public func reset(for target: ContainerDetailTarget?) {
    containerCreate = nil
    errorMessage = nil
    switch target {
    case .project(let project):
      picker.kindFilter = nil
      picker.selection = project.parent.map(ContainerNode.init)
    case .area(let area):
      // Areas nest only under areas (PRD §8.1) — filtering the picker's own
      // tree is what keeps an always-illegal pick unrepresentable in the UI,
      // rather than offered and then rejected.
      picker.kindFilter = .area
      picker.selection = area.parent.map { .area($0) }
    case nil:
      picker.kindFilter = nil
      picker.selection = nil
    }
  }

  /// Force the picker's tree to reload synchronously (tests / warm-up).
  public func load() async throws { try await picker.load() }

  // MARK: Field writes (each immediate, no staging)

  /// Write a new title. Blank/whitespace-only is a no-op (mirrors
  /// ``ActionFieldsModel/setTitle(_:for:)``); returns whether a write was
  /// attempted so the view can revert its local draft on a no-op.
  @discardableResult public func setTitle(
    _ title: String,
    for target: ContainerDetailTarget
  ) -> Bool {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    switch target {
    case .project(let project):
      return write(.setProjectFields(project.id, [.projectTitle(trimmed)]))
    case .area(let area): return write(.setAreaFields(area.id, [.areaTitle(trimmed)]))
    }
  }

  /// The DO-95 gesture, now also reachable from the inspector: flip a
  /// project's status between On Hold and Active. See the file header for why
  /// this is the one project transition wired here.
  @discardableResult public func setProjectStatus(
    _ status: ProjectStatusCategory,
    for id: SharedUtilities.EntityID<Project>
  ) -> Bool { write(.setProjectFields(id, [.projectStatus(status)])) }

  /// The Area equivalent of ``setProjectStatus(_:for:)`` — symmetric because
  /// `AreaField.status` is exactly as fully wired (client/server fold) as the
  /// Project field is; see the file header.
  @discardableResult public func setAreaStatus(
    _ status: AreaStatusCategory,
    for id: SharedUtilities.EntityID<Area>
  ) -> Bool { write(.setAreaFields(id, [.areaStatus(status)])) }

  /// Reparent `target` to `node`. No client-side pre-guard for the §8.1/§8.10
  /// cycle invariant — the mutation/validation layer is the single source of
  /// truth (the identical rule the client optimistic write and the server
  /// reconcile both run); this surfaces whatever it decides via
  /// ``errorMessage``, exactly like every other rejection in the app.
  @discardableResult public func setParent(
    _ node: ContainerNode,
    for target: ContainerDetailTarget
  ) -> Bool {
    switch target {
    case .project(let project):
      let parent: ProjectParent
      switch node {
      case .project(let id): parent = .project(id)
      case .area(let id): parent = .area(id)
      }
      return write(.setProjectFields(project.id, [.projectParent(parent)]))
    case .area(let area):
      // Defensive, not reachable through the UI: `picker.kindFilter = .area`
      // (set in `reset(for:)`) excludes every project row for an Area target,
      // so `node` can only ever be `.area` here in practice.
      guard case .area(let id) = node else { return false }
      return write(.setAreaFields(area.id, [.areaParent(id)]))
    }
  }

  /// Clear `target`'s parent, moving it to the top level — legal for both
  /// Projects and Areas (unlike an Action, neither requires a parent; PRD
  /// §8.1). The picker itself never offers "no selection" as a pick (a `nil`
  /// is its own before-any-pick sentinel — see ``ContainerDetailView``'s
  /// `.onChange` guard), so this is a dedicated affordance rather than a
  /// pickable row.
  @discardableResult public func clearParent(for target: ContainerDetailTarget) -> Bool {
    switch target {
    case .project(let project): return write(.setProjectFields(project.id, [.projectParent(nil)]))
    case .area(let area): return write(.setAreaFields(area.id, [.areaParent(nil)]))
    }
  }

  // MARK: Inline container creation (DO-93 — duplicated from ActionFieldsModel)

  /// Open the inline create sub-form for `kind`. No-op if one is already open.
  public func beginCreateContainer(_ kind: ContainerKind) {
    guard containerCreate == nil else { return }
    containerCreate = ContainerCreateModel(kind: kind == .area ? .area : .project)
  }

  /// Back out of container creation, returning to the picker.
  public func cancelCreateContainer() { containerCreate = nil }

  /// Create the drafted container, select it in the picker, and write it as
  /// `target`'s new parent in the same gesture — see
  /// ``ActionFieldsModel/commitCreateContainer(for:)`` for why the explicit
  /// write (rather than relying on the view's `.onChange`) is required, not
  /// redundant: the identical whole-content branch-swap applies here.
  public func commitCreateContainer(for target: ContainerDetailTarget) {
    guard let containerCreate, let created = containerCreate.create() else { return }
    self.containerCreate = nil
    let node = ContainerNode(created)
    picker.selection = node
    _ = setParent(node, for: target)
  }

  @discardableResult private func write(_ mutation: Mutation) -> Bool {
    do {
      try syncEngine.write(mutation)
      errorMessage = nil
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }
}

// MARK: - View

/// The inspector's container-detail content: title, status, parent, and child
/// counts for one selected ``ContainerDetailTarget``. Hosted in
/// ``InspectorView``'s `.inspector()` pane exactly like ``ActionFieldsView`` —
/// every field writes as it changes, nothing to Cancel or discard.
public struct ContainerDetailView: View {
  let container: ContainerDetailTarget
  let childCounts: ContainerChildCounts

  /// ``container``'s live descendant count (DO-19), resolved lazily against
  /// ``AppFeature/AppModel/liveDescendantCount(of:)`` — only the instant the
  /// confirmation dialog below is actually presented, never eagerly on every
  /// render (that closure rebuilds the whole cascade `WorldState` snapshot
  /// and walks it; see that method's doc), even though only one
  /// ``ContainerDetailView`` is ever on screen at a time.
  let descendantCount: () -> Int

  @Bindable var model: ContainerDetailModel

  /// The DO-19 cascade-delete intent, fired once ``isConfirmingDelete``'s
  /// dialog is accepted. Not routed through ``ContainerDetailModel`` itself:
  /// unlike every other write here, the delete needs the whole containment
  /// graph (every live action/project/area, plus reference tables), which
  /// this per-selection field model has no other reason to fetch — see
  /// ``AppFeature/AppModel/deleteContainer(_:)``'s doc for why the
  /// composition root, not this model, owns that snapshot.
  let onDelete: () -> Void

  @State private var titleDraft: String
  @FocusState private var titleFocused: Bool
  @State private var isConfirmingDelete = false

  public init(
    container: ContainerDetailTarget,
    childCounts: ContainerChildCounts,
    descendantCount: @escaping () -> Int,
    model: ContainerDetailModel,
    onDelete: @escaping () -> Void
  ) {
    self.container = container
    self.childCounts = childCounts
    self.descendantCount = descendantCount
    self.model = model
    self.onDelete = onDelete
    _titleDraft = State(initialValue: container.title)
  }

  public var body: some View {
    // Whole-content branch (mirrors ActionFieldsView): the create form
    // replaces the fields form so the fields form's picker `.onChange`
    // re-baselines on return.
    if let containerCreate = model.containerCreate {
      VStack(alignment: .leading, spacing: 16) {
        Text("New \(containerCreate.kind.displayName)").font(.caption).foregroundStyle(.secondary)
        ContainerCreateForm(
          model: containerCreate,
          onCommit: { model.commitCreateContainer(for: container) }
        )
        HStack {
          Spacer()
          Button("Cancel", role: .cancel, action: model.cancelCreateContainer).keyboardShortcut(
            .cancelAction
          )
          Button("Create") { model.commitCreateContainer(for: container) }.keyboardShortcut(
            .defaultAction
          ).disabled(!containerCreate.canCreate)
        }
      }.padding()
    } else {
      Form {
        Section("Title") {
          TextField("Title", text: $titleDraft).focused($titleFocused).onSubmit(commitTitle)
            .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
        }

        Section("Status") {
          HStack {
            StatusPill(container.statusStyle, variant: .solid)
            Spacer()
            statusToggle
          }
          if let statusNote { Text(statusNote).font(.caption).foregroundStyle(.secondary) }
        }

        Section("Parent") {
          Text(parentCaption).font(.callout).foregroundStyle(.secondary)
          ContainerTreePicker(model: model.picker, onCreateNew: model.beginCreateContainer).frame(
            minHeight: 160
          ).onChange(of: model.picker.selection) { _, newValue in
            // Load-bearing guards, mirroring ActionFieldsView's parent
            // `.onChange`: skip on the reset-reseed no-op re-pick, and on the
            // picker's own "no pick yet" `nil` sentinel.
            guard let node = newValue, node != container.parentNode else { return }
            model.setParent(node, for: container)
          }
          if container.parentNode != nil {
            Button("Move to Top Level") { model.clearParent(for: container) }
          }
        }

        Section("Contents") {
          switch container {
          case .area:
            LabeledContent("Sub-areas", value: "\(childCounts.areas)")
            LabeledContent("Projects", value: "\(childCounts.projects)")
          case .project: LabeledContent("Sub-projects", value: "\(childCounts.projects)")
          }
          LabeledContent("Actions", value: "\(childCounts.actions)")
        }

        // DO-27 seam: review checklist/frequency *editing* is explicitly
        // excluded from DO-22 — ``ReviewFeature/ReviewConfigView`` (reached
        // via the Review destination) is the live editor for both, and stays
        // the one place that writes them, so this inspector doesn't grow a
        // second editor for the same fields. This section shows the current
        // cadence read-only and points at where to change it.
        Section("Review") {
          LabeledContent("Frequency", value: container.reviewFrequency?.displayName ?? "No reviews")
          Text("Set the cadence and checklist from the Review destination in the sidebar.").font(
            .caption
          ).foregroundStyle(.secondary)
        }

        // DO-19: cascade delete (PRD §8.10, "cascade is the only delete") —
        // deliberately no terminal-status gate; see
        // `AppFeature/AppModel/deleteContainer(_:)`'s doc for why deleting
        // diverges from the resolve-first rule every terminal *transition*
        // enforces elsewhere in this file.
        Section {
          Button("Delete \(kindLabel)", systemImage: "trash", role: .destructive) {
            isConfirmingDelete = true
          }
        }.confirmationDialog(
          "Delete \u{201C}\(container.title)\u{201D}?",
          isPresented: $isConfirmingDelete,
          titleVisibility: .visible
        ) {
          Button("Delete", role: .destructive, action: onDelete)
          Button("Cancel", role: .cancel) {}
        } message: {
          Text(containerDeleteWarning(title: container.title, descendantCount: descendantCount()))
        }

        if let errorMessage = model.errorMessage {
          Section { Text(errorMessage).font(.callout).foregroundStyle(.red) }
        }
      }.formStyle(.grouped)
    }
  }

  /// "Project"/"Area" — the delete button's noun, and the only place this
  /// view needs the kind spelled out as a word rather than switched on.
  private var kindLabel: String {
    switch container {
    case .project: return "Project"
    case .area: return "Area"
    }
  }

  /// Commit the typed title; on a blank no-op revert the draft to the
  /// container's real title rather than leave the field showing unsaved text.
  private func commitTitle() {
    if !model.setTitle(titleDraft, for: container) { titleDraft = container.title }
  }

  /// The DO-95/DO-22 On Hold ⇄ Active toggle — present only when the
  /// container is currently in one of those two states. A terminal state
  /// (Project Done/Cancelled, Area Retired) shows no button at all: this file
  /// wires no gesture that would move a container *out* of a terminal state,
  /// or between the terminal states themselves (see the file header) — that
  /// lifecycle design belongs to DO-40.
  @ViewBuilder private var statusToggle: some View {
    switch container {
    case .project(let project):
      switch project.status {
      case .onHold:
        Button("Activate", systemImage: "play.circle") {
          model.setProjectStatus(.active, for: project.id)
        }
      case .active:
        Button("Put On Hold", systemImage: "pause.circle") {
          model.setProjectStatus(.onHold, for: project.id)
        }
      case .done, .cancelled: EmptyView()
      }
    case .area(let area):
      switch area.status {
      case .onHold:
        Button("Activate", systemImage: "play.circle") {
          model.setAreaStatus(.active, for: area.id)
        }
      case .active:
        Button("Put On Hold", systemImage: "pause.circle") {
          model.setAreaStatus(.onHold, for: area.id)
        }
      case .retired: EmptyView()
      }
    }
  }

  /// The caption explaining why no toggle is showing for a terminal-status
  /// container — `nil` (no caption) for On Hold/Active, where the button
  /// above is self-explanatory.
  private var statusNote: String? {
    switch container {
    case .project(let project):
      switch project.status {
      case .done, .cancelled:
        return "Reopening a finished or cancelled project isn't wired here yet — see DO-40."
      case .active, .onHold: return nil
      }
    case .area(let area):
      switch area.status {
      case .retired: return "Retiring/reactivating a retired area isn't wired here yet — see DO-40."
      case .active, .onHold: return nil
      }
    }
  }

  /// "Filed under X" / "Top-level" caption above the reparent picker — reads
  /// the title back off the picker's own already-fetched rows (keyed by
  /// ``SharedMutations/ContainerNode``) rather than threading a second lookup
  /// through, since every legal parent for `container` is, by construction, a
  /// row the (possibly area-filtered) picker already lists.
  private var parentCaption: String {
    guard let parentNode = container.parentNode else { return "Top-level — no parent container." }
    let parentTitle = model.picker.rows.first { $0.node == parentNode }?.title ?? "…"
    return "Filed under \(parentTitle)."
  }
}
