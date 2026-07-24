// PlanningFeature
//
// The Planning surface (PRD §8.6, DO-36; design handoff README §3): the
// containment *outline* of everything — Areas → Projects → Actions — with
// expand/collapse, per-node status, and (unlike Engage) the deliberately-
// shown items Engage hides: deferred, blocked, and on-hold-ancestor actions.
// Where Engage answers "what do I do right now" as one urgency-flat ranked
// list, Planning answers "how is my world structured, and why is each thing
// where it is."
//
// **One evaluation pipeline, two lenses — not two pipelines.** Planning does
// *not* re-implement urgency scoring or the engage-visibility rule. It resolves
// the exact same ``UrgencyEngine`` inputs ``ListFeature/ListModel`` does (the
// ancestor/blocking/tag maps and the synced coefficient config), and reuses
// ``UrgencyEngine/UrgencyScorer`` for the number and
// ``UrgencyEngine/EngageVisibility``/``UrgencyEngine/Availability`` for the
// visible-vs-excluded decision. What differs is the *shape*: Engage flattens
// candidates through ``ViewSpec/evaluate(view:candidates:scores:now:visibility:)``,
// whereas Planning presents a hierarchy. ``ViewSpec``'s own module doc calls
// this out — a `ViewSpec` produces the same grouped/ordered data whether its
// `displayMode` is `.rankedList` or `.tree`; "only presentation differs, which
// is a caller (UI-layer) concern, not this module's." Planning *is* that
// caller: the tree structure lives here, layered over the shared scoring/gating
// engine rather than a second copy of it. Running candidates through `evaluate`
// would only re-flatten the very hierarchy this surface exists to show, so the
// deliberate, documented divergence is to build the tree directly and let the
// shared engine own every score and gate.
//
// **The All / Available segmented control is the shared gate, re-used as a
// filter.** "All" shows every planning node; "Available" prunes to the
// engage-visible actions (``UrgencyEngine/EngageVisibility``) plus the
// containers that still hold one — the same predicate Engage defaults to,
// applied as a tree prune rather than a list filter.

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import UrgencyEngine

// MARK: - Model

/// The observable model behind the Planning outline. Reads the same live store
/// ``ListFeature/ListModel`` does (actions, containers, blocking links, tags,
/// and the synced coefficient config), and derives a depth-annotated,
/// collapse-aware containment tree fresh on every read — never a stored order
/// (PRD Cornerstone 1). Scoring and the visible/excluded decision are delegated
/// wholesale to ``UrgencyEngine``; this model only resolves the inputs and
/// shapes the hierarchy.
@MainActor @Observable public final class PlanningModel {
  /// Live (non-tombstoned) actions, observed reactively. `@ObservationIgnored`
  /// because `@FetchAll` drives its own observation (matches
  /// ``ListFeature/ListModel/actionRecords``).
  @ObservationIgnored @FetchAll(ActionRecord.live) public var actionRecords: [ActionRecord]

  /// Live (non-tombstoned) areas — the top of the containment tree and, with
  /// ``projectRecords``, the ancestor chain ``UrgencyEngine/Availability``'s
  /// "every ancestor Active" gate walks.
  @ObservationIgnored @FetchAll(AreaRecord.live) public var areaRecords: [AreaRecord]

  /// Live (non-tombstoned) projects — the middle of the containment tree.
  @ObservationIgnored @FetchAll(ProjectRecord.live) public var projectRecords: [ProjectRecord]

  /// Live (non-tombstoned) blocks links — the "what blocks this action" input
  /// (``UrgencyEngine/Availability``) and, via ``blockerTitle(for:)``, the
  /// source of the "blocked by …" exclusion caption.
  @ObservationIgnored @FetchAll(BlocksLinkRecord.live) public var blocksLinkRecords:
    [BlocksLinkRecord]

  /// Live (non-tombstoned) tags — DO-47's per-tag coefficient source, resolved
  /// into every action's score exactly as in Engage so the two surfaces agree.
  @ObservationIgnored @FetchAll(TagRecord.live) public var tagRecords: [TagRecord]

  /// Live (non-tombstoned) tag memberships — which of ``tagRecords`` each
  /// action carries (the other half of the per-tag term's input).
  @ObservationIgnored @FetchAll(TagMembershipRecord.live) public var tagMembershipRecords:
    [TagMembershipRecord]

  /// The user-set per-priority urgency multipliers, observed reactively.
  @ObservationIgnored @FetchAll public var coefficientRecords: [CoefficientRecord]

  /// The synced term-knob half of the coefficient config (due/planned/triage/
  /// blocking overrides), observed reactively via the singleton query — same
  /// source ``ListFeature/ListModel/coefficientConfigRecords`` reads, so a knob
  /// tuned on a peer device reorders both surfaces identically.
  @ObservationIgnored @FetchAll(CoefficientConfigRecord.current) public
    var coefficientConfigRecords: [CoefficientConfigRecord]

  /// Which structural lens is active: the whole outline, or only the
  /// engage-available slice of it. The design handoff's "All / Available"
  /// SegmentedControl (README §3). `.all` is the default — Planning's reason
  /// for existing is to show the structure Engage hides.
  public var filter: PlanningFilter = .all

  /// The containers the user has collapsed. Absence means expanded, so a
  /// freshly-loaded tree opens fully expanded (the whole structure visible at
  /// once, MVP data volumes being small) and collapsing is the explicit
  /// gesture. Stored as the *collapsed* set rather than an expanded one so a
  /// container that syncs in later is visible by default rather than hidden
  /// until first interacted with. Transient view state — it neither syncs nor
  /// survives relaunch (README's "tree open/closed map" is per-session in
  /// v0.5).
  public var collapsedNodeIDs: Set<PlanningNodeID> = []

  @ObservationIgnored @Dependency(\.syncEngine) private var syncEngine
  @ObservationIgnored @Dependency(\.date) private var date

  public init() {}

  // MARK: Derived tree

  /// The Planning outline, flattened to display order with each row's nesting
  /// depth, collapse state, and — for action rows — its engage-visibility
  /// verdict (a live urgency score, or the reason it's excluded). Rebuilt fresh
  /// on every read from `now`, the current coefficients, and the current
  /// ancestor/blocking data, so a coefficient edit, a status change, or a
  /// synced pull re-derives it with no cached order to invalidate.
  ///
  /// Rows under a collapsed container are omitted (the container itself stays,
  /// carrying `hasChildren`/`isExpanded` so the caret renders). Under
  /// ``PlanningFilter/available`` the tree is pruned to engage-visible actions
  /// and the containers that still hold at least one — see ``buildForest()``.
  public var rows: [PlanningRow] {
    let now = date.now
    var flattened: [PlanningRow] = []
    appendRows(of: buildForest(now: now), depth: 0, into: &flattened)
    return flattened
  }

  /// Force the reactive queries to reload synchronously — for tests that assert
  /// on `rows` right after a write, without waiting on the observation
  /// scheduler (mirrors ``ListFeature/ListModel/load()``).
  public func load() async throws {
    try await $actionRecords.load()
    try await $areaRecords.load()
    try await $projectRecords.load()
    try await $blocksLinkRecords.load()
    try await $tagRecords.load()
    try await $tagMembershipRecords.load()
    try await $coefficientRecords.load()
    try await $coefficientConfigRecords.load()
  }

  // MARK: Intents

  /// Toggle a container's collapsed state — the caret tap. A no-op target for
  /// action rows (they have no children), but harmless if called.
  public func toggleExpansion(_ id: PlanningNodeID) {
    if collapsedNodeIDs.contains(id) {
      collapsedNodeIDs.remove(id)
    } else {
      collapsedNodeIDs.insert(id)
    }
  }

  /// Collapse every container in the current tree (the header's collapse-all
  /// control, README §3). Computed over the *unfiltered* forest so it collapses
  /// containers hidden by the current lens too — switching back to `.all`
  /// then finds them already collapsed, matching the user's intent ("collapse
  /// everything," not "everything I can currently see").
  public func collapseAll() {
    var ids: Set<PlanningNodeID> = []
    collectContainerIDs(of: buildForest(now: date.now, ignoringFilter: true), into: &ids)
    collapsedNodeIDs = ids
  }

  /// Expand every container — the collapse-all control's counterpart, so one
  /// toggle button can flip the whole tree either way.
  public func expandAll() { collapsedNodeIDs = [] }

  /// Whether the whole tree is currently collapsed at the top — drives the
  /// header control's collapse-all vs. expand-all affordance so a single button
  /// reads correctly in both states.
  public var isFullyCollapsed: Bool {
    let roots = buildForest(now: date.now, ignoringFilter: true)
    let containerRoots = roots.filter { $0.isContainer }
    guard !containerRoots.isEmpty else { return false }
    return containerRoots.allSatisfy { collapsedNodeIDs.contains($0.id) }
  }

  /// Mark an action done so it drops out of the Planning tree (Done/Cancelled
  /// actions are terminal and not shown — see ``planningActions``). Routed
  /// through the same optimistic-write path as every other change so it syncs
  /// and rolls back on a server reject like any mutation; failures surface
  /// (never throw) via ``errorMessage``.
  public func complete(_ action: Action) { write(.setActionFields(action.id, [.status(.done)])) }

  /// The last local-write failure, surfaced inline rather than thrown (PRD
  /// §8.10: never silent, never blocks the user).
  public var errorMessage: String?

  private func write(_ mutation: Mutation) {
    do {
      try syncEngine.write(mutation)
      errorMessage = nil
    } catch { errorMessage = error.localizedDescription }
  }
}

// MARK: - Forest construction

extension PlanningModel {
  /// The actions eligible for the Planning outline: those filed into a
  /// container (parentless Triage items live in the Inbox surface, not the
  /// structural tree) and not yet terminal (Done/Cancelled are resolved, not
  /// structure you plan). Backlog and To-do actions both appear — Backlog as a
  /// "not engage-visible" row under ``PlanningFilter/all``.
  fileprivate var planningActions: [Action] {
    actionRecords.compactMap { record in
      let action = record.action
      guard action.parent != nil, action.status == .backlog || action.status == .toDo else {
        return nil
      }
      return action
    }
  }

  /// Parent-keyed child indexes, built once per ``buildForest(now:ignoringFilter:)``
  /// pass so each recursive node builder does a single dictionary lookup per
  /// parent instead of a full-array `filter` per container. Filtering the whole
  /// `areaRecords`/`projectRecords`/`planningActions` array at every recursion
  /// step made forest construction O(containers × entities); grouping once up
  /// front makes it O(A + P + N) — one pass per table plus one lookup per node.
  /// Each map's key type matches the corresponding builder's `under:` parameter
  /// exactly (an area's optional `EntityID<Area>?` parent, a project's optional
  /// ``ProjectParent?``, an action's non-optional ``ActionParent``), so the
  /// lookup sites need no Optional-member coercion.
  private struct ContainmentIndex {
    let areasByParent: [EntityID<Area>?: [Area]]
    let projectsByParent: [ProjectParent?: [Project]]
    let actionsByParent: [ActionParent: [Action]]
  }

  /// Build the containment forest for `now`: root Areas (each with its child
  /// areas, projects, and actions) followed by top-level Projects. When
  /// `ignoringFilter` is false the active ``filter`` prunes it; passing `true`
  /// yields the full structure regardless of lens (used by ``collapseAll()``/
  /// ``isFullyCollapsed`` so those reason about every container, not only the
  /// currently-shown ones).
  fileprivate func buildForest(now: Date, ignoringFilter: Bool = false) -> [PlanningTreeNode] {
    let context = ScoringContext(model: self, now: now)
    // `planningActions` already excludes parent-less actions, so the manual
    // group by non-optional `ActionParent` never drops a row that would have
    // appeared in the tree.
    var actionsByParent: [ActionParent: [Action]] = [:]
    for action in planningActions {
      guard let parent = action.parent else { continue }
      actionsByParent[parent, default: []].append(action)
    }
    let index = ContainmentIndex(
      areasByParent: Dictionary(grouping: areaRecords.map(\.area), by: \.parent),
      projectsByParent: Dictionary(grouping: projectRecords.map(\.project), by: \.parent),
      actionsByParent: actionsByParent
    )
    let prune = ignoringFilter ? PlanningFilter.all : filter
    let roots =
      areaNodes(under: nil, context: context, index: index)
      + projectNodes(under: nil, context: context, index: index)
    // Reconcile: any planning action whose parent container the top-down walk
    // never visited (a tombstoned/missing parent, or an ancestor break above
    // it) is otherwise invisible — never a child of any node. Surface those as
    // top-level orphan leaves so Planning reveals the broken structure rather
    // than silently hiding it. Appended BEFORE the prune so an orphan (never
    // engage-visible) drops under the Available lens like any other excluded
    // leaf and shows only under All.
    let visitedParents = visitedContainerParents(in: roots)
    let orphans = sortedByTitle(
      planningActions.filter { action in
        guard let parent = action.parent else { return false }
        return !visitedParents.contains(parent)
      }
    )
    let orphanLeaves = orphans.map { action in
      PlanningTreeNode.leaf(
        id: .action(action.id),
        action: action,
        engagement: .excluded(.parentMissing)
      )
    }
    return (roots + orphanLeaves).compactMap { $0.pruned(by: prune) }
  }

  /// Every ``SharedModels/ActionParent`` a built forest node actually occupies
  /// — one entry per visited area/project container. An action whose own
  /// `parent` is absent from this set was never placed under any node, so it is
  /// orphaned (see ``buildForest(now:ignoringFilter:)``).
  private func visitedContainerParents(in nodes: [PlanningTreeNode]) -> Set<ActionParent> {
    var result: Set<ActionParent> = []
    for node in nodes {
      guard case .container(let id, _, let children) = node else { continue }
      switch id {
      case .area(let areaID): result.insert(.area(areaID))
      case .project(let projectID): result.insert(.project(projectID))
      case .action: break
      }
      result.formUnion(visitedContainerParents(in: children))
    }
    return result
  }

  /// One area's subtree: its child areas, then its directly-filed projects,
  /// then its own actions — the same areas-before-projects ordering the sidebar
  /// tree uses, with actions last so containers read as headers over their
  /// leaves.
  private func areaNodes(
    under parentID: EntityID<Area>?,
    context: ScoringContext,
    index: ContainmentIndex
  ) -> [PlanningTreeNode] {
    sortedByTitle(index.areasByParent[parentID, default: []]).map { area in
      let children =
        areaNodes(under: area.id, context: context, index: index)
        + projectNodes(under: .area(area.id), context: context, index: index)
        + actionLeaves(under: .area(area.id), context: context, index: index)
      return .container(id: .area(area.id), content: .area(area), children: children)
    }
  }

  /// One container's child projects, each with its own sub-projects and
  /// actions. `parent` is `nil` for the top-level projects that open the forest
  /// after the areas.
  private func projectNodes(
    under parent: ProjectParent?,
    context: ScoringContext,
    index: ContainmentIndex
  ) -> [PlanningTreeNode] {
    sortedByTitle(index.projectsByParent[parent, default: []]).map { project in
      let children =
        projectNodes(under: .project(project.id), context: context, index: index)
        + actionLeaves(under: .project(project.id), context: context, index: index)
      return .container(id: .project(project.id), content: .project(project), children: children)
    }
  }

  /// The action leaves directly filed under one container, each carrying its
  /// engage-visibility verdict.
  private func actionLeaves(
    under parent: ActionParent,
    context: ScoringContext,
    index: ContainmentIndex
  ) -> [PlanningTreeNode] {
    sortedByTitle(index.actionsByParent[parent, default: []]).map { action in
      .leaf(id: .action(action.id), action: action, engagement: context.engagement(for: action))
    }
  }

  /// Deterministic child order: title (case/diacritic-insensitive), ties broken
  /// by raw id so equal-titled siblings never reorder between reads.
  private func sortedByTitle<Element>(_ elements: [Element]) -> [Element]
  where Element: PlanningTitled {
    elements.sorted {
      switch $0.planningTitle.localizedStandardCompare($1.planningTitle) {
      case .orderedAscending: return true
      case .orderedDescending: return false
      case .orderedSame: return $0.planningSortID < $1.planningSortID
      }
    }
  }

  /// Flatten `nodes` into `rows`, honoring collapse: a collapsed container
  /// emits its own row but not its descendants.
  private func appendRows(of nodes: [PlanningTreeNode], depth: Int, into rows: inout [PlanningRow])
  {
    for node in nodes {
      let expanded = !collapsedNodeIDs.contains(node.id)
      rows.append(
        PlanningRow(
          id: node.id,
          depth: depth,
          content: node.rowContent,
          hasChildren: node.hasChildren,
          isExpanded: expanded
        )
      )
      if expanded, case .container(_, _, let children) = node {
        appendRows(of: children, depth: depth + 1, into: &rows)
      }
    }
  }

  private func collectContainerIDs(
    of nodes: [PlanningTreeNode],
    into ids: inout Set<PlanningNodeID>
  ) {
    for node in nodes where node.isContainer {
      ids.insert(node.id)
      if case .container(_, _, let children) = node {
        collectContainerIDs(of: children, into: &ids)
      }
    }
  }
}

// MARK: - Scoring context

extension PlanningModel {
  /// The resolved ``UrgencyEngine`` inputs, built once per `rows` read and
  /// shared across every action's score/gate so the maps are derived a single
  /// time, not per action. Mirrors ``ListFeature/ListModel``'s per-read
  /// resolution exactly; the two surfaces score the same world identically
  /// because they resolve the same synced inputs the same way (the
  /// `PlanningFeatureTests` parity test guards that they don't drift).
  fileprivate struct ScoringContext {
    let now: Date
    let scorer: UrgencyScorer
    let areasByID: [EntityID<Area>: Area]
    let projectsByID: [EntityID<Project>: Project]
    let actionsByID: [EntityID<Action>: Action]
    let tagsByID: [EntityID<Tag>: Tag]
    let tagMemberships: [TagMembership]
    let blocksLinks: [BlocksLink]

    /// Resolves the model's `@MainActor` state into plain value maps once; the
    /// rest of this type (`engagement`/`exclusion`/`blockerTitle`) is then
    /// pure over those maps, so only this initializer needs actor isolation.
    @MainActor init(model: PlanningModel, now: Date) {
      self.now = now
      self.scorer = model.scorer
      self.areasByID = Dictionary(
        model.areaRecords.lazy.map { ($0.area.id, $0.area) },
        uniquingKeysWith: { first, _ in first }
      )
      self.projectsByID = Dictionary(
        model.projectRecords.lazy.map { ($0.project.id, $0.project) },
        uniquingKeysWith: { first, _ in first }
      )
      self.actionsByID = Dictionary(
        model.actionRecords.lazy.map { ($0.action.id, $0.action) },
        uniquingKeysWith: { first, _ in first }
      )
      self.tagsByID = Dictionary(
        model.tagRecords.lazy.map { ($0.tag.id, $0.tag) },
        uniquingKeysWith: { first, _ in first }
      )
      self.tagMemberships = model.tagMembershipRecords.map(\.membership)
      self.blocksLinks = model.blocksLinkRecords.map(\.link)
    }

    /// `action`'s engage-visibility verdict: a live urgency score when it would
    /// show in Engage, otherwise the reason it's excluded — derived from the
    /// same gate Engage uses, so "shows a score here" ⟺ "shows in Engage."
    func engagement(for action: Action) -> ActionEngagement {
      let urgencyContext = UrgencyContext(
        action: action,
        areasByID: areasByID,
        projectsByID: projectsByID,
        actionsByID: actionsByID,
        blocksLinks: blocksLinks,
        tagsByID: tagsByID,
        tagMemberships: tagMemberships
      )
      let visible = EngageVisibility.isVisible(
        for: urgencyContext,
        now: now,
        includeInbox: false,
        actionsByID: actionsByID,
        blocksLinks: blocksLinks
      )
      if visible { return .engageVisible(score: scorer.score(for: urgencyContext, now: now)) }
      return .excluded(exclusion(for: action))
    }

    /// Why a shown-but-not-engage-visible action is excluded, most-local reason
    /// first: a Backlog action is simply not yet promoted; a To-do action is
    /// held by its own defer date, then by a direct blocker, then (falling
    /// through) by an inactive ancestor container. This distinguishes only the
    /// reasons cheaply recoverable from the action and its resolved maps — it
    /// is caption metadata, never the gate of record (that stays
    /// ``UrgencyEngine/EngageVisibility``).
    private func exclusion(for action: Action) -> PlanningExclusion {
      if action.status == .backlog { return .notEngageStatus(.backlog) }
      if let deferDate = action.deferDate, deferDate > now { return .deferred(until: deferDate) }
      // Terminality must match the gate exactly: a completed blocker whose
      // BlocksLink row is still live no longer holds `action` (see
      // ``Availability/countsAsActiveBlocker``), so link-existence alone would
      // wrongly mask the real reason (e.g. an on-hold ancestor) as "blocked."
      let directlyBlocked = blocksLinks.blockedBy(.action(action.id)).contains {
        Availability.countsAsActiveBlocker($0, actionsByID: actionsByID, projectsByID: projectsByID)
      }
      if directlyBlocked { return .blocked(by: blockerTitle(for: action)) }
      if let inherited = inheritedDeferDate(for: action) {
        return .ancestorDeferred(until: inherited)
      }
      return .inactiveAncestor
    }

    /// DO-116's caption half: walks the same ancestor chain
    /// ``UrgencyEngine/Availability`` gates on (area, then project,
    /// alternating to the root), looking for the *first* ancestor project
    /// whose own future ``SharedModels/Project/deferDate`` is the reason the
    /// chain fails — as opposed to an inactive status or a live block, which
    /// already read as ``PlanningExclusion/inactiveAncestor`` ("Paused").
    /// Returns `nil` the instant an *earlier* ancestor fails for one of
    /// those other reasons, since that is the more local (and, per the gate,
    /// the actually-operative) reason — this only ever reports a defer date
    /// when it is the sole thing standing between `action` and availability.
    /// Caption metadata only, never the gate of record (see this type's
    /// header comment); mirrors — but does not call into —
    /// ``Availability``'s private ancestor walk, the same way
    /// `blockerTitle(for:)` already re-derives its own best-effort blocker
    /// name rather than exposing `Availability`'s internals.
    private func inheritedDeferDate(for action: Action) -> Date? {
      enum Cursor {
        case area(EntityID<Area>)
        case project(EntityID<Project>)
      }
      var cursor: Cursor?
      switch action.parent {
      case .area(let id): cursor = .area(id)
      case .project(let id): cursor = .project(id)
      case nil: cursor = nil
      }
      var visited: Set<UUID> = []
      while let current = cursor {
        switch current {
        case .area(let id):
          guard visited.insert(id.rawValue).inserted, let area = areasByID[id],
            area.status == .active
          else { return nil }
          cursor = area.parent.map(Cursor.area)
        case .project(let id):
          guard visited.insert(id.rawValue).inserted, let project = projectsByID[id],
            project.status == .active
          else { return nil }
          if let deferDate = project.deferDate, deferDate > now { return deferDate }
          let blocked = blocksLinks.blockedBy(.project(id)).contains {
            Availability.countsAsActiveBlocker(
              $0,
              actionsByID: actionsByID,
              projectsByID: projectsByID
            )
          }
          if blocked { return nil }
          switch project.parent {
          case .area(let parentID): cursor = .area(parentID)
          case .project(let parentID): cursor = .project(parentID)
          case nil: cursor = nil
          }
        }
      }
      return nil
    }

    /// The title of the live blocker holding `action`, if any — the caption in
    /// a ``PlanningExclusion/blocked(by:)`` row. Best-effort first blocker: the
    /// earliest-created incoming ``SharedModels/BlocksLink`` whose source still
    /// *counts as an active blocker* (live and non-terminal — the same
    /// ``Availability/countsAsActiveBlocker`` test ``exclusion(for:)`` gates on,
    /// so the two can never name a blocker the gate has already discounted).
    /// `nil` when no incoming link still counts, which reads as a bare
    /// "blocked."
    private func blockerTitle(for action: Action) -> String? {
      let incoming = blocksLinks.filter { $0.to == .action(action.id) }.sorted {
        $0.createdAt < $1.createdAt
      }
      for link in incoming
      where Availability.countsAsActiveBlocker(
        link.from,
        actionsByID: actionsByID,
        projectsByID: projectsByID
      ) {
        switch link.from {
        case .action(let id): if let blocker = actionsByID[id] { return blocker.title }
        case .project(let id): if let blocker = projectsByID[id] { return blocker.title }
        }
      }
      return nil
    }
  }

  /// The urgency scorer built from the synced coefficient config — each knob
  /// merged over ``UrgencyEngine``'s own default when unset. A deliberate,
  /// documented mirror of ``ListFeature/ListModel``'s identically-shaped
  /// `scorer` (and ``AppFeature/ActionFieldsModel``'s): all three read the same
  /// two synced tables and must produce the same score for the same world, so a
  /// number shown in Planning matches the one shown in Engage. The construction
  /// is duplicated rather than extracted because the shared factory would have
  /// to live in a module importing both ``UrgencyEngine`` (the terms) and
  /// ``SharedMutations`` (``SharedMutations/CoefficientConfigSnapshot``), which
  /// today only the feature layer does; the existing ListModel/ActionFields
  /// pair already accepted this tradeoff with a parity test rather than a
  /// cross-module re-layering, and this follows that precedent. Flagged for a
  /// future consolidation once the concurrent coefficient work settles.
  fileprivate var scorer: UrgencyScorer {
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
}
