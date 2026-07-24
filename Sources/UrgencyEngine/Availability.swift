import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The derived "available for engage" predicate (PRD §8.5, DO-42, Cornerstone
/// 1): a pure function of synced state plus the clock, recomputed on every
/// input change or time tick exactly like ``UrgencyTerm``/``UrgencyScorer`` —
/// never stored, never synced, never reconciled by the sync engine.
///
/// Lives in ``UrgencyEngine`` (a sibling to the scoring types, not folded into
/// them) because availability and urgency are two independently-derived reads
/// over the identical inputs: an action can be simultaneously high-urgency and
/// unavailable (an overdue-but-blocked task), so the two must stay separately
/// queryable rather than one collapsing into the other.
///
/// **The conjuncts (PRD §8.5, amended by the DO-116 ruling):**
/// ```
/// available ⟺
///     defer/available date has passed (or none)
///   ∧ every ancestor project's own defer date has passed (or none)  [DO-116]
///   ∧ action is not blocked
///   ∧ every ancestor project = Active
///   ∧ every ancestor area    = Active
/// ```
///
/// **DO-116 ruling — an ancestor project's future `deferDate` gates its
/// descendants too.** ``SharedModels/Project/deferDate``'s own doc comment
/// already promised this ("a deferred-future project keeps its actions out
/// of engage until this date"), but the original §8.5 predicate box and this
/// engine's ancestor walk only ever checked the *action's own* defer date —
/// a project deferred to next month still let its actions straight through.
/// Resolved in favor of the field's documented behavior (also OmniFocus's
/// behavior, and plain GTD intent: a project you've deferred hasn't started,
/// so nothing under it should be "available" either) rather than narrowing
/// the doc comment to match the old code. Areas do **not** get the same
/// check — ``SharedModels/Area`` carries no `deferDate` field at all (see
/// its doc comment: "there is nothing to schedule against an outcome that
/// never arrives"), so there is nothing to gate on there.
///
/// "Action is not blocked" reads narrowly (only the action's own incoming
/// ``SharedModels/BlocksLink`` rows) but PRD §8.5 is explicit that it is not:
/// *"there are no sequential/parallel containers — all containers are
/// parallel; 'this one task blocks the rest' is expressed as a single
/// `Action → Project` block."* That sentence only makes sense if a block
/// landing on a *project* endpoint suppresses every action **under** that
/// project, transitively through sub-projects — otherwise `Action → Project`
/// would block nothing at all, and the PRD's stated "single dependency
/// primitive" would be dead code. So the walk that checks "every ancestor
/// project = Active" also checks "every ancestor project is not itself
/// blocked" in the same pass — see ``everyAncestorActiveAndUnblocked``.
public enum Availability {
  /// Whether `context.action` is available at `now`. `actionsByID`/
  /// `blocksLinks` are consulted only for the blocking checks — left at
  /// their empty defaults, an action with no incoming ``SharedModels/BlocksLink``
  /// rows (direct or via an ancestor project) is simply never blocked, so a
  /// caller that hasn't wired blocking data yet gets a correct (if partial)
  /// answer rather than a crash, the same "unwired caller is a normal state"
  /// discipline ``UrgencyEngine/UrgencyContext`` documents for its own
  /// ancestor maps.
  public static func isAvailable(
    for context: UrgencyContext,
    now: Date,
    actionsByID: [EntityID<Action>: Action] = [:],
    blocksLinks: [BlocksLink] = []
  ) -> Bool {
    let action = context.action
    return deferHasPassed(action.deferDate, now: now)
      && !isBlocked(
        .action(action.id),
        actionsByID: actionsByID,
        projectsByID: context.projectsByID,
        blocksLinks: blocksLinks
      )
      && everyAncestorActiveAndUnblocked(
        from: action.parent,
        now: now,
        areasByID: context.areasByID,
        projectsByID: context.projectsByID,
        actionsByID: actionsByID,
        blocksLinks: blocksLinks
      )
  }

  /// Convenience for callers with only an `Action` in hand (no resolved
  /// ancestor/blocking data) — mirrors ``UrgencyTermProviding``'s bare-action
  /// overload. An action with no parent and no blockers is always available
  /// under this overload, since there is nothing to gate it.
  public static func isAvailable(for action: Action, now: Date) -> Bool {
    isAvailable(for: UrgencyContext(action: action), now: now)
  }

  /// Conjunct 1 (and, since DO-116, its ancestor-project echo): whether a
  /// defer/available date has passed, or there isn't one. Shared by the
  /// action's own ``SharedModels/Action/deferDate`` and, since DO-116, an
  /// ancestor ``SharedModels/Project/deferDate`` (see
  /// ``everyAncestorActiveAndUnblocked``) — one comparison, so both read the
  /// boundary identically rather than risking two independent copies
  /// drifting apart.
  ///
  /// **`defer == now` edge case:** the comparison is `<=`, not `<` — the
  /// gated entity becomes available at the exact instant of its defer date,
  /// not one tick later. This mirrors ``PlannedDateTerm``'s "on the day"
  /// phase, which is inclusive of its boundary for the same reason: a
  /// derived, recomputed-every-tick predicate should treat its threshold
  /// instant as already-crossed, not as a still-excluded limit no observed
  /// `now` can ever exactly land on in practice, but must still resolve
  /// consistently if it does (e.g. a test clock landing exactly on the
  /// deferred instant).
  private static func deferHasPassed(_ deferDate: Date?, now: Date) -> Bool {
    guard let deferDate else { return true }
    return deferDate <= now
  }

  /// Whether `endpoint` (an action or a project) is currently held by a live,
  /// non-terminal blocker (PRD §8.5 "Blocking gates availability"). Shared by
  /// both the direct "is `action` itself blocked" check and
  /// ``everyAncestorActiveAndUnblocked``'s per-ancestor-project check — the
  /// same rule applies at either endpoint kind.
  ///
  /// Consumes the incoming direction of ``SharedModels/blockedBy(_:)`` —
  /// every endpoint with a live ``SharedModels/BlocksLink`` naming `endpoint`
  /// as `to`. A blocker only "counts" — i.e. only keeps `endpoint` unavailable
  /// — while it is **live and non-terminal**:
  ///
  /// - **Non-terminal**: PRD §8.5 says "when A blocks B, B is unavailable …
  ///   until A completes" — so a blocker whose own status has resolved to
  ///   terminal (an action `.done`/`.cancelled`, or a project `.done`/
  ///   `.cancelled`) has "completed" in the sense that matters here, and no
  ///   longer holds `endpoint` back.
  /// - **Live**: a blocker missing from `actionsByID`/`projectsByID` (i.e.
  ///   tombstoned, or not yet synced to this device) does not count either, so
  ///   a vanished blocker would otherwise strand `endpoint` unavailable forever
  ///   with no way for the user to ever satisfy it. Treating "gone" the same as
  ///   "resolved" avoids that trap. This branch stays load-bearing even now that
  ///   `SharedMutations/ReferenceCascade` (DO-113) exists: cascade-delete cleans
  ///   references present in the deleter's *own* snapshot, but a blocker can
  ///   still be legitimately missing here — either not yet synced to this device
  ///   (already noted above), or orphaned through ReferenceCascade's documented
  ///   residual concurrency window. So "missing blocker = resolved" must NOT be
  ///   read as dead code to remove on the strength of the DO-113 closure; doing
  ///   so would re-strand actions blocked by a since-deleted entity.
  private static func isBlocked(
    _ endpoint: BlocksEndpoint,
    actionsByID: [EntityID<Action>: Action],
    projectsByID: [EntityID<Project>: Project],
    blocksLinks: [BlocksLink]
  ) -> Bool {
    blocksLinks.blockedBy(endpoint).contains {
      countsAsActiveBlocker($0, actionsByID: actionsByID, projectsByID: projectsByID)
    }
  }

  /// Whether `endpoint` (an action or a project) is currently live and
  /// non-terminal — the shared "still counts" predicate behind both
  /// directions of blocking. ``isBlocked(_:actionsByID:projectsByID:blocksLinks:)``
  /// asks it of an *incoming* blocker (is the thing holding `endpoint` back
  /// still active?); ``UrgencyEngine/BlockingTerm`` (DO-46) asks the
  /// identical question of an *outgoing* blocked target (does the thing this
  /// entity blocks still count as work worth boosting for?) — same rule, two
  /// directions, so the two can never silently diverge (DO-46: "match
  /// Availability.swift's semantics exactly, don't fork the rules").
  ///
  /// `public`, not `private`: two callers must reuse this exact predicate
  /// rather than re-deriving it and risk drifting from the gate of record.
  /// ``UrgencyEngine/BlockingTerm`` lives in a sibling file within this same
  /// module; ``PlanningFeature``'s exclusion-caption logic lives in another
  /// module entirely, and needs the identical "does this blocker still count"
  /// test both to decide whether a Planning row reads as blocked-vs-paused and
  /// to name the blocker actually holding it — a terminal (completed) blocker
  /// whose ``SharedModels/BlocksLink`` row is still live must count for neither.
  public static func countsAsActiveBlocker(
    _ endpoint: BlocksEndpoint,
    actionsByID: [EntityID<Action>: Action],
    projectsByID: [EntityID<Project>: Project]
  ) -> Bool {
    switch endpoint {
    case .action(let id):
      guard let action = actionsByID[id] else { return false }
      return !action.status.isTerminal
    case .project(let id):
      guard let project = projectsByID[id] else { return false }
      return !project.status.isBlockingTerminal
    }
  }

  /// Conjuncts 2, 3, its DO-116 defer-date echo, & 4: every ancestor project
  /// is Active AND not itself blocked AND (DO-116) not itself future-
  /// deferred, and every ancestor area is Active.
  ///
  /// A cursor-based single-parent ascent — the same shape as
  /// ``InheritanceTerm/ancestorCoefficients(for:)``'s walk, since Model B
  /// gives every node exactly one parent (a linear ascent, never a DAG
  /// search) — but checking `status == .active` (and, at a project node,
  /// ``isBlocked(_:actionsByID:projectsByID:blocksLinks:)`` and, since
  /// DO-116, ``deferHasPassed(_:now:)`` on the project's own `deferDate`) at
  /// each step and short-circuiting on the first failing or unresolvable
  /// node, rather than collecting every ancestor's coefficient.
  ///
  /// Behaviors this walk is responsible for:
  /// - **DO-112**: unlike the ``ListFeature`` gate it replaces, reaching an
  ///   **area** does not itself mean "eligible" — the area's own status is
  ///   checked exactly like a project's, so an Active project filed under an
  ///   On Hold or Retired area is correctly excluded.
  /// - **`Action → Project` block propagation** (see the type's doc comment):
  ///   an action whose immediate parent project, or any ancestor project
  ///   above it, is itself the blocked endpoint of a live, non-terminal
  ///   `BlocksLink` is unavailable — "this one task blocks the rest of the
  ///   project" only means something if it reaches every action filed
  ///   anywhere under that project, transitively through sub-projects, not
  ///   only ones filed directly on it.
  /// - **DO-116**: the same transitivity applies to an ancestor project's own
  ///   defer date — an Active-but-deferred-to-next-month project gates every
  ///   action under it (directly filed or via a sub-project) exactly as it
  ///   gates its own row in Planning, matching ``SharedModels/Project/deferDate``'s
  ///   doc comment.
  ///
  /// A missing ancestor (tombstoned, or not yet synced to this device) gates
  /// the action **out** — never visible on an unverifiable chain, mirroring
  /// the policy the code this replaces already used for missing projects.
  /// The `visited` guard defends against a malformed containment cycle: the
  /// mutation layer forbids cycles, but a derived, recomputed-every-tick
  /// predicate must never hang on corrupt local state.
  private static func everyAncestorActiveAndUnblocked(
    from parent: ActionParent?,
    now: Date,
    areasByID: [EntityID<Area>: Area],
    projectsByID: [EntityID<Project>: Project],
    actionsByID: [EntityID<Action>: Action],
    blocksLinks: [BlocksLink]
  ) -> Bool {
    enum Cursor {
      case area(EntityID<Area>)
      case project(EntityID<Project>)
    }

    var cursor: Cursor?
    switch parent {
    case .area(let id): cursor = .area(id)
    case .project(let id): cursor = .project(id)
    case nil: cursor = nil
    }

    var visited: Set<UUID> = []
    while let current = cursor {
      switch current {
      case .area(let id):
        // Areas can never be a `BlocksLink` endpoint (`BlocksEndpoint` has no
        // `.area` case — DO-51 makes that unrepresentable at the type level),
        // so there is nothing to check here beyond status.
        guard visited.insert(id.rawValue).inserted, let area = areasByID[id] else { return false }
        guard area.status == .active else { return false }
        cursor = area.parent.map(Cursor.area)

      case .project(let id):
        guard visited.insert(id.rawValue).inserted, let project = projectsByID[id] else {
          return false
        }
        guard project.status == .active else { return false }
        // DO-116 ruling: a future-deferred ancestor project keeps every
        // descendant out of availability, not just its own row — see this
        // method's and the type's doc comments.
        guard deferHasPassed(project.deferDate, now: now) else { return false }
        guard
          !isBlocked(
            .project(id),
            actionsByID: actionsByID,
            projectsByID: projectsByID,
            blocksLinks: blocksLinks
          )
        else { return false }
        switch project.parent {
        case .area(let parentID): cursor = .area(parentID)
        case .project(let parentID): cursor = .project(parentID)
        case nil: cursor = nil
        }
      }
    }
    return true  // reached the root (or started at `nil` — a Triage capture) clean
  }
}

extension ProjectStatusCategory {
  /// The project analogue of ``ActionStatusCategory/isTerminal``, added here
  /// (not on ``SharedModels/ProjectStatusCategory`` itself, to keep this
  /// ticket's footprint additive) for ``Availability/isBlocked(_:actionsByID:projectsByID:blocksLinks:)``'s
  /// "a terminal blocker no longer blocks" check.
  fileprivate var isBlockingTerminal: Bool {
    switch self {
    case .active, .onHold: return false
    case .done, .cancelled: return true
    }
  }
}
