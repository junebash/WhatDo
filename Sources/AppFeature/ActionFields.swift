// ActionFields.swift
//
// DO-94: the minimal inline fields panel — title, status, parent — for the
// currently-selected action (AppFeature.AppModel.selectedActionID). Parent
// editing reuses DO-28's ContainerTreePicker; container creation embeds its own
// DO-93 ContainerCreateModel sub-session so "file into a newly created
// container" is a single gesture. Every write goes straight through
// SyncEngine.write(_:) — synchronous, optimistic, no staging — because unlike
// CaptureModel/ClarifyModel/ContainerCreateModel there is no draft to protect:
// the panel is persistent, not modal.
//
// Deliberately NOT named `Inspector*` — that identifier is reserved for the
// P10 urgency ledger (see InspectorView.swift's doc comment). This file
// supplies the field-grid section InspectorView hosts.

import ContainerPickerFeature
import Dependencies
import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine

// MARK: - Model

/// DO-94 write intents for the selected action's title / status / parent, plus
/// the embedded DO-93 create-and-file sub-session. Deliberately holds no copy of
/// the action — ``AppFeature/AppModel/selectedAction`` (derived from
/// ``ListFeature/ListModel/actionRecords``) is the source of truth for *what* is
/// selected. One long-lived instance, unlike the fresh-per-presentation
/// `CaptureModel`/`ClarifyModel`/`ContainerCreateModel`: this model writes every
/// field immediately, so there is no draft to leak forward. Transient UI state
/// is reset per selection via ``reset(currentParent:)``.
@MainActor @Observable public final class ActionFieldsModel {
  /// The reusable DO-28 tree-picker, re-seeded to the selected action's current
  /// parent on every selection change (``reset(currentParent:)``). Its
  /// `selection` is what a pick writes.
  public let picker: ContainerPickerModel

  /// The in-progress "New Area"/"New Project" sub-session, or `nil`. DO-93's
  /// ``ContainerCreateModel`` — the begin/cancel/commit-create trio below is
  /// duplicated from ``ClarifyModel`` by deliberate choice (design doc §2.3),
  /// not extracted: the two hosts' hosting constraints differ (Clarify is a
  /// sheet and must avoid sheet-in-sheet; this panel is a pane and need not).
  /// `commitCreateContainer(for:)` differs meaningfully from
  /// ``ClarifyModel/commitCreateContainer()`` — it *also* writes the parent,
  /// because this host has no later single commit to fold that write into.
  public var containerCreate: ContainerCreateModel?

  /// The last local-write failure, surfaced inline (PRD §8.10: never silent,
  /// never thrown to the UI).
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init() { self.picker = ContainerPickerModel() }

  /// Reset transient session state for a newly-selected action: drop any
  /// in-progress create sub-session and stale error, and re-seed the picker's
  /// highlighted row to the new action's current parent. Called from
  /// ``AppFeature/AppModel/selectedActionID``'s `didSet` — the one place this
  /// invariant lives. Re-seeding here is what makes the view's write-on-pick
  /// `.onChange` a no-op on selection change (see ``ActionFieldsView``'s guard).
  public func reset(currentParent: ActionParent?) {
    containerCreate = nil
    errorMessage = nil
    picker.selection = currentParent.map(ContainerNode.init)
  }

  /// Force the picker's tree to reload synchronously (tests / warm-up).
  public func load() async throws { try await picker.load() }

  // MARK: Field writes (each immediate, no staging)

  /// Write a new title. Blank/whitespace-only is a no-op (an action's title is
  /// required; mirrors ``ListFeature/ListModel/addAction()``); returns whether a
  /// write was attempted so the view can revert its local draft on a no-op
  /// rather than leave the field showing unsaved blank text.
  @discardableResult public func setTitle(_ title: String, for id: SharedUtilities.EntityID<Action>)
    -> Bool
  {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    return write(.setActionFields(id, [.title(trimmed)]))
  }

  /// Write a new status. No client-side pre-guard for the §8.1 parent-required
  /// invariant — the mutation/validation layer is the single source of truth;
  /// this surfaces whatever it decides via ``errorMessage``, exactly as every
  /// other write in the app does ("features just surface rejections"). The
  /// view's ``ActionFieldsView`` shows a parentless-caption nudge so a
  /// foreseeable rejection (moving a still-parentless Triage action to
  /// Backlog/To Do) reads as guidance, not a surprise.
  @discardableResult public func setStatus(
    _ status: ActionStatusCategory, for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.status(status)])) }

  /// Write a new parent. Called by the view's `.onChange(of: picker.selection)`,
  /// already guarded there against the action's current parent (so re-seeding
  /// and equal picks never write) and against a `nil` pick.
  @discardableResult public func setParent(
    _ parent: ActionParent, for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.parent(parent)])) }

  // MARK: Inline container creation (DO-93 — duplicated from ClarifyModel)

  /// Open the inline create sub-form for `kind`. No-op if one is already open.
  public func beginCreateContainer(_ kind: ContainerKind) {
    guard containerCreate == nil else { return }
    containerCreate = ContainerCreateModel(kind: kind == .area ? .area : .project)
  }

  /// Back out of container creation, returning to the picker.
  public func cancelCreateContainer() { containerCreate = nil }

  /// Create the drafted container, select it in the picker, and **write it as
  /// the action's parent in the same gesture** — explicitly, not left to the
  /// view's `.onChange`.
  ///
  /// The explicit write is required, not redundant. ``ActionFieldsView``
  /// branches its *whole* content on `containerCreate`: while the create form is
  /// up the fields form (which carries `.onChange(of: picker.selection)`) is
  /// unmounted. The moment this method nils `containerCreate`, the fields form
  /// re-mounts fresh and establishes its `onChange` baseline at the value
  /// already present (the node we just selected) — SwiftUI does not fire
  /// `onChange` retroactively for a change that predates the mount. So relying
  /// on the picker's `.onChange` (as ``ClarifyModel/commitCreateContainer()``
  /// correctly does for *its* host, which has no such branch swap) would
  /// silently drop the parent write here. The explicit `setParent` makes
  /// create-then-file correct independent of view lifecycle, and — because the
  /// re-mounted `onChange` will not fire for the already-current node — there is
  /// no double write.
  public func commitCreateContainer(for id: SharedUtilities.EntityID<Action>) {
    guard let containerCreate, let created = containerCreate.create() else { return }
    self.containerCreate = nil
    picker.selection = ContainerNode(created)
    _ = setParent(created, for: id)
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

/// The inline fields panel's editable content: title, status, parent, for one
/// selected ``SharedModels/Action``. Hosted in ``InspectorView``'s `.inspector()`
/// pane, not a sheet — every field writes as it changes, and there is nothing to
/// Cancel or discard.
public struct ActionFieldsView: View {
  let action: Action
  @Bindable var model: ActionFieldsModel

  @State private var titleDraft: String
  @FocusState private var titleFocused: Bool

  public init(action: Action, model: ActionFieldsModel) {
    self.action = action
    self.model = model
    _titleDraft = State(initialValue: action.title)
  }

  public var body: some View {
    // Whole-content branch (design doc §2.3): the create form replaces the
    // fields form, so the fields form's picker `.onChange` re-baselines on
    // return — matching ClarifyView's shipped structure and making
    // commitCreateContainer's single explicit parent write the only write.
    if let containerCreate = model.containerCreate {
      VStack(alignment: .leading, spacing: 16) {
        Text("New \(containerCreate.kind.displayName)").font(.caption).foregroundStyle(.secondary)
        ContainerCreateForm(
          model: containerCreate, onCommit: { model.commitCreateContainer(for: action.id) })
        HStack {
          Spacer()
          Button("Cancel", role: .cancel, action: model.cancelCreateContainer).keyboardShortcut(
            .cancelAction)
          Button("Create") { model.commitCreateContainer(for: action.id) }.keyboardShortcut(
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
          Picker(
            "Status",
            selection: Binding(get: { action.status }, set: { model.setStatus($0, for: action.id) })
          ) {
            ForEach(ActionStatusCategory.allCases, id: \.self) { status in
              Text(status.displayName).tag(status)
            }
          }.labelsHidden().pickerStyle(.inline)
          if action.parent == nil {
            Text("Set a container below before moving this out of Triage.").font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        Section("Parent") {
          ContainerTreePicker(model: model.picker, onCreateNew: model.beginCreateContainer).frame(
            minHeight: 200
          ).onChange(of: model.picker.selection) { _, newValue in
            // Load-bearing guards: skip the write when the pick equals the
            // action's current parent (fires on every reset-reseed and on a
            // no-op re-pick) or is nil (the picker's cleared state). Only a
            // genuine new pick writes.
            guard let node = newValue else { return }
            let picked = ActionParent(node)
            guard picked != action.parent else { return }
            model.setParent(picked, for: action.id)
          }
        }

        if let errorMessage = model.errorMessage {
          Section { Text(errorMessage).font(.callout).foregroundStyle(.red) }
        }
      }.formStyle(.grouped)
    }
  }

  /// Commit the typed title; on a blank no-op revert the draft to the action's
  /// real title rather than leave the field showing text that never saved.
  private func commitTitle() {
    if !model.setTitle(titleDraft, for: action.id) { titleDraft = action.title }
  }
}

extension ActionStatusCategory {
  /// Sentence-case display name — `.rawValue.capitalized` mangles `.toDo` into
  /// "Todo". Kept local to this view (presentation, not domain; `SharedModels`
  /// also ships to the server).
  fileprivate var displayName: String {
    switch self {
    case .triage: return "Triage"
    case .backlog: return "Backlog"
    case .toDo: return "To Do"
    case .done: return "Done"
    case .cancelled: return "Cancelled"
    }
  }
}
