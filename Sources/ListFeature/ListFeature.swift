// ListFeature
//
// The Engage surface (PRD §8.11, DO-37/DO-107): a preset pill bar + config-
// panel host region above an urgency-sorted `List`. The active preset's
// ``ViewSpec/ViewSpec`` drives the list (DO-37), and the loop is observable
// from the top: a locally-minted action shows up immediately; a user-set
// coefficient reorders the list; switching a pill re-evaluates it; and
// "Sync now" drives the ``SyncEngine`` round-trip.
//
// ``ListModel`` is an `@Observable` model that reads the materialized store
// reactively (`@FetchAll` over ``DatabaseClient``'s ``ActionRecord`` /
// ``CoefficientRecord`` / ``ProjectRecord`` / ``AreaRecord`` /
// ``BlocksLinkRecord`` tables) and routes every write through the
// ``SyncEngine`` as an optimistic mutation. Ranking is delegated to the pure
// ``UrgencyEngine``, recomputed from the fetched inputs plus `now` — never a
// stored order (PRD Cornerstone 1).  Everything is resolved via
// `swift-dependencies`, so the same model runs live, in tests, and in
// previews.
//
// DO-41/DO-42 (superseding DO-95's narrower on-hold-project-only gate) route
// engage visibility entirely through ``UrgencyEngine/EngageVisibility`` /
// ``UrgencyEngine/Availability`` — pure, non-synced predicates recomputed
// every read, never reconciled by sync (PRD §8.5). ``ListModel`` only
// resolves the ancestor/blocking maps those predicates need and passes them
// through; it owns no gating logic of its own (DO-112 was exactly a bug in a
// gate that lived here instead of in the shared predicate).
//
// DO-45's ``UrgencyEngine/InheritanceTerm`` is wired end-to-end here too: the
// same resolved `areasByID`/`projectsByID` maps feed both the availability
// gate and every score, so a container's specific-node urgency coefficient
// actually reorders the engage list rather than only ever scoring 0 outside
// unit tests. DO-47's ``UrgencyEngine/TagCoefficientTerm`` (resolved
// `tagsByID`/tag memberships) and DO-46's ``UrgencyEngine/BlockingTerm``
// (the same `blocksLinkRecords` the availability gate already reads, plus
// `actionsByID`) are wired the identical way — one `context(for:)` builder
// feeding every scoring/gating call site, never a second, divergent
// resolution of the same synced inputs.
//
// The DO-43 follow-up wires the rest of the synced coefficient config — the
// due/planned/triage/blocking term knobs, not only per-priority — into
// ``scorer``: each is read reactively off ``coefficientConfigRecords`` and
// merged over ``UrgencyEngine``'s own default, so a knob tuned on another
// device actually reorders this list, the same way a priority coefficient
// already does.
//
// DO-98 adopts exactly one ``DesignSystem`` component here — ``ActionRow``'s
// urgency readout is a real ``UrgencyScore`` rather than a plain `Text` — as
// this ticket's required "at least one real surface," kept deliberately
// narrow so DO-107's later full rebuild has a clean surface to work from
// rather than a partially-restyled one.
//
// A defer date crossing `now` is a *time-tick*, not a data change — nothing
// else in the app would otherwise drive a fresh render when that happens.
// ``ListModel/rearmBoundaryTick(after:)`` closes that gap: it schedules a
// single sleep timed to the next live defer-date boundary and bumps an
// Observation-tracked token when it fires, so an already-rendered engage list
// picks up a newly-available deferred action on its own (PRD §8.5's
// "invalidated on input-change or time-tick").

import ApiClient
import DatabaseClient
import Dependencies
import DesignSystem
import Foundation
import SQLiteData
import SharedAPI
import SharedModels
import SharedMutations
import SharedUtilities
import SwiftUI
import SyncEngine
import UrgencyEngine
import ViewSpec

// MARK: - Model

/// The observable model behind the engage list. Holds the text-field draft and
/// the last sync summary as observed state; reads actions and coefficients
/// reactively from the local store; and exposes add / set-priority / complete /
/// set-coefficient / sync intents that all go through the ``SyncEngine``.
@MainActor @Observable public final class ListModel {
  /// Live (non-tombstoned) actions, observed reactively from the local store.
  /// `@ObservationIgnored` because the `@FetchAll` wrapper drives its own
  /// observation; the `@Observable` macro must not also wrap the stored value.
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  /// The user-set per-priority urgency multipliers, observed reactively.
  @ObservationIgnored @FetchAll public var coefficientRecords: [CoefficientRecord]

  /// The synced term-knob half of the coefficient config (DO-43 follow-up) —
  /// due/planned/triage/blocking overrides, observed reactively via the same
  /// `@FetchAll` mechanism as ``coefficientRecords`` so a peer device tuning a
  /// knob (a pulled ``DatabaseClient/CoefficientConfigRecord`` row change)
  /// reactively recomputes ``scorer``/``engageActions``, exactly like a
  /// priority-coefficient edit already does. Zero or one rows — the singleton
  /// query ``DatabaseClient/CoefficientConfigRecord/current``, never a plain
  /// `database.read` (that would not observe).
  @ObservationIgnored @FetchAll(CoefficientConfigRecord.current) public
    var coefficientConfigRecords: [CoefficientConfigRecord]

  /// Live (non-tombstoned) projects, observed reactively — half of the
  /// ancestor-chain data ``UrgencyEngine/Availability``'s "every ancestor
  /// project/area Active" gate and ``UrgencyEngine/InheritanceTerm``'s
  /// coefficient walk both need (the other half is ``areaRecords``).
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  /// Live (non-tombstoned) areas, observed reactively — the area half of the
  /// ancestor-chain data described on ``projectRecords``. Added by DO-41/42:
  /// the gate they replace (DO-95's `isEngageEligible`) never resolved areas
  /// at all, which is exactly how DO-112's bug (an Active project under a
  /// non-Active area still showing in engage) went unnoticed — the walk
  /// stopped the instant it reached an area instead of checking it.
  @ObservationIgnored @FetchAll(AreaRecord.live) public var areaRecords: [AreaRecord]

  /// Live (non-tombstoned) blocks links, observed reactively — DO-42's "not
  /// blocked" input (``UrgencyEngine/Availability`` consumes the incoming
  /// direction, i.e. what blocks each action) and DO-46's "what does this
  /// entity block" input (``UrgencyEngine/BlockingTerm`` consumes the
  /// outgoing direction, over the identical rows).
  @ObservationIgnored @FetchAll(BlocksLinkRecord.live) public var blocksLinkRecords:
    [BlocksLinkRecord]

  /// Live (non-tombstoned) relates-to links — fetched solely so
  /// ``delete(_:)``'s DO-113 ``SharedMutations/ReferenceCascade`` batch can
  /// tombstone the ones naming the deleted action (nothing scores or renders
  /// them here).
  @ObservationIgnored @FetchAll(RelatesToLinkRecord.live) public var relatesToLinkRecords:
    [RelatesToLinkRecord]

  /// Live (non-tombstoned) tags, observed reactively — DO-47's per-tag
  /// coefficient source (``UrgencyEngine/TagCoefficientTerm``).
  @ObservationIgnored @FetchAll(TagRecord.live) public var tagRecords: [TagRecord]

  /// Live (non-tombstoned) tag memberships, observed reactively — the other
  /// half of DO-47's input: which of ``tagRecords`` each action actually
  /// carries (see ``TagMembership``'s doc for why this is a link table, not
  /// a field on ``ActionRecord``).
  @ObservationIgnored @FetchAll(TagMembershipRecord.live) public var tagMembershipRecords:
    [TagMembershipRecord]

  /// The synced presets (DO-35), observed reactively in display order
  /// (`PresetRecord.live` already sorts by `sortIndex` then `id`). These back
  /// both the engage header's pill bar (DO-37) and ``activeView`` — a preset
  /// created/renamed/reordered on a peer device reactively re-renders the bar
  /// and, if it is the active one, re-evaluates the list. Today is seeded
  /// (DO-114) at a well-known id, so this is never empty in a bootstrapped
  /// store; the ``activeView`` fallback still tolerates an empty set for the
  /// pre-seed instant.
  @ObservationIgnored @FetchAll(PresetRecord.live) public var presetRecords: [PresetRecord]

  /// The preset the user tapped in the pill bar, or `nil` for "the default."
  /// A stored *id* rather than a resolved ``ViewSpec/Preset`` so a live edit
  /// to that preset (rename, condition change synced from a peer) flows
  /// through ``activePreset`` on the next read instead of pinning a stale
  /// copy; `nil` resolves to Today (see ``resolvedActivePresetID``) so a fresh
  /// launch opens on the seeded default with no explicit selection.
  public var activePresetID: SharedUtilities.EntityID<Preset>?

  /// The add-task text field's current contents.
  public var newActionTitle: String = ""

  /// A short, non-blocking summary of the last ``syncNow()`` pass (PRD §8.10:
  /// rejects are surfaced, never silent), or `nil` before the first sync.
  public var syncSummary: String?

  /// The last *local database write* failure, if any, surfaced
  /// non-blockingly — set by ``write(_:)`` when ``syncEngine``'s optimistic
  /// apply throws (a local validation/DB error), and cleared on the next
  /// successful write. Never set by ``syncNow()``: a transport/server sync
  /// failure is a fundamentally different condition (the write already
  /// landed locally) and is surfaced exclusively through the transient
  /// ``syncSummary`` banner, classified per DO-119.
  ///
  /// **DO-111 — do not read this as sync status.** It was originally named
  /// `lastErrorMessage` and the DO-106 sidebar indicator labeled any
  /// non-nil value "Sync error," which was actively misleading: a local
  /// disk-full or constraint-violation failure would show as a transport
  /// problem. The name and ``AppFeature/SidebarModel/SyncIndicatorStatus``'s
  /// `.writeError` case (née `.error`) now say what actually failed.
  public var lastWriteErrorMessage: String?

  /// The time of the last ``syncNow()`` pass that completed without a
  /// transport error (a server-side rejection still counts as "completed" —
  /// only a thrown error leaves this untouched). Unlike ``syncSummary``, this
  /// never auto-clears, so it is the field a *persistent* sync-status
  /// indicator (as opposed to a transient banner) should read.
  public private(set) var lastSyncedAt: Date?

  /// How the last surfaced ``syncNow()`` *failure* was classified (DO-119), or
  /// `nil` once a clean sync clears it. The engage list auto-syncs 2s after
  /// every write and on activate, so an unreachable server would otherwise
  /// re-pop a "Sync failed" banner on every launch and every edit. This field
  /// is the non-respawn guard: ``surface(_:message:autoDismiss:)`` refuses to
  /// re-show a failure whose class already matches this, and only a clean sync
  /// (never a user dismiss) resets it — so dismissing an offline notice does
  /// not re-open the door to it popping straight back.
  private var surfacedFailure: SyncFailureClass?

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine
  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored @Dependency(\.continuousClock) private var clock

  /// The in-flight debounced auto-sync, if any. Each local write cancels and
  /// reschedules it, so a burst of rapid edits coalesces into a single sync
  /// pass rather than one round-trip per keystroke. `internal` (not `private`)
  /// only so tests can await the scheduled pass deterministically.
  @ObservationIgnored var pendingAutoSync: Task<Void, Never>?

  /// How long to wait after the last local write before auto-syncing. Long
  /// enough that rapid edits coalesce, short enough to feel automatic.
  private static let autoSyncDebounce: Duration = .seconds(2)

  /// The in-flight success-banner auto-dismiss, if any. A *success* summary
  /// fades on its own after ``successBannerDuration``; error / rollback
  /// summaries have no such task and linger until the user dismisses them
  /// (PRD §8.10: a reject is surfaced, never silently dropped).
  @ObservationIgnored var pendingSummaryDismiss: Task<Void, Never>?

  /// How long a success summary stays up before fading on its own — long
  /// enough to read, short enough not to nag.
  private static let successBannerDuration: Duration = .seconds(4)

  /// Read (never meaningfully) only so ``engageActions`` registers it as an
  /// Observation dependency, then written by ``rearmBoundaryTick(after:)``
  /// the instant a defer-date boundary passes. That mutation is the entire
  /// mechanism: it turns "wall-clock time crossed a threshold" into an
  /// ordinary Observation invalidation, the same kind a local write already
  /// drives, so a view that's already rendered ``engageActions`` gets told to
  /// re-read it with no data change at all — see the type's module doc and
  /// ``rearmBoundaryTick(after:)`` for why this exists (DO-42 review: defer
  /// gates engage *membership* now, but nothing was driving that gate purely
  /// from time passing).
  private var boundaryTickToken = 0

  /// The defer-date boundary ``pendingBoundaryTick`` is currently sleeping
  /// toward, or `nil` if no live action has a future defer date. Lets
  /// ``rearmBoundaryTick(after:)`` tell "the earliest boundary hasn't moved"
  /// apart from "reschedule" without inspecting the (possibly still-asleep)
  /// task itself.
  @ObservationIgnored private var scheduledBoundary: Date?

  /// The in-flight sleep toward the next defer-date boundary, if any.
  /// `internal` (not `private`), like ``pendingAutoSync``, only so tests can
  /// await it deterministically.
  @ObservationIgnored var pendingBoundaryTick: Task<Void, Never>?

  public init() {}

  // MARK: Derived state

  /// The engage list: ``activeView`` (the active preset's ``ViewSpec/ViewSpec``,
  /// Today by default) evaluated over every live action, recomputed fresh
  /// from `now`, the current coefficients, and the current ancestor/blocking
  /// data on every read — nothing here is a stored order or a cached gate
  /// (PRD Cornerstone 1, §8.5).
  ///
  /// **DO-37 — one owner for inbox admission.** Evaluation goes through
  /// ``ViewSpec/evaluate(view:candidates:scores:now:visibility:)``, not a
  /// hand-rolled filter/sort. The engage-visibility gate
  /// (``UrgencyEngine/EngageVisibility``, DO-41/42/112) is passed as the
  /// `visibility` closure with **no** Triage escape (`includeInbox: false`):
  /// `evaluate` itself re-admits Triage items via `activeView.includeInbox`,
  /// so admission has exactly one owner (the evaluator), not two. Today's
  /// `includeInbox` is `true`, so Triage captures still enter the base pool —
  /// but they must now also satisfy Today's filter (planned ≤ today ∪ due ≤
  /// today ∪ top-urgency N). With fewer than N candidates every item is
  /// "top urgency," so a small inbox still shows in full; past N, a low-
  /// urgency Triage item drops from the *default Today view* (the Inbox
  /// surface, which is Triage-scoped, still shows it). That is the intended
  /// "Today = focus" behavior, a deliberate shift from the old "all Triage
  /// always shows in the one list that existed" — flagged for June.
  ///
  /// **Deterministic ordering.** Candidates are pre-sorted by `id` before
  /// `evaluate`, because `evaluate`'s sort is *stable* over candidate order
  /// (it carries no id tie-break of its own) and `topUrgency` rank resolution
  /// likewise breaks score ties by pool order. Pre-sorting by `id` reproduces
  /// the exact id-ascending tie-break the pre-ViewSpec `sortedByUrgency` gave,
  /// so equal-score ordering stays deterministic and unchanged.
  ///
  /// Scores are computed here (this model owns ``scorer``/``context(for:)``);
  /// `evaluate` is score-agnostic by design. Each score uses the action's
  /// real ancestor chain so DO-45's ``UrgencyEngine/InheritanceTerm`` (and
  /// DO-46/47's terms) contribute live, exactly as before.
  public var engageActions: [Action] {
    // Read, not written: registers `boundaryTickToken` as an Observation
    // dependency of this property so a future bump (see
    // `rearmBoundaryTick(after:)`) invalidates a view that already rendered
    // this list — see the property's doc comment.
    _ = boundaryTickToken
    let now = date.now
    rearmBoundaryTick(after: now)

    // Resolve every keyed map (ancestors/blocking/tags) exactly once, then
    // build one ``UrgencyContext`` per action from them — scoring, the
    // visibility gate, and the candidate's own fields then all read the
    // identical resolved data without re-deriving those dictionaries per call
    // site. Carrying the context alongside its candidate avoids the three
    // separate `context(for:)` rebuilds an earlier version did per action.
    let liveBlocksLinks = blocksLinkRecords.map(\.link)
    let areasByID = self.areasByID
    let projectsByID = self.projectsByID
    let actionsByID = self.actionsByID
    let tagsByID = self.tagsByID
    let tagMemberships = tagMembershipRecords.map(\.membership)
    let membershipsByAction = self.tagMembershipsByAction

    let scored = actionRecords.map {
      record -> (candidate: EngageCandidate, context: UrgencyContext) in
      let context = UrgencyContext(
        action: record.action,
        areasByID: areasByID,
        projectsByID: projectsByID,
        actionsByID: actionsByID,
        blocksLinks: liveBlocksLinks,
        tagsByID: tagsByID,
        tagMemberships: tagMemberships
      )
      let available = UrgencyEngine.Availability.isAvailable(
        for: context,
        now: now,
        actionsByID: actionsByID,
        blocksLinks: liveBlocksLinks
      )
      let candidate = EngageCandidate(
        action: record.action,
        tagIDs: membershipsByAction[record.action.id] ?? [],
        availability: EngageCandidate.availability(
          for: record.action,
          isAvailable: available,
          now: now
        )
      )
      return (candidate, context)
    }.sorted { $0.candidate.id < $1.candidate.id }

    let scores = Dictionary(
      scored.map { ($0.candidate.id, scorer.score(for: $0.context, now: now)) },
      uniquingKeysWith: { first, _ in first }
    )

    // The engage-visibility gate, with NO Triage escape: `evaluate` owns
    // inbox admission via `activeView.includeInbox` (see the doc comment).
    // Precomputed into an id set so the `@Sendable` visibility closure
    // captures a value, never `self` (a `@MainActor` reference).
    let visibleIDs = Set(
      scored.lazy.filter {
        EngageVisibility.isVisible(
          for: $0.context,
          now: now,
          includeInbox: false,
          actionsByID: actionsByID,
          blocksLinks: liveBlocksLinks
        )
      }.map(\.candidate.id)
    )

    let result = evaluate(
      view: activeView,
      candidates: scored.map(\.candidate),
      scores: scores,
      now: now,
      visibility: { candidate, _ in visibleIDs.contains(candidate.id) }
    )
    // Dedupe by id: `.tag` grouping emits a candidate once per tag it
    // carries, and this flat consumer feeds a SwiftUI `ForEach` keyed by
    // `Action.id` — duplicate ids there drop/glitch rows and desync the
    // delete-by-index mapping. First appearance wins. (Rendering the grouped
    // structure itself is the DO-99 engage UI's job, not this flat list's.)
    var seen = Set<SharedUtilities.EntityID<Action>>()
    return result.flattened.compactMap { seen.insert($0.action.id).inserted ? $0.action : nil }
  }

  // MARK: Presets & active View (DO-37)

  /// The presets shown in the header pill bar, in display order — the domain
  /// projection of ``presetRecords``.
  public var presets: [Preset] { presetRecords.map(\.preset) }

  /// The id treated as active for pill highlighting and ``activeView``:
  /// ``activePresetID`` when it names a live preset, else Today's seeded id if
  /// present, else `nil` — which drives ``activeView`` to the shipped
  /// ``ViewSpec/ViewSpec/today`` built-in. Deliberately NOT "else the first
  /// preset": which row sorts first depends on whatever presets have synced in
  /// at that instant (a fresh device mid-pull can hold another device's
  /// presets before Today's seed arrives), so that fallback made the engage
  /// list's contents timing-dependent on foreign data. The built-in is the
  /// stable, predictable default; user presets remain one explicit pill-tap
  /// away. Keeping the stored selection and this resolution separate means a
  /// stale/tombstoned selected id degrades gracefully instead of blanking the
  /// list.
  public var resolvedActivePresetID: SharedUtilities.EntityID<Preset>? {
    if let activePresetID, presetRecords.contains(where: { $0.id == activePresetID.rawValue }) {
      return activePresetID
    }
    if presetRecords.contains(where: { $0.id == Preset.todayID.rawValue }) { return Preset.todayID }
    return nil
  }

  /// The ``ViewSpec/ViewSpec`` currently driving ``engageActions``: the
  /// resolved active preset's view, falling back to the built-in
  /// ``ViewSpec/ViewSpec/today`` whenever no preset is explicitly selected and
  /// the seeded Today row is absent (pre-seed instant, or a store where it was
  /// deleted) — see ``resolvedActivePresetID`` for why the fallback is the
  /// built-in rather than an arbitrary first preset.
  public var activeView: ViewSpec {
    guard let id = resolvedActivePresetID,
      let record = presetRecords.first(where: { $0.id == id.rawValue })
    else { return .today }
    return record.view
  }

  /// Switch the engage list to `id`'s View — the pill-bar tap intent.
  public func selectPreset(_ id: SharedUtilities.EntityID<Preset>) { activePresetID = id }

  /// This action's total urgency at `now`, scored with `action`'s resolved
  /// ancestor chain (``context(for:)``) so DO-45's
  /// ``UrgencyEngine/InheritanceTerm`` contributes here exactly as it does in
  /// ``engageActions``'s sort — the number shown next to each row. Before
  /// this ticket, ``ListModel`` never resolved ancestor maps at all, so this
  /// call site (and ``engageActions``'s) always scored `InheritanceTerm` at
  /// its empty-map default of zero: a correct term with no live consumer.
  public func urgency(for action: Action) -> Double {
    scorer.score(for: context(for: action), now: date.now)
  }

  /// The coefficient the user has set for `priority`, or the engine default if
  /// none has been set yet.
  public func coefficient(for priority: Priority) -> Double { priorityCoefficients[priority] ?? 0 }

  /// The urgency scorer built from the synced coefficient config (DO-43
  /// follow-up), each knob merged over ``UrgencyEngine``'s own default the
  /// instant the user hasn't set it — never silently zero, and never a
  /// hardcoded default masking a synced override. Mirrors
  /// ``AppFeature/ActionFieldsModel``'s identically-shaped private property
  /// exactly, so the two agree on a score for the same seeded world — the
  /// parity test in `AppFeatureTests` exists to catch the two constructions
  /// drifting apart.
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
  /// ``coefficientRecords``/``coefficientConfigRecords`` on every read — the
  /// same two tables ``DatabaseClient/coefficientConfigSnapshot(in:)`` folds
  /// together, but resolved through this model's own reactive `@FetchAll`
  /// state rather than a one-off `database.read`, so a synced change actually
  /// invalidates this model's Observation-tracked derived state (that
  /// accessor exists for non-reactive callers — see its own doc comment).
  private var coefficientConfigSnapshot: CoefficientConfigSnapshot {
    CoefficientConfigSnapshot(
      priorityRecords: coefficientRecords,
      configRow: coefficientConfigRecords.first
    )
  }

  /// The coefficient (a raw dictionary, not the full snapshot type) this
  /// model's own ``coefficient(for:)`` display accessor and ``scorer`` share
  /// — kept as its own property (rather than reading
  /// ``coefficientConfigSnapshot/priorityCoefficients`` at each call site)
  /// since ``coefficient(for:)`` predates DO-43 and both read sites already
  /// agreed on this exact merge.
  private var priorityCoefficients: [Priority: Double] {
    var result = PriorityTerm.defaultCoefficients
    for record in coefficientRecords { result[record.priority] = record.value }
    return result
  }

  /// Every live area, keyed by id — resolved fresh from ``areaRecords`` on
  /// every read, the area half of the ancestor map ``context(for:)`` hands to
  /// ``UrgencyEngine/UrgencyContext``.
  private var areasByID: [EntityID<Area>: Area] {
    Dictionary(
      areaRecords.lazy.map { ($0.area.id, $0.area) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// The project analogue of ``areasByID``.
  private var projectsByID: [EntityID<Project>: Project] {
    Dictionary(
      projectRecords.lazy.map { ($0.project.id, $0.project) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// Every live action, keyed by id — DO-42's "is my blocker still live"
  /// lookup (``UrgencyEngine/Availability``) and DO-46's identical lookup for
  /// a blocked *action* endpoint's own liveness/title
  /// (``UrgencyEngine/BlockingTerm``). Built from ``actionRecords`` itself: a
  /// blocking action is, structurally, just another row in the same
  /// live-action table this model already fetches, so no separate query is
  /// needed to resolve it.
  private var actionsByID: [EntityID<Action>: Action] {
    Dictionary(
      actionRecords.lazy.map { ($0.action.id, $0.action) },
      uniquingKeysWith: { first, _ in first }
    )
  }

  /// Every live tag, keyed by id — resolved fresh from ``tagRecords`` on
  /// every read, the tag analogue of ``areasByID``/``projectsByID`` that
  /// DO-47's ``UrgencyEngine/TagCoefficientTerm`` resolves each carried tag
  /// id against.
  private var tagsByID: [EntityID<Tag>: Tag] {
    Dictionary(tagRecords.lazy.map { ($0.tag.id, $0.tag) }, uniquingKeysWith: { first, _ in first })
  }

  /// Each action's tag ids, resolved fresh from ``tagMembershipRecords`` — the
  /// per-candidate `tagIDs` an ``EngageCandidate`` exposes for
  /// ``ViewSpec/ViewSpec`` tag grouping/filtering (a preset can group or
  /// filter by tag even though Today does not).
  private var tagMembershipsByAction: [EntityID<Action>: Set<EntityID<Tag>>] {
    var result: [EntityID<Action>: Set<EntityID<Tag>>] = [:]
    for record in tagMembershipRecords {
      let membership = record.membership
      result[membership.actionID, default: []].insert(membership.tagID)
    }
    return result
  }

  /// Wraps `action` with the resolved ancestor/blocking/tag maps so every
  /// urgency-scoring and visibility call site here scores/gates against
  /// identical data — one context builder, not a copy per caller.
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

  // MARK: Intents

  /// Capture the drafted title as a new action and clear the field. Blank /
  /// whitespace-only titles are ignored.
  ///
  /// Capture lands the action in Triage (PRD §8.4: `Triage` via capture), the
  /// only category in which an action may be parentless — the MVP capture field
  /// has no parent picker yet, and the §8.1 containment invariant forbids a
  /// parentless non-Triage action. Triage items still appear in the engage list
  /// (only Done/Cancelled drop out), so capture stays immediately visible.
  public func addAction() {
    let title = newActionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    write(.create(Action(title: title)))
    newActionTitle = ""
  }

  /// Set an action's priority level (a coefficient source, so this can reorder
  /// the list).
  public func setPriority(_ priority: Priority, for action: Action) {
    write(.setActionFields(action.id, [.priority(priority)]))
  }

  /// Mark an action done so it drops out of the engage list.
  public func complete(_ action: Action) { write(.setActionFields(action.id, [.status(.done)])) }

  /// Delete `action` with DO-113 reference cleanup: its live tag memberships
  /// and blocks/relates-to links are tombstoned ahead of the action itself —
  /// the ``SharedMutations/ReferenceCascade`` batch, minted against a
  /// throwaway ``SharedMutations/WorldState`` holding just the three
  /// reference tables this model already observes. Each mutation rides the
  /// same optimistic-write path as everything else; a failure mid-batch
  /// stops and surfaces (remaining rows stay live, retryable).
  public func delete(_ action: Action) {
    var state = WorldState()
    state.tagMemberships = Dictionary(
      tagMembershipRecords.lazy.map { ($0.membership.id, $0.membership) },
      uniquingKeysWith: { first, _ in first }
    )
    state.blocksLinks = Dictionary(
      blocksLinkRecords.lazy.map { ($0.link.id, $0.link) },
      uniquingKeysWith: { first, _ in first }
    )
    state.relatesToLinks = Dictionary(
      relatesToLinkRecords.lazy.map { ($0.link.id, $0.link) },
      uniquingKeysWith: { first, _ in first }
    )
    for mutation in ReferenceCascade.mutations(deletingAction: action.id, in: state) {
      write(mutation)
      guard lastWriteErrorMessage == nil else { return }
    }
  }

  /// Set the urgency multiplier the user assigns to a priority level — the knob
  /// that makes reordering visible.
  public func setCoefficient(_ priority: Priority, to value: Double) {
    write(.setCoefficient(priority, to: value))
  }

  /// Manually drive one ``SyncEngine`` round-trip (push, pull, roll back any
  /// rejects) and record a short summary. Never throws to the caller. Also
  /// cancels any pending debounced auto-sync, since this pass subsumes it.
  ///
  /// **DO-119 — failure is classified, not blanket "Sync failed."** A clean
  /// round-trip clears any suppressed failure class (so the next real failure
  /// surfaces) and shows an auto-dismissing success. A transport failure
  /// (server unreachable / offline — ``ApiClient/ApiClientError/transport``,
  /// or a raw `URLError`) is a *quiet, auto-dismissing* "Offline — last
  /// synced …" notice, not the persistent alarm the old
  /// catch-all raised for every error alike. Server rejections and any other
  /// (non-transient) error keep the persistent banner. Every failure path
  /// routes through ``surface(_:message:autoDismiss:)``, which will not
  /// re-show a failure of a class already showing — so background auto-syncs
  /// against a down server don't spam the banner.
  public func syncNow() async {
    pendingAutoSync?.cancel()
    do {
      let outcome = try await syncEngine.sync()
      lastSyncedAt = date.now
      // A completed round-trip — whether clean or server-rejected — is the
      // event that resets the transient non-respawn guard: the transport
      // reached the server, so a later offline/other failure is a genuinely
      // new condition worth surfacing again.
      surfacedFailure = nil
      if let rejection = outcome.rejectionMessage {
        // Always surfaced (never suppressed): a rejection is discrete and
        // content-bearing (§8.10), and rollback keeps it from recurring.
        setSyncSummary(rejection, autoDismiss: false)
      } else {
        setSyncSummary(
          "Synced — \(outcome.accepted) pushed, \(outcome.pulled) pulled.",
          autoDismiss: true
        )
      }
    } catch {
      switch Self.classify(error) {
      case .offline: surface(.offline, message: offlineMessage(), autoDismiss: true)
      case .otherError:
        surface(
          .otherError,
          message: "Sync failed: \(error.localizedDescription)",
          autoDismiss: false
        )
      }
    }
  }

  /// Surface a sync *failure* of `failureClass` — unless a failure of that
  /// same class is already the one showing, in which case this is a no-op (the
  /// DO-119 non-respawn guard). Only a clean sync resets ``surfacedFailure``,
  /// so a background retry storm against an unreachable server shows the
  /// offline notice once, not once per retry.
  private func surface(_ failureClass: SyncFailureClass, message: String, autoDismiss: Bool) {
    guard surfacedFailure != failureClass else { return }
    surfacedFailure = failureClass
    setSyncSummary(message, autoDismiss: autoDismiss)
  }

  /// The quiet-offline notice (DO-119), phrased off ``lastSyncedAt`` so the
  /// user sees how stale their data is rather than an alarming failure. UTC-
  /// agnostic minute arithmetic on the injected clock; before any successful
  /// sync there is no "last synced" instant to report.
  private func offlineMessage() -> String {
    guard let lastSyncedAt else { return "Offline — not synced yet." }
    let minutes = max(0, Int(date.now.timeIntervalSince(lastSyncedAt) / 60))
    let unit = minutes == 1 ? "minute" : "minutes"
    return "Offline — last synced \(minutes) \(unit) ago."
  }

  /// The URLError codes that read as "the server is unreachable / we're
  /// offline" rather than "the server said no" — a transient transport
  /// condition that clears itself when connectivity returns, so it warrants
  /// the quiet offline notice, not the persistent failure banner (DO-119).
  private static let offlineURLErrorCodes: Set<URLError.Code> = [
    .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost,
    .timedOut, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
  ]

  /// Classify a thrown sync error. A thrown error is never a *server*
  /// rejection (a per-mutation reject comes back in the ``SyncOutcome``, not
  /// as a throw; an HTTP-level ``ApiClient/ApiClientError/server`` rejection is
  /// non-transient), so this yields only ``SyncFailureClass/offline`` or
  /// ``SyncFailureClass/otherError``.
  ///
  /// The live ``ApiClient`` flattens a `URLSession` `URLError` into
  /// ``ApiClient/ApiClientError/transport`` — "the request never reached the
  /// server" — before it ever reaches here, and ``SyncEngine`` propagates that
  /// unchanged, so `.transport` is the real production offline signal. The
  /// raw-`URLError` branch is retained for a direct throw (a test injecting one,
  /// or any future path that doesn't flatten) so the two stay in agreement.
  private static func classify(_ error: Error) -> SyncFailureClass {
    if case ApiClientError.transport = error { return .offline }
    if let urlError = error as? URLError, offlineURLErrorCodes.contains(urlError.code) {
      return .offline
    }
    return .otherError
  }

  /// Clear any surfaced sync summary and cancel a pending auto-dismiss — the
  /// user tapping "Dismiss" on the banner.
  public func dismissSyncSummary() {
    pendingSummaryDismiss?.cancel()
    pendingSummaryDismiss = nil
    syncSummary = nil
  }

  /// Clears ``syncSummary`` only when it's the transient, auto-fading
  /// success notice (``pendingSummaryDismiss`` non-nil precisely for that
  /// case — see ``setSyncSummary(_:autoDismiss:)``) — never a lingering
  /// error/rollback summary the user hasn't dismissed yet, which stays put.
  ///
  /// Exists so a fresher, more specific failure from elsewhere in the app
  /// (``AppFeature/AppModel/deleteContainer(_:)``'s own error, surfaced
  /// through ``AppFeature/AppModel/bannerMessage``, which reads
  /// ``syncSummary`` ahead of that error) isn't silently masked by a stale
  /// "Synced — N pushed, M pulled." notice from moments earlier — without
  /// discarding a real, still-unacknowledged sync failure that legitimately
  /// outranks it.
  public func clearAutoDismissingSyncSummary() {
    guard pendingSummaryDismiss != nil else { return }
    dismissSyncSummary()
  }

  /// Force the reactive queries to reload synchronously — for tests and
  /// previews that assert on state right after a write, without waiting on the
  /// observation scheduler.
  public func load() async throws {
    try await $actionRecords.load()
    try await $coefficientRecords.load()
    try await $coefficientConfigRecords.load()
    try await $projectRecords.load()
    try await $areaRecords.load()
    try await $blocksLinkRecords.load()
    try await $relatesToLinkRecords.load()
    try await $tagRecords.load()
    try await $tagMembershipRecords.load()
    try await $presetRecords.load()
  }

  /// Apply a locally-minted mutation optimistically through the sync engine,
  /// surfacing (rather than throwing) any failure. On success, (re)arm the
  /// debounced auto-sync so the change reaches the server without the user
  /// having to reach for "Sync now".
  private func write(_ mutation: Mutation) {
    do {
      try syncEngine.write(mutation)
      lastWriteErrorMessage = nil
      scheduleAutoSync()
    } catch { lastWriteErrorMessage = error.localizedDescription }
  }

  /// Cancel any pending auto-sync and schedule a fresh one one debounce interval
  /// out. Rapid successive writes each cancel the prior task, so only the last
  /// one survives to fire — coalescing a burst into a single sync pass.
  private func scheduleAutoSync() {
    pendingAutoSync?.cancel()
    pendingAutoSync = Task { [weak self, clock] in
      // A newer write cancels this sleep before the interval elapses; a
      // cancelled sleep throws, so we simply bail without syncing.
      guard (try? await clock.sleep(for: Self.autoSyncDebounce)) != nil else { return }
      // Hand off before syncing: `syncNow` cancels `pendingAutoSync`, and at
      // this point that is *this* task — cancelling it here would poison the
      // in-flight network request with cooperative cancellation.
      self?.pendingAutoSync = nil
      await self?.syncNow()
    }
  }

  /// (Re)schedule ``pendingBoundaryTick`` to wake at the earliest live defer
  /// date still in the future, so a defer-gated action becomes visible in
  /// ``engageActions`` purely from wall-clock time passing — no write, no
  /// sync, no other observed state change needed (PRD §8.5: availability is
  /// "invalidated on input-change or time-tick"; only the time-tick half was
  /// previously unimplemented). Defer dates are the time-based conjuncts
  /// `Availability`/`EngageVisibility` gate *membership* on — an action's own
  /// defer date, **and** (DO-116) any ancestor project's, since a project's
  /// `deferDate` gates every descendant just as much as the action's own
  /// does. Due/planned dates shift score/ordering, which a stale render
  /// already tolerates the same way it always has (no ticket asks for that;
  /// tracked as a known limitation, not fixed here).
  ///
  /// Harvesting every live project's future defer date (not just those on an
  /// actual ancestor chain of a currently-hidden action) is a deliberate
  /// over-approximation, matching the action-defer scan it sits beside: an
  /// extra wake whose descendants stay gated by some other conjunct is just a
  /// no-op re-read, cheap next to missing a real resurfacing.
  ///
  /// Called from every ``engageActions`` read, which is how this stays armed
  /// with no external driver:
  /// - the *first* read (a view appearing, or a test's `load()`) arms it
  ///   fresh from whatever is currently loaded;
  /// - a *data* change (a new/edited defer date, on an action or a project)
  ///   already re-triggers a read via `actionRecords`'/`projectRecords`' own
  ///   `@FetchAll` observation, which re-derives the earliest boundary and
  ///   reschedules if it moved;
  /// - the sleep firing bumps ``boundaryTickToken``, which is itself read by
  ///   `engageActions`, forcing exactly the next read that rearms the
  ///   *next* boundary.
  ///
  /// A no-op when the earliest boundary hasn't changed, so an unrelated
  /// re-render (typing in the capture field, tuning a coefficient) doesn't
  /// cancel and re-sleep the same timer over and over.
  ///
  /// **Design considered and rejected: a periodic (e.g. once-a-minute) timer**
  /// that just re-touches an observed token on every tick, no boundary
  /// computation at all. Simpler to write, but wrong on two axes: it wakes
  /// even when nothing could have changed (most minutes, for most users), and
  /// it is only *probabilistically* prompt — a boundary landing between two
  /// ticks is caught late by up to the tick interval, when the PRD's own
  /// worked framing is a task resurfacing "the instant" its defer date
  /// passes. Scheduling one sleep timed exactly to the next boundary, and
  /// only ever recomputing that boundary when it's read anyway, is both
  /// cheaper (zero wakeups with no upcoming defer date) and exact.
  private func rearmBoundaryTick(after now: Date) {
    let deferDates =
      actionRecords.compactMap(\.action.deferDate) + projectRecords.compactMap(\.project.deferDate)
    let nextBoundary = deferDates.lazy.filter { $0 > now }.min()
    guard nextBoundary != scheduledBoundary else { return }
    pendingBoundaryTick?.cancel()
    scheduledBoundary = nextBoundary
    guard let nextBoundary else { return }
    let interval = max(0, nextBoundary.timeIntervalSince(now))
    pendingBoundaryTick = Task { [weak self, clock] in
      // A newer reschedule (this same method, called again before this
      // fires — e.g. a data change moved the boundary earlier) cancels this
      // sleep before it elapses; a cancelled sleep throws, so we simply bail
      // rather than firing a now-stale boundary.
      guard (try? await clock.sleep(for: .seconds(interval))) != nil else { return }
      self?.boundaryTickToken += 1
    }
  }

  /// Surface `message` as the sync summary, replacing any prior one. A success
  /// summary (`autoDismiss`) schedules its own fade one ``successBannerDuration``
  /// out; an error / rollback summary does not, so it lingers until dismissed.
  /// Either way we first cancel any prior fade so a fresh error can't be wiped
  /// by the previous success's timer.
  private func setSyncSummary(_ message: String, autoDismiss: Bool) {
    // Cancel AND nil: `pendingSummaryDismiss` is non-nil precisely while the
    // *current* summary is the auto-fading kind — the invariant
    // ``clearAutoDismissingSyncSummary()`` reads. Leaving a cancelled handle
    // behind when a lingering (non-auto-dismiss) summary replaces a success
    // notice would make that guard misclassify the new summary as transient
    // and wipe a real, unacknowledged failure.
    pendingSummaryDismiss?.cancel()
    pendingSummaryDismiss = nil
    syncSummary = message
    guard autoDismiss else { return }
    pendingSummaryDismiss = Task { [weak self, clock] in
      // A newer summary cancels this sleep; a cancelled sleep throws, so we
      // bail without clearing what replaced us.
      guard (try? await clock.sleep(for: Self.successBannerDuration)) != nil else { return }
      // Not cancelled, so this task is still the current one: clear both the
      // faded notice and the handle that marked it auto-fading.
      self?.syncSummary = nil
      self?.pendingSummaryDismiss = nil
    }
  }
}

/// How a *thrown* ``ListModel/syncNow()`` failure is bucketed for banner
/// handling (DO-119). The class — not the exact message — is what the
/// non-respawn guard compares, so a retry storm of the same underlying
/// condition surfaces once until a completed round-trip resets it.
///
/// Only the throw-classified conditions live here; a *server rejection* is not
/// a member because it never goes through the suppression guard — a rejection
/// is a discrete, content-bearing event that PRD §8.10 says is never silently
/// dropped, and it cannot spam (a rejected mutation is rolled back, so the
/// next sync has nothing to re-reject).
private enum SyncFailureClass: Equatable {
  /// A transport failure: the server is unreachable / we're offline. Quiet,
  /// auto-dismissing "Offline — last synced …" notice.
  case offline
  /// Any other (non-transient) thrown error. Persistent banner.
  case otherError
}

// MARK: - Candidate adapter (DO-37)

/// Adapts a materialized ``SharedModels/Action`` (plus its resolved tag set
/// and derived availability) to the ``ViewSpec/ViewCandidate`` seam
/// ``ViewSpec/evaluate(view:candidates:scores:now:visibility:)`` filters,
/// sorts, and groups over. ``ViewSpec`` deliberately does not depend on
/// `SharedModels`/`DatabaseClient`, so this conformance is where ``ListModel``
/// materializes one — the single place `Action`'s fields are mapped onto the
/// candidate protocol.
///
/// `areaID`/`projectID` are the action's **immediate** container (its
/// ``SharedModels/Action/parent``), which is all Today needs; a future preset
/// that groups by the *ancestor* area of a project-parented action would
/// resolve that upstream and hand it in here. `availability` is derived (not a
/// stored field) via ``availability(for:isAvailable:now:)`` — Today never
/// filters on it, but a preset with an `.availability` condition can.
struct EngageCandidate: ViewCandidate {
  let action: Action
  let tagIDs: Set<EntityID<Tag>>
  let availability: CandidateAvailability

  var id: EntityID<Action> { action.id }
  var title: String { action.title }
  var status: ActionStatusCategory { action.status }
  var priority: Priority { action.priority }
  var energyID: EntityID<EnergyOption>? { action.energy }
  var timeAvailable: Int? { action.timeAvailable }
  var dueDate: Date? { action.dueDate }
  var deferDate: Date? { action.deferDate }
  var plannedDate: Date? { action.plannedDate }
  var createdAt: Date { action.createdAt }

  var areaID: EntityID<Area>? {
    if case .area(let id) = action.parent { return id }
    return nil
  }

  var projectID: EntityID<Project>? {
    if case .project(let id) = action.parent { return id }
    return nil
  }

  /// Maps ``UrgencyEngine/Availability``'s boolean gate onto the three-way
  /// ``ViewSpec/Availability`` a candidate exposes: available if the gate
  /// passed; otherwise the *reason* — a still-future defer date reads
  /// `.deferred`, anything else (blocked, or an inactive/unresolvable
  /// ancestor) reads `.blocked`. Best-effort: the engine returns a single
  /// boolean, so this distinguishes only the one reason cheaply recoverable
  /// from the action itself; it is presentation/filter metadata, never the
  /// gate of record (that stays ``UrgencyEngine/EngageVisibility``).
  static func availability(
    for action: Action,
    isAvailable: Bool,
    now: Date
  ) -> CandidateAvailability {
    if isAvailable { return .available }
    if let deferDate = action.deferDate, deferDate > now { return .deferred }
    return .blocked
  }
}

// MARK: - View

/// The engage surface (DO-37/DO-107): a preset pill bar + config-panel host
/// region above the urgency-sorted action list. DO-107 turned the earlier dev
/// scratch view into this real Engage — it drops the inline sync-summary /
/// error Sections (``AppFeature``'s bottom banner already surfaces the exact
/// same ``ListModel/syncSummary``/``ListModel/lastWriteErrorMessage``, so rendering
/// them here too was a literal duplicate) and the inline priority-coefficient
/// steppers (coefficient tuning belongs to the Settings surface, DO-21; until
/// that lands there is no in-app tuning UI — the ``ListModel/setCoefficient``
/// intent still exists for tests and a future host). The active preset's
/// ``ViewSpec/ViewSpec`` drives the list (DO-37), so the pill bar's selection
/// is the engage list's filter/sort/grouping.
public struct ListView: View {
  @State private var model: ListModel
  @Binding private var selection: SharedUtilities.EntityID<Action>?

  /// Whether the DO-99 preset-editor host region is open. Transient *view*
  /// state, not model state: it neither syncs nor survives relaunch, and no
  /// other surface observes it. This ticket ships only the host seam and its
  /// open/close state; the editor that mounts into the region is DO-99.
  @State private var isConfigPanelOpen = false

  /// `selection` defaults to `.constant(nil)` so previews and any bare-
  /// construction test keep working unchanged (DO-94): only `AppFeature`'s
  /// composition root passes a real binding, threading it to
  /// ``AppFeature/AppModel/selectedActionID`` so a row click drives the
  /// inline fields panel.
  public init(
    model: ListModel = ListModel(),
    selection: Binding<SharedUtilities.EntityID<Action>?> = .constant(nil)
  ) {
    _model = State(wrappedValue: model)
    _selection = selection
  }

  public var body: some View {
    VStack(spacing: 0) {
      PresetPillBar(
        presets: model.presets,
        activeID: model.resolvedActivePresetID,
        isConfigPanelOpen: $isConfigPanelOpen,
        onSelect: model.selectPreset
      )
      if isConfigPanelOpen { PresetConfigPanelHost() }
      list
    }.toolbar { Button("Sync now") { Task { await model.syncNow() } } }
  }

  /// The action list itself, below the pill-bar/config header.
  private var list: some View {
    List(selection: $selection) {
      Section("Add a task") {
        HStack {
          TextField("New task", text: $model.newActionTitle).textFieldStyle(.roundedBorder).onSubmit
          { model.addAction() }
          Button("Add") { model.addAction() }.disabled(
            model.newActionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          )
        }
      }

      Section("Engage") {
        if model.engageActions.isEmpty {
          ContentUnavailableView(
            "Nothing to engage",
            systemImage: "checkmark.circle",
            description: Text("Add a task above and it shows up here, urgency-sorted.")
          )
        }
        ForEach(model.engageActions) { action in
          ActionRow(
            action: action,
            urgency: model.urgency(for: action),
            onSetPriority: { model.setPriority($0, for: action) },
            onComplete: { model.complete(action) },
            onDelete: { model.delete(action) }
          ).tag(action.id)
        }.onDelete { indexSet in for index in indexSet { model.delete(model.engageActions[index]) }
        }
      }
    }
  }
}

/// The engage header's preset pill bar (DO-37): the synced presets in display
/// order, tap to switch the active View, plus a trailing control that toggles
/// the DO-99 preset-editor host region. Built on ``DesignSystem`` spacing /
/// typography tokens so it reads as part of the same system as the rest of the
/// shell.
private struct PresetPillBar: View {
  let presets: [Preset]
  let activeID: SharedUtilities.EntityID<Preset>?
  @Binding var isConfigPanelOpen: Bool
  let onSelect: (SharedUtilities.EntityID<Preset>) -> Void

  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: DesignTokens.Spacing.space1Point5) {
          ForEach(presets) { preset in
            PresetPill(
              name: preset.name,
              isActive: preset.id == activeID,
              action: { onSelect(preset.id) }
            )
          }
        }.padding(.vertical, DesignTokens.Spacing.space1)
      }
      Spacer(minLength: 0)
      Button {
        isConfigPanelOpen.toggle()
      } label: {
        Image(systemName: "slider.horizontal.3")
      }.buttonStyle(.borderless).help("Configure presets").accessibilityLabel("Configure presets")
    }.padding(.horizontal, DesignTokens.Spacing.space3).padding(
      .vertical,
      DesignTokens.Spacing.space1Point5
    )
  }
}

/// One preset pill: a tappable capsule that fills in the accent color while it
/// is the active View and reads as a quiet outline otherwise, so the current
/// selection is unmistakable at a glance.
private struct PresetPill: View {
  let name: String
  let isActive: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(name).font(
        DesignTokens.Typography.sans(
          DesignTokens.Typography.textSm,
          weight: isActive ? .semibold : .regular
        )
      ).padding(.horizontal, DesignTokens.Spacing.space2Point5).padding(
        .vertical,
        DesignTokens.Spacing.space1
      ).background(
        isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.secondary.opacity(0.15)),
        in: Capsule()
      ).foregroundStyle(isActive ? Color.white : Color.primary)
    }.buttonStyle(.plain).accessibilityAddTraits(isActive ? [.isSelected] : [])
  }
}

/// The host region the DO-99 preset editor mounts into. This ticket ships only
/// the seam and its open/close state, so until DO-99 lands the region shows a
/// placeholder — a visible, testable stand-in rather than an empty container
/// that would make the seam impossible to see or verify.
private struct PresetConfigPanelHost: View {
  var body: some View {
    HStack(spacing: DesignTokens.Spacing.space2) {
      Image(systemName: "slider.horizontal.3").foregroundStyle(.secondary)
      Text("Preset editing arrives with DO-99.").font(
        DesignTokens.Typography.sans(DesignTokens.Typography.textSm)
      ).foregroundStyle(.secondary)
      Spacer()
    }.padding(DesignTokens.Spacing.space3).background(
      Color.secondary.opacity(0.1),
      in: RoundedRectangle(cornerRadius: 8)
    ).padding(.horizontal, DesignTokens.Spacing.space3).padding(
      .bottom,
      DesignTokens.Spacing.space2
    )
  }
}

/// One engage-list row: title, its live urgency, a priority menu (a coefficient
/// source, so changing it can reorder the list), and a complete button.
private struct ActionRow: View {
  let action: Action
  let urgency: Double
  let onSetPriority: (Priority) -> Void
  let onComplete: () -> Void
  let onDelete: () -> Void

  var body: some View {
    HStack {
      Text(action.title)
      Spacer()
      // DO-98: the design-tokens engage row shows a right-aligned, heat-
      // colored UrgencyScore rather than a plain number — see
      // `DesignSystem/UrgencyScore.swift`. `provisionalScore` buckets this
      // slice's raw score into a heat color with the module's documented
      // placeholder thresholds (real, coefficient-aware thresholds are a
      // later ticket); the number itself is still the exact score.
      UrgencyScore(provisionalScore: urgency)
      // DO-108: a `Menu` of buttons, not a `Picker(selection:)` over a
      // closure-based `Binding(get:set:)`. The menu reads `action.priority`
      // straight through (no `@State` mirror to drift on a sync pull /
      // optimistic-write rollback) and each button calls `onSetPriority`
      // directly, so a pick fires the intent exactly once with no manual
      // binding to write.
      Menu {
        ForEach(Priority.allCases, id: \.self) { priority in
          Button {
            onSetPriority(priority)
          } label: {
            if priority == action.priority {
              Label(priority.rawValue.capitalized, systemImage: "checkmark")
            } else {
              Text(priority.rawValue.capitalized)
            }
          }
        }
      } label: {
        Text(action.priority.rawValue.capitalized)
      }.fixedSize()
      Button(action: onComplete) { Image(systemName: "checkmark.circle") }.buttonStyle(.borderless)
        .help("Complete")
    }.contextMenu {
      Button("Complete", systemImage: "checkmark.circle", action: onComplete)
      Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
    }
  }
}

// MARK: - Previews

#Preview("Engage list") {
  let _ = prepareDependencies {
    try? $0.bootstrapDatabase()
    // In-memory sync so "Sync now" completes without a server.
    $0.apiClient = .mock(pullResponses: [.success(PullResponse(mutations: [], cursor: .initial))])
    try? $0.defaultDatabase.write { db in
      for action in [
        Action(title: "Refactor the sync engine", status: .toDo, priority: .high),
        Action(title: "Reply to the design handoff", status: .toDo, priority: .medium),
        Action(title: "Water the plants", status: .toDo, priority: .low),
      ] { try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
    }
  }

  ListView().frame(width: 480, height: 640)
}
