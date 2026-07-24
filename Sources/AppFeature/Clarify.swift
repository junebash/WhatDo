// Clarify.swift
//
// DO-28: the clarify session — assign a parent (graduating the item out of
// Triage, PRD §8.7) or convert it to a Project (P5 same-UUID kind change, §8.4)
// in the same flow, with DO-93 container creation reachable inline via the
// embedded ContainerCreateForm. Mirrors ContainerCreateModel's shape: minted
// fresh per presentation, SyncEngine-backed commit, errorMessage surfaced inline
// on a reject rather than thrown. Supersedes the provisional `Action?`-based
// clarify staging that AppModel.pendingClarifyAction (now removed) held.

import ContainerPickerFeature
import DatabaseClient
import Dependencies
import Foundation
import SharedModels
import SharedMutations
import SwiftUI
import SyncEngine

// MARK: - Model

@MainActor @Observable public final class ClarifyModel: Identifiable {
  /// Stable per-instance id so `.sheet(item:)` keys on it (mirrors
  /// CaptureModel/ContainerCreateModel).
  public nonisolated let id = UUID()

  /// The Triage action this session clarifies. `let` — the *target* never
  /// changes mid-session; a different target is a different session (see
  /// AppModel.beginClarify's re-entrancy guard).
  public let action: Action

  /// The embedded tree-picker — this session's whole "what container" decision.
  /// Pre-selected at the action's existing parent if it already has one (PRD
  /// §8.4 permits a Triage item to carry a parent); harmless forward-robustness,
  /// no P6 capture path produces a parented Triage action yet.
  public let picker: ContainerPickerModel

  /// Whether this session also converts `action` into a Project (§8.4). A plain
  /// Toggle, defaulting off (plain clarify is the common case). This is the ONE
  /// optional decision DO-28 offers ("optional inline fields, only parent is
  /// required") — title/status/dates are DO-94's inline fields panel, which
  /// lands next in this round and reuses this very picker for parent editing.
  public var convertToProject: Bool = false

  /// The in-progress "New Area"/"New Project" sub-session, or `nil`. DO-93's
  /// ContainerCreateModel, owned here (not by the picker module — §2), minted by
  /// beginCreateContainer(_:).
  public var containerCreate: ContainerCreateModel?

  /// The last local-write failure — surfaced inline; the sheet stays open with
  /// the picked parent intact. Mirrors every other model this round.
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init(action: Action) {
    self.action = action
    self.picker = ContainerPickerModel(selection: action.parent.map(ContainerNode.init))
  }

  /// Only a parent is required — *unless* converting, since a top-level Project
  /// is a legal entity needing no parent (Project.init defaults parent: nil).
  public var canCommit: Bool { convertToProject || picker.selection != nil }

  /// The nearest reason the picked container's contents would be hidden from
  /// engage, or `nil` if the pick and its entire ancestor chain are Active
  /// (DO-105, extended by DO-109, PRD §8.4/§8.5). Plain-filing into a
  /// non-Active parent graduates the action out of Triage — the inbox stops
  /// showing it — while the engage gate's ancestor check (§8.5: every
  /// ancestor project/area must be Active) keeps it out of engage too, so the
  /// item goes silently invisible on EVERY surface with no feedback, UNLESS
  /// one of the offenders is itself On Hold/terminal but every node ABOVE it
  /// happens to be Active — same silent-invisibility outcome either way,
  /// since one non-Active link anywhere in the chain is sufficient to hide
  /// everything below it.
  ///
  /// Delegates to ``ContainerPickerFeature/ContainerPickerModel/statusIssue(for:)``,
  /// which walks `picker`'s own live `areaRecords`/`projectRecords` — the
  /// identical data `picker.rows`' `isOnHold` flags are drawn from — rather
  /// than this model snapshotting anything at pick time. That means a freshly
  /// `commitCreateContainer()`-minted Project (which defaults to On Hold,
  /// same as `convertToProject` below) is caught the instant the picker's
  /// live query reflects it, with no special-casing of "existing vs.
  /// just-created" container, and an ancestor two or three levels up is
  /// caught exactly as reliably as the immediate parent. `nil` for `nil`
  /// selection.
  public var selectedContainerStatusIssue: ContainerStatusIssue? {
    guard let selection = picker.selection else { return nil }
    return picker.statusIssue(for: selection)
  }

  /// Force the picker's tree to reload synchronously (tests, and the host's
  /// session-start warm-up).
  public func load() async throws { try await picker.load() }

  // MARK: Inline container creation (DO-93 integration)

  /// Open the inline create sub-form for `kind`. No-op if one is already open.
  public func beginCreateContainer(_ kind: ContainerKind) {
    guard containerCreate == nil else { return }
    containerCreate = ContainerCreateModel(kind: kind == .area ? .area : .project)
  }

  /// Back out of container creation without creating anything, returning to the
  /// picker. Distinct from the sheet-level Cancel (which ends the session).
  public func cancelCreateContainer() { containerCreate = nil }

  /// Create the drafted container and, on success, SELECT it in the picker —
  /// nothing more. Filing the action into a *newly created* container is then
  /// not a special case: `commit()` reads `picker.selection` the same way
  /// whether the node pre-existed or was just minted (the picker's `@FetchAll`
  /// observes the new row the instant the local write lands). One commit path,
  /// one failure surface. On a blank title / write failure this is a no-op and
  /// `containerCreate`'s own `errorMessage` stays set for a retry.
  ///
  /// NOTE (accepted, flagged for the gate): `ContainerCreateModel.create()` is
  /// an *immediate* write, so a created container persists even if the user then
  /// cancels the whole Clarify sheet — exactly like the sidebar's "+". An empty
  /// named Area is harmless, deletable clutter, not a data-integrity problem;
  /// the alternative (a deferred "prepare-without-writing" mode on
  /// ContainerCreateModel) is machinery this low-cost recoverable edge doesn't
  /// earn.
  public func commitCreateContainer() {
    guard let containerCreate, let created = containerCreate.create() else { return }
    self.containerCreate = nil
    picker.selection = ContainerNode(created)
  }

  // MARK: Commit

  /// Write the clarify decision. Synchronous — `SyncEngine.write` is a
  /// synchronous optimistic write and a reject surfaces immediately as a thrown,
  /// locally-caught error (§1.4), not a round trip.
  ///
  /// - Plain (no convert): ONE `setActionFields` batch carrying BOTH `.parent`
  ///   and `.status(.backlog)` — parent alone does not graduate the item out of
  ///   Triage (§1.1), so both must land together. Backlog, not To Do: "file it"
  ///   and "commit to working it now" are two separate acts; To Do means
  ///   "actionable now, ready for engage" (§8.4/§8.5), a judgment clarify
  ///   shouldn't force — the user promotes later via DO-94 or Planning. This
  ///   also keeps the plain and convert branches agreeing (convert lands On
  ///   Hold, never Active, per KindConversion).
  /// - Convert: TWO writes, parent-FIRST then convert (§1.3, and design doc
  ///   §6.1 for why the reverse order has an unrecoverable retry trap). If no
  ///   parent is picked, only the convert runs.
  @discardableResult public func commit() -> Bool {
    guard canCommit else { return false }
    do {
      if convertToProject {
        if let node = picker.selection {
          // Parent-only on a Triage action: legal intermediate state (§8.4
          // tolerates a parented Triage item), and the convert below derives
          // its On Hold status from this still-Triage snapshot.
          try syncEngine.write(.setActionFields(action.id, [.parent(ActionParent(node))]))
        }
        try syncEngine.write(.convertToProject(action.id))
      } else {
        guard let node = picker.selection else { return false }
        try syncEngine.write(
          .setActionFields(action.id, [.parent(ActionParent(node)), .status(.backlog)])
        )
      }
      errorMessage = nil
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }
}

extension ContainerStatusIssue {
  /// The Clarify caption's exact wording (DO-109) — kept here rather than on
  /// ``ContainerPickerFeature/ContainerStatusIssue`` itself, mirroring
  /// `ActionStatusCategory.displayName` living in `ActionFields.swift`: the
  /// picker module owns the underlying FACT ("which node, what status"),
  /// this host owns the PHRASING of it. Names both the WHICH (kind + title)
  /// and the WHY (status word + its practical effect) — a bare "On Hold"
  /// with no ancestor named would leave the user unable to tell where to go
  /// fix it, especially for a grandparent well above what's visible in the
  /// picker's current scroll position. Terminal statuses (Done/Cancelled/
  /// Retired) drop the "until it's Active" tail: nothing reactivates a
  /// finished project by flipping a switch, so promising that would mislead.
  fileprivate var caption: String {
    let kindWord = kind == .area ? "Area" : "Project"
    let subject = "\(kindWord) '\(title)' is \(statusWord)"
    return isTerminal
      ? "\(subject) — this item won't appear in Engage."
      : "\(subject) — this item won't appear in Engage until it's Active."
  }
}

// MARK: - View

public struct ClarifyView: View {
  @Bindable var model: ClarifyModel
  var onCommit: () -> Void
  var onCancel: () -> Void

  public init(model: ClarifyModel, onCommit: @escaping () -> Void, onCancel: @escaping () -> Void) {
    self.model = model
    self.onCommit = onCommit
    self.onCancel = onCancel
  }

  public var body: some View {
    // A distinct sub-screen while creating a container, not an overlay on live
    // clarify chrome: the obvious "swap only the picker region" draft leaves the
    // Convert toggle and Cancel/Clarify footer interactive underneath, creating
    // two competing Return targets (the form's own submit vs. the footer's
    // default action) and giving the inline form no default-action Create button
    // of its own. So the whole body branches on `containerCreate`, matching how
    // ContainerCreateSheet is itself a standalone screen. The reuse here is
    // ContainerCreateForm (the chromeless content), not this file's chrome.
    if let containerCreate = model.containerCreate {
      VStack(alignment: .leading, spacing: 16) {
        Text("New \(containerCreate.kind.displayName)").font(.caption).foregroundStyle(.secondary)
        ContainerCreateForm(model: containerCreate, onCommit: model.commitCreateContainer)
        HStack {
          Spacer()
          Button("Cancel", role: .cancel, action: model.cancelCreateContainer).keyboardShortcut(
            .cancelAction
          )
          Button("Create", action: model.commitCreateContainer).keyboardShortcut(.defaultAction)
            .disabled(!containerCreate.canCreate)
        }
      }.padding(24).frame(width: 420)
    } else {
      VStack(alignment: .leading, spacing: 16) {
        Text("Clarify \u{201c}\(model.action.title)\u{201d}").font(.headline)

        ContainerTreePicker(
          model: model.picker,
          onCreateNew: model.beginCreateContainer,
          onDoubleClickCommit: { if model.canCommit { onCommit() } }
        ).frame(height: 260)

        // Non-blocking — informs, never disables Clarify/Convert (DO-105, DO-109):
        // a non-Active parent (or ancestor) is a legal, common filing target
        // (e.g. staging items under a not-yet-activated project), so this is
        // a caption, not a confirmation gate. Independent of the convert
        // caption below: the two describe different facts (the picked
        // container's ancestor chain vs. the about-to-be-converted project's
        // own status) and are equally true, and non-contradictory, when both
        // fire at once.
        if let issue = model.selectedContainerStatusIssue {
          Text(issue.caption).font(.caption).foregroundStyle(.secondary)
        }

        Toggle("Convert to Project", isOn: $model.convertToProject)
        if model.convertToProject {
          Text("Starts On Hold — activate it from the sidebar once it's ready.").font(.caption)
            .foregroundStyle(.secondary)
        }

        if let errorMessage = model.errorMessage {
          Text(errorMessage).font(.callout).foregroundStyle(.red)
        }

        HStack {
          Spacer()
          Button("Cancel", role: .cancel, action: onCancel).keyboardShortcut(.cancelAction)
          // Label tracks intent: "Convert" when converting, else "Clarify".
          Button(model.convertToProject ? "Convert" : "Clarify", action: onCommit).keyboardShortcut(
            .defaultAction
          ).disabled(!model.canCommit)
        }
      }.padding(24).frame(width: 460, height: 520)
    }
  }
}

// MARK: - Preview

#Preview("Clarify sheet") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    try? $0.defaultDatabase.write { db in
      try AreaRecord.upsert { AreaRecord(Area(title: "Health")) }.execute(db)
    }
    $0.syncEngine.write = { _ in }
  }
  ClarifyView(
    model: ClarifyModel(action: Action(title: "Book physical")),
    onCommit: {},
    onCancel: {}
  )
}
