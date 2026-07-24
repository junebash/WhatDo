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
// DO-23 expands this into the full action inspector: the three dates
// (defer/due/planned, clearable), time-available (bucketed per T-TIME —
// see ``TimeAvailableBucket``), energy (a live ``SharedModels/EnergyOption``
// picker), and tags (a minimal chips row backed by ``TagPickerButton``,
// TagPicker.swift — full tag management is DO-20's scope, not this file's).
// Status was already a full-``ActionStatusCategory`` picker as of DO-94; DO-23
// only refactors its selection off a manual `Binding(get:set:)` (see below).
//
// Deliberately NOT named `Inspector*` — that identifier is reserved for the
// P10 urgency ledger (see InspectorView.swift's doc comment). This file
// supplies the field-grid section InspectorView hosts.

import ContainerPickerFeature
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
import UrgencyEngine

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

  /// Live (non-tombstoned) tags, in the same stable order the server
  /// materializer uses (creation time, then id) — feeds
  /// ``TagPickerButton``'s search list in the Tags section.
  @ObservationIgnored @FetchAll(TagRecord.live) public var tagRecords: [TagRecord]

  /// Live (non-tombstoned) energy options, in display order (ascending
  /// `sortIndex`) — feeds the Energy picker. May be empty until DO-114 seeds
  /// the default High/Medium/Low set, or until the user creates their own;
  /// ``ActionFieldsView`` renders an explicit empty state rather than a
  /// picker with nothing in it.
  @ObservationIgnored @FetchAll(EnergyOptionRecord.live) public var energyOptionRecords:
    [EnergyOptionRecord]

  /// Live (non-tombstoned) tag-membership rows across **every** action, not
  /// scoped to the selected one — mirroring how
  /// ``AppFeature/ContainerDetailModel``'s child counts are computed against
  /// already-fetched full arrays rather than a per-selection query, which is
  /// cheap at this dataset's size and keeps this model's fetch set static
  /// across selection changes (no re-subscribe per action). ``tagIDs(for:)``
  /// filters it down to one action's rows.
  @ObservationIgnored @FetchAll(TagMembershipRecord.live) public var tagMembershipRecords:
    [TagMembershipRecord]

  // MARK: DO-33 ledger inputs
  //
  // The same three tables (plus the selected action itself)
  // ``ListFeature/ListModel`` resolves into its own private scorer/context —
  // duplicated here, not shared, because ``ListFeature`` is out of this
  // ticket's reach and the ledger's own correctness rests on producing a
  // context/scorer *equivalent* to that one, not on sharing its code. The
  // parity is proven, not assumed: AppFeatureTests asserts ``ledger(for:)``'s
  // total against ``ListFeature/ListModel/urgency(for:)`` for the same seeded
  // world, so a future edit that lets these two constructions drift apart
  // fails a test rather than silently showing two different numbers for the
  // same action.

  /// The user-set per-priority urgency multipliers — the coefficient half of
  /// ``scorer``.
  @ObservationIgnored @FetchAll public var coefficientRecords: [CoefficientRecord]

  /// The synced term-knob half of the coefficient config (DO-43 follow-up) —
  /// the other half of ``scorer``, mirroring ``ListFeature/ListModel``'s
  /// identically-shaped property exactly (see that type's doc for why this is
  /// a reactive `@FetchAll`, not the non-reactive
  /// ``DatabaseClient/coefficientConfigSnapshot(in:)`` accessor).
  @ObservationIgnored @FetchAll(CoefficientConfigRecord.current) public
    var coefficientConfigRecords: [CoefficientConfigRecord]

  /// Live (non-tombstoned) areas — half of the ancestor-chain data
  /// ``UrgencyEngine/InheritanceTerm`` needs to walk the selected action's
  /// containment chain.
  @ObservationIgnored @FetchAll(AreaRecord.live) public var areaRecords: [AreaRecord]

  /// Live (non-tombstoned) projects — the project half of the ancestor-chain
  /// data described on ``areaRecords``.
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  /// Live (non-tombstoned) actions — ``UrgencyEngine/BlockingTerm`` resolves
  /// blocker→blocked titles (and the propagated project→descendant walk)
  /// against the full action table, same as ``ListFeature/ListModel``.
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  /// Live (non-tombstoned) blocks links — the edge set
  /// ``UrgencyEngine/BlockingTerm`` scores from.
  @ObservationIgnored @FetchAll(BlocksLinkRecord.live) public var blocksLinkRecords:
    [BlocksLinkRecord]

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine
  @ObservationIgnored @Dependency(\.date) private var date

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

  /// Force every reactive query (the picker's tree, tags, energy options, tag
  /// memberships, and — DO-33 — the coefficient/area/project tables the
  /// ledger scores against) to reload synchronously — tests / warm-up.
  public func load() async throws {
    try await picker.load()
    try await $tagRecords.load()
    try await $energyOptionRecords.load()
    try await $tagMembershipRecords.load()
    try await $coefficientRecords.load()
    try await $coefficientConfigRecords.load()
    try await $areaRecords.load()
    try await $projectRecords.load()
    try await $actionRecords.load()
    try await $blocksLinkRecords.load()
  }

  /// The distinct set of tags `actionID` currently carries — the read side of
  /// ``SharedModels/TagMembership``'s OR-set discipline: every live
  /// membership row naming `actionID`, collapsed to `tagID`s, so a concurrent
  /// double-add reads back as one membership. Mirrors
  /// ``SharedMutations/WorldState/tagIDs(for:)`` at the client's materialized
  /// (record) layer rather than the reference `WorldState` layer.
  public func tagIDs(
    for actionID: SharedUtilities.EntityID<Action>
  ) -> Set<SharedUtilities.EntityID<Tag>> {
    Set(
      tagMembershipRecords.filter { $0.actionID == actionID.rawValue }.map {
        SharedUtilities.EntityID<Tag>(rawValue: $0.tagID)
      }
    )
  }

  // MARK: Urgency ledger (DO-33)

  /// The full term-by-term urgency breakdown for `action`, at the current
  /// clock reading, scored with `action`'s real ancestor chain and the
  /// user's current coefficients — the "show its work" detail view PRD
  /// §8.3/§10 requires one tap from an engage row. `now` is read fresh on
  /// every call (never cached), matching how ``ListFeature/ListModel``
  /// recomputes urgency on every read (PRD Cornerstone 1): this is a
  /// read-only detail pane, not a live engage row, so it needs no
  /// boundary-tick machinery of its own — the view simply reads a fresh
  /// value on its next render, same as any other computed property here.
  public func ledger(for action: Action) -> UrgencyLedger {
    UrgencyLedger(context: context(for: action), now: date.now, scorer: scorer)
  }

  /// The urgency scorer built from the synced coefficient config (DO-43
  /// follow-up), each knob merged over ``UrgencyEngine``'s own default the
  /// instant the user hasn't set it — mirrors ``ListFeature/ListModel``'s
  /// identically-shaped private property exactly, so the two produce the
  /// same scorer for the same ``coefficientRecords``/``coefficientConfigRecords``.
  /// The parity test in `AppFeatureTests` (``ledgerTotalMatchesEngageRowUrgency``)
  /// is what actually proves these two hand-written constructions haven't
  /// drifted apart — see ``context(for:)``'s doc.
  private var scorer: UrgencyScorer {
    let snapshot = coefficientConfigSnapshot
    return .standard(
      priority: PriorityTerm(coefficients: priorityCoefficients),
      due: DueDateTerm(coefficient: snapshot.dueCoefficient ?? DueDateTerm.defaultCoefficient),
      planned: PlannedDateTerm(
        coefficient: snapshot.plannedCoefficient ?? PlannedDateTerm.defaultCoefficient,
        baseBoost: snapshot.plannedBaseBoost ?? PlannedDateTerm.defaultBaseBoost,
        growthPerDayReceded: snapshot.plannedGrowthPerDay
          ?? PlannedDateTerm.defaultGrowthPerDayReceded,
        cap: snapshot.plannedCap ?? PlannedDateTerm.defaultCap
      ),
      triage: TriageModifierTerm(
        coefficient: snapshot.triageModifierCoefficient ?? TriageModifierTerm.defaultCoefficient
      ),
      blocking: BlockingTerm(
        coefficient: snapshot.blockingMagnitudeCoefficient ?? BlockingTerm.defaultCoefficient
      )
    )
  }

  /// The whole synced coefficient config (DO-43), assembled fresh from
  /// ``coefficientRecords``/``coefficientConfigRecords`` on every read —
  /// mirrors ``ListFeature/ListModel``'s identically-named private property.
  private var coefficientConfigSnapshot: CoefficientConfigSnapshot {
    CoefficientConfigSnapshot(
      priorityRecords: coefficientRecords,
      configRow: coefficientConfigRecords.first
    )
  }

  private var priorityCoefficients: [Priority: Double] {
    var result = PriorityTerm.defaultCoefficients
    for record in coefficientRecords { result[record.priority] = record.value }
    return result
  }

  /// Every live area, keyed by id — the area half of the ancestor map
  /// ``context(for:)`` hands to ``UrgencyEngine/UrgencyContext``. Mirrors
  /// ``ListFeature/ListModel``'s identically-named private property.
  private var areasByID: [SharedUtilities.EntityID<Area>: Area] {
    Dictionary(
      areaRecords.lazy.map { ($0.area.id, $0.area) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// The project analogue of ``areasByID``.
  private var projectsByID: [SharedUtilities.EntityID<Project>: Project] {
    Dictionary(
      projectRecords.lazy.map { ($0.project.id, $0.project) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// Every live action keyed by id — ``UrgencyEngine/BlockingTerm``'s lookup
  /// table for blocked-entity titles and the propagated project walk.
  private var actionsByID: [SharedUtilities.EntityID<Action>: Action] {
    Dictionary(
      actionRecords.lazy.map { ($0.action.id, $0.action) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// Every live tag keyed by id — ``UrgencyEngine/TagCoefficientTerm``'s
  /// coefficient/name lookup.
  private var tagsByID: [SharedUtilities.EntityID<Tag>: Tag] {
    Dictionary(tagRecords.lazy.map { ($0.tag.id, $0.tag) }, uniquingKeysWith: { first, _ in first })
  }

  /// Wraps `action` with the resolved ancestor/blocking/tag maps so
  /// ``ledger(for:)`` scores against the same data ``ListFeature/ListModel``
  /// does for its engage-row readout — every argument here must stay in
  /// lockstep with that model's `context(for:)`, or the inspector total
  /// drifts from the engage row (the parity test in AppFeatureTests exists
  /// to catch exactly that).
  private func context(for action: Action) -> UrgencyContext {
    UrgencyContext(
      action: action,
      areasByID: areasByID,
      projectsByID: projectsByID,
      actionsByID: actionsByID,
      blocksLinks: blocksLinkRecords.map(\.link),
      tagsByID: tagsByID,
      tagMemberships: tagMembershipRecords.map(\.membership)
    )
  }

  // MARK: Field writes (each immediate, no staging)

  /// Write a new title. Blank/whitespace-only is a no-op (an action's title is
  /// required; mirrors ``ListFeature/ListModel/addAction()``); returns whether a
  /// write was attempted so the view can revert its local draft on a no-op
  /// rather than leave the field showing unsaved blank text.
  @discardableResult public func setTitle(
    _ title: String,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool {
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
    _ status: ActionStatusCategory,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.status(status)])) }

  /// Write a new parent. Called by the view's `.onChange(of: picker.selection)`,
  /// already guarded there against the action's current parent (so re-seeding
  /// and equal picks never write) and against a `nil` pick.
  @discardableResult public func setParent(
    _ parent: ActionParent,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.parent(parent)])) }

  // MARK: Dates (DO-23 — all three are independently clearable to nil)

  /// Set (or clear) an action's hard deadline.
  @discardableResult public func setDueDate(
    _ date: Date?,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.dueDate(date)])) }

  /// Set (or clear) an action's available/defer date.
  @discardableResult public func setDeferDate(
    _ date: Date?,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.deferDate(date)])) }

  /// Set (or clear) an action's soft "do this when" date.
  @discardableResult public func setPlannedDate(
    _ date: Date?,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.plannedDate(date)])) }

  // MARK: Time available (T-TIME — see TimeAvailableBucket)

  /// Set (or clear) an action's estimated effort. `bucket == nil` clears the
  /// field; otherwise writes that bucket's canonical ``TimeAvailableBucket/seconds``
  /// value — see that type's doc for why a *write* always lands on a bucket
  /// boundary even though the stored field keeps full-precision `Int` seconds.
  @discardableResult public func setTimeAvailable(
    _ bucket: TimeAvailableBucket?,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.timeAvailable(bucket?.seconds)])) }

  // MARK: Energy

  /// Set (or clear) the energy option an action is tagged with.
  @discardableResult public func setEnergy(
    _ energyID: SharedUtilities.EntityID<EnergyOption>?,
    for id: SharedUtilities.EntityID<Action>
  ) -> Bool { write(.setActionFields(id, [.energy(energyID)])) }

  // MARK: Tags (DO-23 — OR-set add/remove; see SharedModels/TagMembership)

  /// Attach an existing tag to `actionID`. Mints a fresh membership row only
  /// if this model's local projection (``tagIDs(for:)``) shows no live row
  /// for this exact pair already — the optimization
  /// ``SharedModels/TagMembership``'s doc licenses (a duplicate live row
  /// would be harmless but wasteful, not incorrect); a no-op returns `true`
  /// since the action ends up tagged either way, which is what the caller
  /// actually asked for.
  @discardableResult public func addTag(
    _ tag: Tag,
    to actionID: SharedUtilities.EntityID<Action>
  ) -> Bool {
    guard !tagIDs(for: actionID).contains(tag.id) else { return true }
    return write(.create(TagMembership(actionID: actionID, tagID: tag.id)))
  }

  /// Resolve-or-create: attach `name` as a tag, reusing a live tag whose name
  /// matches case-insensitively rather than minting a duplicate-named tag.
  /// This is the model-layer half of ``TagPickerButton``'s inline-create
  /// affordance — the view only decides *whether* to render "Create…" (a
  /// presentation nicety); this is what actually keeps the tag set
  /// duplicate-free against a race between that render and the tap (a tag
  /// with the same name created elsewhere in between). Blank/whitespace-only
  /// names are a no-op, mirroring ``setTitle(_:for:)``.
  ///
  /// Two mutations when a new tag is actually needed — create the tag, then
  /// the membership — mirroring ``commitCreateContainer(for:)``'s
  /// create-then-file shape: the first write's failure short-circuits before
  /// attempting the second.
  @discardableResult public func createAndAddTag(
    named name: String,
    for actionID: SharedUtilities.EntityID<Action>
  ) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if let existing = tagRecords.first(where: {
      $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
    }) {
      return addTag(existing.tag, to: actionID)
    }
    let tag = Tag(name: trimmed)
    guard write(.create(tag)) else { return false }
    return addTag(tag, to: actionID)
  }

  /// Detach a tag from `actionID` — the "untag" half of the OR-set discipline
  /// ``SharedModels/TagMembership`` documents: deletes **every** live
  /// membership row this model currently knows for the `(actionID, tagID)`
  /// pair, not just one, so a peer device's independently-added row can never
  /// survive a user's explicit "remove this tag" gesture. Returns `true` iff
  /// every delete it attempted succeeded (vacuously `true` when there was
  /// nothing live to remove). ``errorMessage`` is left set to the first
  /// failure encountered, not clobbered by a later row's success — `write(_:)`
  /// alone would let a trailing success null it back out even though an
  /// earlier row's delete failed.
  @discardableResult public func removeTag(
    _ tagID: SharedUtilities.EntityID<Tag>,
    from actionID: SharedUtilities.EntityID<Action>
  ) -> Bool {
    let rows = tagMembershipRecords.filter {
      $0.actionID == actionID.rawValue && $0.tagID == tagID.rawValue
    }
    var firstFailureMessage: String?
    for row in rows {
      let membershipID = SharedUtilities.EntityID<TagMembership>(rawValue: row.id)
      if !write(.deleteTagMembership(membershipID)), firstFailureMessage == nil {
        firstFailureMessage = errorMessage
      }
    }
    if let firstFailureMessage { errorMessage = firstFailureMessage }
    return firstFailureMessage == nil
  }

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

  /// A local draft rather than a `Binding(get:set:)` over `action.status`
  /// (repo standard, DO-108): seeded once at init (mirrors `titleDraft`) and
  /// committed via `.onChange`, which also re-derives the guard
  /// `Binding(get:set:)` got for free by reading `action.status` on every
  /// render — see the commit helper below for the trace.
  @State private var statusDraft: ActionStatusCategory

  // Each date is two `@State` halves (an enabled toggle + a draft value)
  // rather than one `Date?` — `DatePicker` has no optional-`Date` selection,
  // and bridging one with a synthesized `Binding<Date>` is exactly the banned
  // `Binding(get:set:)` shape. `OptionalDateField` below composes the pair.
  @State private var dueEnabled: Bool
  @State private var dueDateDraft: Date
  @State private var deferEnabled: Bool
  @State private var deferDateDraft: Date
  @State private var plannedEnabled: Bool
  @State private var plannedDateDraft: Date

  @State private var timeAvailableDraft: TimeAvailableBucket?
  @State private var energyDraft: SharedUtilities.EntityID<EnergyOption>?

  public init(action: Action, model: ActionFieldsModel) {
    self.action = action
    self.model = model
    _titleDraft = State(initialValue: action.title)
    _statusDraft = State(initialValue: action.status)
    _dueEnabled = State(initialValue: action.dueDate != nil)
    _dueDateDraft = State(initialValue: action.dueDate ?? .now)
    _deferEnabled = State(initialValue: action.deferDate != nil)
    _deferDateDraft = State(initialValue: action.deferDate ?? .now)
    _plannedEnabled = State(initialValue: action.plannedDate != nil)
    _plannedDateDraft = State(initialValue: action.plannedDate ?? .now)
    _timeAvailableDraft = State(
      initialValue: action.timeAvailable.map(TimeAvailableBucket.init(nearestTo:))
    )
    _energyDraft = State(initialValue: action.energy)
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
          model: containerCreate,
          onCommit: { model.commitCreateContainer(for: action.id) }
        )
        HStack {
          Spacer()
          Button("Cancel", role: .cancel, action: model.cancelCreateContainer).keyboardShortcut(
            .cancelAction
          )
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
          // The solid ``StatusPill`` mirrors DO-22's ``ContainerDetailView``
          // Status section: a glanceable read of the *live* status (reads
          // through `action`, never `statusDraft`, so it never shows an
          // optimistic pick that a rejection is about to revert) sitting
          // above the picker that changes it.
          StatusPill(StatusStyle(action.status), variant: .solid)
          Picker("Status", selection: $statusDraft) {
            ForEach(ActionStatusCategory.allCases, id: \.self) { status in
              Text(status.displayName).tag(status)
            }
          }.labelsHidden().pickerStyle(.inline).onChange(of: statusDraft) { _, newValue in
            commitStatus(newValue)
          }
          if action.parent == nil {
            // Precise about *which* moves need a parent first: per
            // MutationValidation.containmentReason, Triage and both terminal
            // statuses (Done/Cancelled) are exempt from the parent-required
            // check — a bare Triage capture may be completed or cancelled
            // directly (FU-01, §8.4). Only Backlog/To Do actually reject a
            // still-parentless action, so the caption must say that, not
            // "moving this out of Triage" (which would wrongly read as
            // blocking Done/Cancelled too).
            Text("Set a container below before moving this to Backlog or To Do.").font(.caption)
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

        Section("Dates") {
          OptionalDateField(label: "Defer until", enabled: $deferEnabled, date: $deferDateDraft)
            .onChange(of: deferEnabled) { _, _ in commitDeferDate() }.onChange(of: deferDateDraft) {
              _,
              _ in commitDeferDate()
            }
          OptionalDateField(label: "Due", enabled: $dueEnabled, date: $dueDateDraft).onChange(
            of: dueEnabled
          ) { _, _ in commitDueDate() }.onChange(of: dueDateDraft) { _, _ in commitDueDate() }
          OptionalDateField(label: "Planned", enabled: $plannedEnabled, date: $plannedDateDraft)
            .onChange(of: plannedEnabled) { _, _ in commitPlannedDate() }.onChange(
              of: plannedDateDraft
            ) { _, _ in commitPlannedDate() }
        }

        Section("Time Available") {
          Picker("Time Available", selection: $timeAvailableDraft) {
            Text("Not set").tag(TimeAvailableBucket?.none)
            ForEach(TimeAvailableBucket.allCases) { bucket in
              Text(bucket.label).tag(Optional(bucket))
            }
          }.labelsHidden().pickerStyle(.inline).onChange(of: timeAvailableDraft) { _, newValue in
            commitTimeAvailable(newValue)
          }
        }

        Section("Energy") {
          if model.energyOptionRecords.isEmpty {
            // DO-114 seeds the default High/Medium/Low set; until then (or
            // until the user creates their own via DO-20's future management
            // UI), there is nothing to pick — an empty Picker would silently
            // suggest energy can't be set at all rather than "not yet
            // configured."
            Text("No energy levels configured yet.").font(.caption).foregroundStyle(.secondary)
          } else {
            Picker("Energy", selection: $energyDraft) {
              Text("Not set").tag(SharedUtilities.EntityID<EnergyOption>?.none)
              ForEach(model.energyOptionRecords) { record in
                Text(record.name).tag(
                  Optional(SharedUtilities.EntityID<EnergyOption>(rawValue: record.id))
                )
              }
            }.labelsHidden().pickerStyle(.inline).onChange(of: energyDraft) { _, newValue in
              commitEnergy(newValue)
            }
          }
        }

        Section("Tags") {
          let appliedIDs = model.tagIDs(for: action.id)
          let appliedTags = model.tagRecords.map(\.tag).filter { appliedIDs.contains($0.id) }

          if appliedTags.isEmpty {
            Text("No tags yet.").font(.caption).foregroundStyle(.secondary)
          } else {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 6) {
                ForEach(appliedTags) { tag in
                  TagChip(name: tag.name) { model.removeTag(tag.id, from: action.id) }
                }
              }
            }
          }

          TagPickerButton(
            tags: model.tagRecords.map(\.tag),
            excluding: appliedIDs,
            onSelect: { model.addTag($0, to: action.id) },
            onCreate: { model.createAndAddTag(named: $0, for: action.id) }
          )
        }

        // DO-33: the urgency ledger, read-only — every term the engine
        // scored this action with, including zero-contribution ones
        // (dimmed, not hidden), summing to the same total the engage row's
        // ``DesignSystem/UrgencyScore`` shows for this action (PRD §8.3/§10,
        // Q-BREAK). A `Form` `Section`, not a separate disclosure, because
        // it's the ship-gate trust surface, not optional detail — "one tap
        // from an engage row" is satisfied by selecting the row at all
        // (which opens this pane), not by a second tap to reveal it here.
        Section("Urgency") { UrgencyLedgerView(ledger: model.ledger(for: action)) }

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

  /// Commit a status pick. Traced for the parentless-Triage reject: pick
  /// Backlog → `setStatus` rejects → `statusDraft` reverts to `.triage` →
  /// `.onChange` re-fires with `newValue == action.status` → the guard
  /// returns before writing again, so the revert itself never re-triggers a
  /// write (the same no-double-write shape `commitDueDate`/etc. below share).
  private func commitStatus(_ newValue: ActionStatusCategory) {
    guard newValue != action.status else { return }
    if !model.setStatus(newValue, for: action.id) { statusDraft = action.status }
  }

  private func commitDueDate() {
    let value: Date? = dueEnabled ? dueDateDraft : nil
    guard value != action.dueDate else { return }
    if model.setDueDate(value, for: action.id) {
      // A successful disable clears the draft too, not just the toggle — the
      // same session's later re-enable (no fresh `.id(action.id)` remount in
      // between) would otherwise silently resurrect the just-cleared date
      // rather than seed the sensible default a first-time enable gets.
      if !dueEnabled { dueDateDraft = .now }
    } else {
      dueEnabled = action.dueDate != nil
      dueDateDraft = action.dueDate ?? .now
    }
  }

  private func commitDeferDate() {
    let value: Date? = deferEnabled ? deferDateDraft : nil
    guard value != action.deferDate else { return }
    if model.setDeferDate(value, for: action.id) {
      if !deferEnabled { deferDateDraft = .now }
    } else {
      deferEnabled = action.deferDate != nil
      deferDateDraft = action.deferDate ?? .now
    }
  }

  private func commitPlannedDate() {
    let value: Date? = plannedEnabled ? plannedDateDraft : nil
    guard value != action.plannedDate else { return }
    if model.setPlannedDate(value, for: action.id) {
      if !plannedEnabled { plannedDateDraft = .now }
    } else {
      plannedEnabled = action.plannedDate != nil
      plannedDateDraft = action.plannedDate ?? .now
    }
  }

  private func commitTimeAvailable(_ newValue: TimeAvailableBucket?) {
    let currentBucket = action.timeAvailable.map(TimeAvailableBucket.init(nearestTo:))
    guard newValue != currentBucket else { return }
    if !model.setTimeAvailable(newValue, for: action.id) { timeAvailableDraft = currentBucket }
  }

  private func commitEnergy(_ newValue: SharedUtilities.EntityID<EnergyOption>?) {
    guard newValue != action.energy else { return }
    if !model.setEnergy(newValue, for: action.id) { energyDraft = action.energy }
  }
}

/// One clearable date row: a toggle that shows/hides a native `DatePicker`.
/// Both halves are plain `@State`-backed `Binding`s the caller owns — no
/// `Binding(get:set:)` bridging an optional `Date` here (repo standard,
/// DO-108); "did this actually change, and should a rejected write revert
/// it" is the caller's `.onChange` + commit-function pair, not a synthesized
/// get/set closure on this view.
private struct OptionalDateField: View {
  let label: String
  @Binding var enabled: Bool
  @Binding var date: Date

  var body: some View {
    Toggle(label, isOn: $enabled)
    if enabled { DatePicker(label, selection: $date, displayedComponents: [.date]).labelsHidden() }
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

// MARK: - Time-available bucketing (T-TIME)

/// Human-friendly buckets over ``SharedModels/Action/timeAvailable``'s
/// full-precision-seconds field — the display/edit granularity T-TIME asks
/// for (DO-23). A *pick* always writes the bucket's own canonical ``seconds``
/// value, never arbitrary precision; reading a stored value back for display
/// uses ``init(nearestTo:)``, which only decides which row renders
/// pre-selected and never itself writes anything.
///
/// Six buckets (5m/15m/30m/1h/2h/4h+) rather than a free-form duration
/// field: T-TIME asks for "human-friendly buckets," and an unbounded field
/// would just be the underlying `Int` seconds again with extra steps. `4h+`
/// is deliberately open-ended (writes a flat 4 hours) rather than growing
/// more buckets — anything past "a big chunk of a day" stops being a
/// meaningfully different *available* window for engage filtering purposes.
public enum TimeAvailableBucket: CaseIterable, Sendable, Equatable, Hashable, Identifiable {
  case fiveMinutes, fifteenMinutes, thirtyMinutes, oneHour, twoHours, fourHoursPlus

  public var id: Self { self }

  /// The canonical seconds value a pick of this bucket writes.
  public var seconds: Int {
    switch self {
    case .fiveMinutes: return 5 * 60
    case .fifteenMinutes: return 15 * 60
    case .thirtyMinutes: return 30 * 60
    case .oneHour: return 60 * 60
    case .twoHours: return 2 * 60 * 60
    case .fourHoursPlus: return 4 * 60 * 60
    }
  }

  public var label: String {
    switch self {
    case .fiveMinutes: return "5 min"
    case .fifteenMinutes: return "15 min"
    case .thirtyMinutes: return "30 min"
    case .oneHour: return "1 hr"
    case .twoHours: return "2 hr"
    case .fourHoursPlus: return "4 hr+"
    }
  }

  /// The bucket a raw seconds value displays as: an exact match on
  /// ``seconds`` when there is one (the common case — every write into this
  /// field goes through a bucket pick today, so a stored value is already
  /// exactly one bucket's `seconds`), otherwise the closest bucket by
  /// absolute difference. Exists for a value written by some future/other
  /// path (a natural-language duration parser, an import) that may not land
  /// exactly on a boundary; `fourHoursPlus` naturally wins the tiebreak for
  /// any value at or beyond it, since it is the largest finite case.
  public init(nearestTo seconds: Int) {
    if let exact = Self.allCases.first(where: { $0.seconds == seconds }) {
      self = exact
    } else {
      self =
        Self.allCases.min { abs($0.seconds - seconds) < abs($1.seconds - seconds) } ?? .fiveMinutes
    }
  }
}
