// TagManagement.swift
//
// DO-20: the tag-vocabulary management surface (PRD §8.2) — everything
// `TagPickerButton` (TagPicker.swift, DO-23) deliberately declines to be.
// That file's header is explicit about the split: the picker only attaches
// an *existing* tag (or inline-creates one) to whatever it's editing; full
// management — list every live tag with its usage and per-tag urgency
// coefficient, rename, delete — is this file's job. Mirrors
// `ContainerDetail.swift`/`ActionFields.swift`'s shape deliberately: one
// long-lived `@Observable` model, immediate (no-draft) writes straight
// through `SyncEngine.write(_:)`, live `@FetchAll` queries feeding a thin
// view.
//
// Reachable from the sidebar's Views group as `SidebarDestination/tags`, a
// full content-column swap — not a pane inside `InspectorView`. Two other
// concurrent tickets touch that inspector (a Ledger pane, DO-33) and its
// hosted panels (ActionFields.swift); riding the sidebar's existing
// "selectedView swaps the content region" mechanism instead of adding a
// third inspector case keeps this ticket file-disjoint from both.
//
// ## Deliberate deviation: `createTag`'s discipline, not `TagPickerButton`'s
// component
//
// TagPicker.swift's header names this ticket directly, expecting it to reuse
// `TagPickerButton` "as-is for its own 'add a tag' affordance." This file
// reuses that discipline (`createTag(named:)`'s case-insensitive
// resolve-or-create) but NOT the component, because `TagPickerButton` is
// built for a different job than this one: it is an *attach-to-entity*
// combobox — a popover that lists every candidate tag so a caller can pick
// one to attach, with `onSelect` as its primary affordance and inline-create
// as the fallback for a miss. This surface has no entity to attach a tag
// *to* — it manages the vocabulary itself — so `onSelect`'s reason to exist
// evaporates and the popover would just be a redundant second listing of the
// same rows this view already renders inline, editable, one below the
// other. A plain create row (name field + Add) is what is left once the
// attach-specific half of `TagPickerButton` is subtracted.
//
// ## Delete semantics (DO-113, decided)
//
// Deleting a tag mints the `SharedMutations/ReferenceCascade` batch: every
// live `TagMembership` row naming it is tombstoned first, then the tag
// itself. The bare-delete fold deliberately stays narrow (a delete mutation
// tombstones only its own row — see `WorldState.applyDelete`); reference
// cleanup is the *minting* side's job, and this model is that minting side
// for tags. The delete-confirmation copy below states the cascade plainly.

import DatabaseClient
import Dependencies
import DesignSystem
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine
import Tagged

// MARK: - Row projection

/// One row of the tag list: a live tag's display facts, recomputed fresh
/// from the model's fetched arrays on every read rather than cached —
/// mirrors `ContainerTreeRow`'s "can never drift out of sync with a
/// pull/rollback" rationale (SidebarModel.swift).
public struct TagManagementRow: Identifiable, Equatable, Sendable {
  public var id: SharedUtilities.EntityID<Tag> { tag.id }

  public let tag: Tag

  /// The number of distinct LIVE actions currently carrying this tag —
  /// collapsed from live `TagMembership` rows by `actionID` the same way
  /// `WorldState.tagIDs(for:)`/`ActionFieldsModel.tagIDs(for:)` collapse
  /// theirs, so a concurrent double-tag (two devices independently tagging
  /// the same action+tag pair while offline) counts as one use, not two.
  public let usageCount: Int
}

// MARK: - Model

/// DO-20 write intents for the tag vocabulary: create (resolve-or-create,
/// never duplicate), rename, delete, and per-tag coefficient — the
/// management analogue of `ActionFieldsModel`'s tag ops. One long-lived
/// instance for the app's lifetime (no per-selection reset like
/// `ActionFieldsModel`/`ContainerDetailModel` need: this surface has no
/// single "current selection," every row is independently live-edited).
@MainActor @Observable public final class TagManagementModel {
  /// Live (non-tombstoned) tags, in the same stable order the server
  /// materializer uses (creation time, then id) — mirrors
  /// `ActionFieldsModel/tagRecords`.
  @ObservationIgnored @FetchAll(TagRecord.live) public var tagRecords: [TagRecord]

  /// Live (non-tombstoned) tag-membership rows across every action —
  /// `rows`'s source for ``TagManagementRow/usageCount``, filtered against
  /// ``actionRecords`` before collapsing (see `rows`'s comment): a
  /// membership row survives an action delete untouched (only the
  /// `ActionRecord` itself is tombstoned — see this file's header), so this
  /// query alone cannot tell a still-tagged live action from a tagged,
  /// now-deleted one.
  @ObservationIgnored @FetchAll(TagMembershipRecord.live) public var tagMembershipRecords:
    [TagMembershipRecord]

  /// Live (non-tombstoned) actions — the join `rows` needs to exclude
  /// memberships whose action was deleted out from under them. Mirrors
  /// `ActionFieldsModel/actionRecords`.
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  /// The last local-write failure, surfaced inline (PRD §8.10: never silent,
  /// never thrown to the UI).
  public var errorMessage: String?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine

  public init() {}

  /// Force every reactive query to reload synchronously — tests / warm-up,
  /// mirrors `ActionFieldsModel/load()`.
  public func load() async throws {
    try await $tagRecords.load()
    try await $tagMembershipRecords.load()
    try await $actionRecords.load()
  }

  /// The full tag list, one row per live tag, in ``tagRecords``' order.
  public var rows: [TagManagementRow] {
    // Computed once per `rows` evaluation, not once per tag, since every
    // tag's filter reuses the identical live-action set.
    let liveActionIDs = Set(actionRecords.map(\.id))
    return tagRecords.map { record in
      let actionIDs = Set(
        tagMembershipRecords.filter { $0.tagID == record.id && liveActionIDs.contains($0.actionID) }
          .map(\.actionID)
      )
      return TagManagementRow(tag: record.tag, usageCount: actionIDs.count)
    }
  }

  // MARK: Create (resolve-or-create — never mint a duplicate name)

  /// Create a tag named `name`, reusing a live tag whose name matches
  /// case-insensitively rather than minting a duplicate — the identical
  /// discipline `TagPickerButton`'s inline-create leans on
  /// (`ActionFieldsModel/createAndAddTag(named:for:)`), applied here because
  /// this surface is this app's *other* place a tag name gets typed in.
  /// Blank/whitespace-only is a no-op, mirroring every other title-like
  /// field in this app. Resolving to an existing tag returns `true`: the
  /// caller's desired end state (a live tag named `name` exists) already
  /// holds, so this is not a failure — no mutation is the correct outcome,
  /// not a fallback for one.
  @discardableResult public func createTag(named name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    guard
      !tagRecords.contains(where: {
        $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
      })
    else {
      errorMessage = nil
      return true
    }
    return write(.create(Tag(name: trimmed)))
  }

  // MARK: Rename

  /// Write a new name for `tagID`. Blank/whitespace-only is a no-op,
  /// mirroring `ContainerDetailModel/setTitle(_:for:)`. Deliberately does
  /// NOT re-run the create path's case-insensitive uniqueness check — the
  /// brief's "never mint duplicates" discipline is scoped to *creation*
  /// (where the alternative is silently minting a second tag with the same
  /// name), not renaming (where every other title-like field in this app —
  /// Project/Area titles — already permits same-name siblings with no
  /// invented uniqueness rule; inventing one for tags alone here would be a
  /// bespoke constraint no other entity in the app enforces).
  @discardableResult public func rename(
    _ tagID: SharedUtilities.EntityID<Tag>,
    to name: String
  ) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    return write(.setTagFields(tagID, [.tagName(trimmed)]))
  }

  // MARK: Coefficient

  /// Write a new per-tag urgency coefficient — an optimistic `setFields`
  /// write like every other field in this app; no client-side range clamp,
  /// since neither `SharedModels/Tag` nor `SharedMutations/MutationValidation`
  /// imposes one (a tag's coefficient, like a Project/Area's, is a signed
  /// multiplier — negative de-emphasizes, per PRD §8.3's worked examples).
  @discardableResult public func setCoefficient(
    _ tagID: SharedUtilities.EntityID<Tag>,
    to value: Double
  ) -> Bool { write(.setTagFields(tagID, [.tagCoefficient(value)])) }

  // MARK: Delete

  /// Delete `tagID` with DO-113 reference cleanup: every live membership row
  /// naming it is tombstoned first, then the tag itself — the
  /// ``SharedMutations/ReferenceCascade`` batch, minted against a throwaway
  /// ``SharedMutations/WorldState`` holding just the membership table this
  /// model already fetches. Writes go through the same optimistic per-mutation
  /// path as everything else; a failure mid-batch stops and surfaces (the
  /// remaining rows simply stay live, retryable).
  @discardableResult public func delete(_ tagID: SharedUtilities.EntityID<Tag>) -> Bool {
    var state = WorldState()
    state.tagMemberships = Dictionary(
      tagMembershipRecords.lazy.map { ($0.membership.id, $0.membership) },
      uniquingKeysWith: { first, _ in first }
    )
    for mutation in ReferenceCascade.mutations(deletingTag: tagID, in: state) {
      guard write(mutation) else { return false }
    }
    return true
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

/// The Tags content-column surface: a create-row, then one editable row per
/// live tag (name, usage count, coefficient, delete). Every field writes as
/// it changes — nothing to Cancel or discard, exactly like
/// `ContainerDetailView`/`ActionFieldsView`.
public struct TagManagementView: View {
  var model: TagManagementModel

  @State private var newTagName = ""
  @FocusState private var newTagFieldFocused: Bool

  public init(model: TagManagementModel) { self.model = model }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      if model.rows.isEmpty {
        ContentUnavailableView(
          "No tags yet",
          systemImage: "tag",
          description: Text("Create a tag above to start weighting actions by context.")
        ).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(model.rows) { row in TagManagementRowView(row: row, model: model) }.listStyle(.inset)
      }
      if let errorMessage = model.errorMessage {
        Text(errorMessage).font(.callout).foregroundStyle(.red).padding(DesignTokens.Spacing.space3)
      }
    }.navigationTitle("Tags")
  }

  private var header: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      TextField("New tag name", text: $newTagName).textFieldStyle(.roundedBorder).focused(
        $newTagFieldFocused
      ).onSubmit(createTag)
      Button("Add", action: createTag).disabled(
        newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      )
    }.padding(DesignTokens.Spacing.space4)
  }

  /// Create the drafted tag and clear the field on success; a blank/no-op
  /// submit (empty field, or `Add` disabled) leaves the field untouched
  /// rather than clearing text the write never consumed.
  private func createTag() {
    guard model.createTag(named: newTagName) else { return }
    newTagName = ""
  }
}

/// One row: an inline-editable name, the live usage count, an inline
/// coefficient editor (text field + stepper), and a delete affordance gated
/// behind a confirmation dialog that states the file header's DO-113 truth.
private struct TagManagementRowView: View {
  let row: TagManagementRow
  let model: TagManagementModel

  @State private var nameDraft: String
  @State private var coefficientDraft: Double
  @FocusState private var nameFocused: Bool
  @FocusState private var coefficientFocused: Bool
  @State private var isConfirmingDelete = false

  /// The per-tag coefficient's step size — 0.5, matching the PRD §8.3 worked
  /// examples' granularity (e.g. "+3.0" for @errands). No stored token for
  /// this today; it is this view's own presentation choice, not a domain
  /// constant.
  private static let coefficientStep = 0.5

  init(row: TagManagementRow, model: TagManagementModel) {
    self.row = row
    self.model = model
    _nameDraft = State(initialValue: row.tag.name)
    _coefficientDraft = State(initialValue: row.tag.coefficient)
  }

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space3) {
      TextField("Name", text: $nameDraft).textFieldStyle(.plain).focused($nameFocused).onSubmit(
        commitName
      ).onChange(of: nameFocused) { _, focused in if !focused { commitName() } }

      Spacer(minLength: DesignTokens.Spacing.space2)

      Text("\(row.usageCount) use\(row.usageCount == 1 ? "" : "s")").font(.caption).foregroundStyle(
        .secondary
      ).frame(minWidth: 56, alignment: .trailing)

      HStack(spacing: DesignTokens.Spacing.space1) {
        TextField(
          "Coefficient",
          value: $coefficientDraft,
          format: .number.precision(.fractionLength(0...2))
        ).textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 52).focused(
          $coefficientFocused
        ).onSubmit(commitCoefficientDraft).onChange(of: coefficientFocused) { _, focused in
          if !focused { commitCoefficientDraft() }
        }
        // Value-less initializer: a stepper tap should step the value the
        // adjacent text field is CURRENTLY SHOWING (the conventional
        // stepper/field pairing), and write immediately — each tap is its
        // own discrete, atomic gesture, exactly like the DO-95/DO-22 On Hold
        // ⇄ Active toggle buttons. Deltas are computed off `coefficientDraft`,
        // not `row.tag.coefficient`: the latter only refreshes once
        // `@FetchAll`'s reactive query re-delivers the write this same tap
        // just made, which is asynchronous, so two rapid taps would both
        // read the same stale base and the second would overwrite the first
        // instead of accumulating. `coefficientDraft` is updated locally,
        // synchronously, on every tap (see `adjustCoefficient(by:)`), so it
        // never lags behind the user's own gestures.
        Stepper(
          "Coefficient stepper",
          onIncrement: { adjustCoefficient(by: Self.coefficientStep) },
          onDecrement: { adjustCoefficient(by: -Self.coefficientStep) }
        ).labelsHidden()
      }

      Button(role: .destructive) {
        isConfirmingDelete = true
      } label: {
        Image(systemName: "trash")
      }.buttonStyle(.plain).help("Delete \(row.tag.name)").confirmationDialog(
        "Delete \u{201C}\(row.tag.name)\u{201D}?",
        isPresented: $isConfirmingDelete,
        titleVisibility: .visible
      ) {
        Button("Delete", role: .destructive) { model.delete(row.tag.id) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(deleteWarning)
      }
    }.padding(.vertical, DesignTokens.Spacing.space1)
  }

  /// States the DO-113 decision: deleting a tag untags every action carrying
  /// it (``SharedMutations/ReferenceCascade`` tombstones the membership rows
  /// ahead of the tag itself).
  private var deleteWarning: String {
    guard row.usageCount > 0 else { return "This can't be undone." }
    let actionWord = row.usageCount == 1 ? "action" : "actions"
    return
      "This tag is on \(row.usageCount) \(actionWord); deleting it will untag them. This can't be undone."
  }

  private func commitName() {
    guard nameDraft != row.tag.name else { return }
    if !model.rename(row.tag.id, to: nameDraft) { nameDraft = row.tag.name }
  }

  private func commitCoefficientDraft() {
    guard coefficientDraft != row.tag.coefficient else { return }
    if !model.setCoefficient(row.tag.id, to: coefficientDraft) {
      coefficientDraft = row.tag.coefficient
    }
  }

  /// The stepper's write path — always computed off ``coefficientDraft``,
  /// never off ``row``'s (possibly still-stale) coefficient; see the
  /// stepper's inline comment above for why that matters for rapid taps. On
  /// a write failure the draft reverts to ``row``'s real value rather than
  /// keeping the un-persisted attempt on screen, mirroring
  /// `ContainerDetailView.commitTitle()`'s identical revert-on-failure
  /// convention; the failure itself still surfaces via
  /// ``TagManagementModel/errorMessage``.
  private func adjustCoefficient(by delta: Double) {
    let newValue = coefficientDraft + delta
    if model.setCoefficient(row.tag.id, to: newValue) {
      coefficientDraft = newValue
    } else {
      coefficientDraft = row.tag.coefficient
    }
  }
}

// MARK: - Previews

#Preview("Tag management — populated") {
  let _ = prepareDependencies { try? $0.bootstrapDatabase() }

  TagManagementView(model: TagManagementModel()).frame(width: 520, height: 420)
}

#Preview("Tag management — empty") {
  let _ = prepareDependencies { try? $0.bootstrapDatabase() }

  TagManagementView(model: TagManagementModel()).frame(width: 520, height: 420)
}
