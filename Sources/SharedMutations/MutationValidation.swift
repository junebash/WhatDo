import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// The materialized status of the entity a ``Mutation`` targets, as far as
/// ``MutationValidation`` cares.
///
/// A store computes this by consulting its own materialized projection (an
/// in-memory ``WorldState`` fold, or a row lookup against Postgres) before
/// deciding whether to order the mutation.
public enum EntityStatus: Sendable, Equatable {
  /// The entity has never been created — no live snapshot, no tombstone.
  case unknown

  /// The entity exists and is live.
  case live

  /// The entity has been tombstoned. Terminal: it ignores every later write,
  /// including an attempted re-create.
  case tombstoned
}

/// The containment-relevant snapshot of a **live** action a mutation targets:
/// its current status and parent, read from the caller's materialized
/// projection.
///
/// ``MutationValidation/containmentReason(_:currentAction:parentStatus:)`` needs this to
/// resolve the *resulting* state of a `setFields` batch that changes only one of
/// status/parent — the other field is carried over from here — so the §8.4
/// "parent required unless Triage" rule can be evaluated on the post-application
/// state rather than field-by-field.
///
/// `nil` at a call site means "not a live action": a `createAction` (whose
/// snapshot is authoritative on its own), an unknown/tombstoned target, or a
/// non-action kind. Projects and areas need no snapshot — both may sit at the
/// top level (a `nil` parent is legal), and an area's parent is type-enforced to
/// be an area (`EntityID<Area>?`).
public struct ActionContainment: Sendable, Equatable {
  /// The action's current lifecycle category.
  public var status: ActionStatusCategory

  /// The action's current container, if any.
  public var parent: ActionParent?

  public init(status: ActionStatusCategory, parent: ActionParent?) {
    self.status = status
    self.parent = parent
  }
}

/// Why a mutation is refused at apply time — the server-side counterpart to
/// ``EntityStatus`` that ``MutationValidation/reject(_:targetStatus:)`` returns.
///
/// This is JB-260's minimal reject path (PRD §8.10): a locally-valid mutation
/// can still be globally invalid once the server checks it against the
/// materialized world.
public enum MutationRejectionReason: Sendable, Equatable, Hashable {
  /// The mutation references a non-live entity (PRD §8.10). Either it
  /// *targets* an entity the server has already tombstoned, or — for a
  /// non-Triage action write — it files (or leaves) the action under a
  /// **parent** container that is not live: a tombstoned parent (re-parenting
  /// under a deleted subtree) always, or — under authoritative server
  /// validation only (`rejectAbsentParent`) — a parent the folder has never
  /// seen at all. Both are references to a dead or dangling entity.
  case tombstonedReference

  /// A **live** entity of a different kind already occupies this id (FU-08) —
  /// as opposed to ``tombstonedReference``, which covers a *tombstoned*
  /// foreign occupant. Two shapes: a `convertToProject`/`convertToAction`
  /// whose destination kind is already live at this id (the source side's own
  /// existence check can't see this — a convert names only its source kind),
  /// or a `createProject`/`createAction`/`createArea` at an id where a
  /// different kind's row is already live (the target kind's own table is
  /// `.unknown`, so the plain existence pass can't see it either). See
  /// ``MutationValidation/relevantForeignKinds(_:)``.
  case kindConflict

  /// The mutation targets an entity the server has never seen (e.g. a
  /// `setFields`/`delete` against an action that was never `create`d).
  case unknownEntity

  /// The operation is structurally invalid: wrong for the target's
  /// ``EntityKind`` (e.g. a `createAction` op against the coefficient config,
  /// or a coefficient `FieldChange` against an action), or a `setFields`
  /// batch that writes the same field more than once (FU-11 — within one
  /// batch a repeated ``FieldChange/fieldKey`` has no defined winner). See
  /// ``MutationValidation/malformedReason(_:)``.
  case malformedOperation

  /// The mutation would leave an action with no parent while its resulting
  /// status is non-Triage (PRD §8.1/§8.4). Triage is the only category in which
  /// an action may be parentless; there are no floating actions. Evaluated
  /// against the *post-application* state, so a batch that leaves (or moves to)
  /// any of Backlog/To Do/Done/Cancelled without a parent is refused.
  case missingParent

  /// Applying the mutation would make its target its own ancestor in the
  /// containment graph (PRD §8.1/§8.10, JB-277) — e.g. a project reparented
  /// under one of its own sub-projects, or an area nested under one of its own
  /// descendant areas. See ``MutationValidation/cycleReason(_:currentAction:containerParent:)``.
  case cycle

  /// A `convertToAction` (§8.4, FU-03) would strip the container node the entity
  /// occupied while still a project, orphaning every live action or sub-project
  /// filed under it into a dangling parent edge. Until §8.10's cascade-delete is
  /// implemented (P16), such a convert is refused rather than silently orphaning
  /// its children. See ``MutationValidation/orphanReason(_:hasLiveChildren:)``.
  case wouldOrphanChildren
}

/// One node in the containment graph a project's or an area's `parent` field
/// can point at (PRD §8.1).
///
/// Only projects and areas can be a *parent* — an ``SharedModels/Action`` is
/// always a leaf, so it can never be another entity's ancestor and can never
/// participate in a containment cycle. That is why the cycle walk in
/// ``MutationValidation/cycleReason(_:containerParent:)`` only ever needs to
/// represent these two kinds, unlike ``ActionParent``/``ProjectParent`` (which
/// also admit an action or a project as the *child* side of an edge).
public enum ContainerNode: Sendable, Equatable, Hashable {
  case project(EntityID<Project>)
  case area(EntityID<Area>)
}

extension ContainerNode {
  /// Narrow a ``ProjectParent`` (project-or-area) into the node it names.
  public init(_ parent: ProjectParent) {
    switch parent {
    case .project(let id): self = .project(id)
    case .area(let id): self = .area(id)
    }
  }

  /// Narrow an ``ActionParent`` (project-or-area) into the container node it
  /// names — the container an action is filed under, so the containment pass
  /// can check that parent is still live (FU-02).
  public init(_ parent: ActionParent) {
    switch parent {
    case .project(let id): self = .project(id)
    case .area(let id): self = .area(id)
    }
  }
}

extension ActionParent {
  /// Widen a containment-graph ``ContainerNode`` (project-or-area) back into the
  /// ``ActionParent`` shape a ``FieldChange/parent(_:)`` write needs — the
  /// inverse of ``ContainerNode/init(_:)``. The tree-picker's selection is a
  /// `ContainerNode` (only projects/areas can be a parent); this is the one
  /// place that value crosses back into an action-mutation payload.
  public init(_ node: ContainerNode) {
    switch node {
    case .project(let id): self = .project(id)
    case .area(let id): self = .area(id)
    }
  }
}

/// Pure validation the server runs on a mutation **before** ordering it into
/// the log — the single reference rule every ``MutationStore`` implementation
/// applies, so an in-memory store and a Postgres-backed one can never disagree
/// about what a valid mutation looks like.
///
/// A rejected mutation never gets a ``Mutation/sequence`` and never touches
/// materialized state, so a reject can't corrupt the server's projection
/// (PRD §8.10 — rejects are never silent, and the log stays consistent).
public enum MutationValidation {
  /// `nil` if `mutation` may be applied given `targetStatus` (and, for an
  /// action, `currentAction`); otherwise the reason it must be rejected.
  ///
  /// Runs five passes, cheapest and most fundamental first: the op must be
  /// well-formed — structurally valid for its kind, each field written at
  /// most once (``malformedReason(_:)``) — the target must exist and not be tombstoned, no
  /// *foreign*-kind occupant may already sit at this same id (FU-08), the
  /// write must not break the §8.1/§8.4 containment invariant, and finally it
  /// must not close a §8.1/§8.10 containment cycle (JB-277). Every
  /// ``MutationStore`` (and the reference materializer) calls this one function,
  /// so no two folds can disagree about what a valid mutation is.
  ///
  /// `currentAction` supplies the target action's live status/parent so the
  /// containment pass can evaluate a `setFields` batch against the resulting
  /// state (see ``containmentReason(_:currentAction:parentStatus:)``); it is unused for every
  /// other kind and may be omitted.
  ///
  /// `foreignStatus` is the caller's materialized "is this *other* kind's table
  /// occupied at this id" lookup, used only by the kind-occupancy pass (see
  /// ``kindOccupancyReason(_:foreignStatus:)`` and ``relevantForeignKinds(_:)``);
  /// it defaults to "no foreign kind is ever occupied", so a caller that hasn't
  /// threaded a real cross-kind lookup through still compiles and keeps today's
  /// (pre-FU-08) permissive result.
  ///
  /// `containerParent` is the caller's materialized "what does this project or
  /// area currently point at" lookup, used only by the cycle pass (see
  /// ``cycleReason(_:currentAction:containerParent:)``); it defaults to "nothing has a
  /// parent", under which only the trivial self-parent cycle is ever caught, so
  /// a caller that hasn't threaded a real containment map through still gets a
  /// correct (if incomplete) answer rather than a compile error.
  ///
  /// `parentStatus` is the caller's materialized "is this container live" lookup,
  /// used only by the containment pass to refuse filing a non-Triage action
  /// under a tombstoned parent (see ``containmentReason(_:currentAction:parentStatus:)``);
  /// it defaults to permissive `.live`, so a caller that hasn't threaded a real
  /// status map through still accepts every existing (non-tombstoned-parent)
  /// write rather than failing to compile.
  ///
  /// `rejectAbsentParent` promotes an *absent* parent (`.unknown` — a container
  /// the folder has never seen) from tolerated to rejected. The two server
  /// stores set it: at reconcile a non-Triage action must never be sequenced
  /// under a parent that does not exist (its own create was rejected, or it was
  /// never pushed), which would materialize a dangling action (FU-02). It
  /// defaults to `false` so the client stays permissive — a parent that simply
  /// hasn't synced to this device yet must not spuriously reject its children.
  ///
  /// `hasLiveChildren` is the caller's materialized "does this container still
  /// hold any live action or sub-project" lookup, used only by the final orphan
  /// pass (see ``orphanReason(_:hasLiveChildren:)``) to refuse a `convertToAction`
  /// that would strip a container endpoint out from under its children (FU-03);
  /// it defaults to "nothing has children", so a caller that hasn't threaded a
  /// real child lookup through still compiles and keeps the permissive
  /// (pre-FU-03) result.
  public static func reject(
    _ mutation: Mutation, targetStatus: EntityStatus, currentAction: ActionContainment? = nil,
    foreignStatus: (EntityKind) -> EntityStatus = { _ in .unknown },
    containerParent: (ContainerNode) -> ContainerNode? = { _ in nil },
    parentStatus: (ContainerNode) -> EntityStatus = { _ in .live },
    rejectAbsentParent: Bool = false, hasLiveChildren: (ContainerNode) -> Bool = { _ in false }
  ) -> MutationRejectionReason? {
    if let malformed = malformedReason(mutation) { return malformed }
    if let existence = existenceReason(mutation, targetStatus: targetStatus) { return existence }
    if let kindConflict = kindOccupancyReason(mutation, foreignStatus: foreignStatus) {
      return kindConflict
    }
    if let containment = containmentReason(
      mutation, currentAction: currentAction, parentStatus: parentStatus,
      rejectAbsentParent: rejectAbsentParent)
    {
      return containment
    }
    if let cycle = cycleReason(
      mutation, currentAction: currentAction, containerParent: containerParent)
    {
      return cycle
    }
    return orphanReason(mutation, hasLiveChildren: hasLiveChildren)
  }

  /// The lifecycle (existence/tombstone) verdict, independent of containment: a
  /// write to a tombstoned entity is terminal, and a non-create write to an
  /// entity the server has never seen is orphaned.
  private static func existenceReason(_ mutation: Mutation, targetStatus: EntityStatus)
    -> MutationRejectionReason?
  {
    switch mutation.entityKind {
    case .coefficientConfig:
      // The coefficient config is a single, implicit, always-live entity — it
      // has no create/delete lifecycle, so existence checks don't apply.
      return nil

    case .action, .project, .area, .tag, .energyOption:
      // Actions, projects, areas, tags, and energy options all share the same
      // create/delete lifecycle: a write to a tombstoned entity is terminal —
      // including a second delete, which is rejected exactly like any other
      // write to a dead entity.
      switch targetStatus {
      case .tombstoned: return .tombstonedReference
      case .unknown:
        switch mutation.operation {
        case .createAction, .createProject, .createArea, .createTag, .createEnergyOption: return nil
        case .setFields, .delete, .convertToProject, .convertToAction: return .unknownEntity
        case .createTagMembership, .createBlocksLink, .createRelatesToLink: return .unknownEntity
        }
      case .live: return nil
      }

    case .tagMembership, .blocksLink, .relatesToLink:
      // The OR-set membership-row kinds (DO-53's tag memberships, DO-51's
      // blocks/relates-to links): two devices independently "unlinking" a pair
      // each delete every live row their own projection knows for it, and in
      // the common case (no earlier concurrent double-link) both target the
      // *same* row. A second delete against a row a peer device already
      // tombstoned isn't an error — the link is gone either way — so it's an
      // idempotent no-op rather than a hard reject. A hard reject here would
      // roll back the second device's already-successful untag/unlink
      // optimistic write and surface a spurious "references a deleted item"
      // error, even though the next pull would show the same converged state
      // (SyncEngine's `didRollBack`/`rejectionMessage`). Every other write
      // against a tombstoned row (there is none for these kinds — no
      // `setFields` exists) remains terminal exactly like the shared arm
      // above.
      switch targetStatus {
      case .tombstoned:
        switch mutation.operation {
        case .delete: return nil
        case .createTagMembership, .createBlocksLink, .createRelatesToLink, .createAction,
          .createProject, .createArea, .createTag, .createEnergyOption, .setFields,
          .convertToProject, .convertToAction:
          return .tombstonedReference
        }
      case .unknown:
        switch mutation.operation {
        case .createTagMembership, .createBlocksLink, .createRelatesToLink: return nil
        case .createAction, .createProject, .createArea, .createTag, .createEnergyOption,
          .setFields, .delete, .convertToProject, .convertToAction:
          return .unknownEntity
        }
      case .live: return nil
      }
    }
  }

  /// Which foreign (i.e. not-`mutation.entityKind`) kinds occupancy at this
  /// same id would matter for (FU-08) — the single source of truth for "which
  /// other tables does a caller need to check before ordering this mutation".
  ///
  /// A convert's own-kind existence check only ever sees the *source* side (a
  /// `convertToProject` names `.action` as its envelope kind), so it can't
  /// catch a *destination* kind already occupied at the same id — hence
  /// `[.project]`/`[.action]` here. A create's own-kind check sees `.unknown`
  /// for an id no row of *its* kind occupies, even when a different kind's row
  /// is live there — hence the other two entity kinds for each create op. A
  /// `setFields`/`delete` only ever touches its own kind's row, so neither can
  /// conflict with a foreign kind: `[]`.
  public static func relevantForeignKinds(_ mutation: Mutation) -> [EntityKind] {
    switch mutation.operation {
    case .convertToProject: return [.project]
    case .convertToAction: return [.action]
    case .createAction: return [.project, .area]
    case .createProject: return [.action, .area]
    case .createArea: return [.action, .project]
    // Tags, tag-membership rows, energy options, and blocks/relates-to links
    // mint freshly-generated ids with no shared id-space or convert path with
    // any other kind (unlike action/project/area, which alias ids across a
    // kind-conversion), so there is no foreign kind whose occupancy at the
    // same id could ever matter (DO-53, DO-52, DO-51).
    case .createTag, .createTagMembership, .createEnergyOption, .createBlocksLink,
      .createRelatesToLink:
      return []
    case .setFields, .delete: return []
    }
  }

  /// The FU-08 kind-occupancy verdict: `nil` unless a *foreign* kind (per
  /// ``relevantForeignKinds(_:)``) is already occupied at this same id in a way
  /// that conflicts with `mutation`.
  ///
  /// For a convert, the destination kind's status decides it: `.tombstoned`
  /// means the destination is dead and the convert would silently vanish (so
  /// it is refused up front with ``MutationRejectionReason/tombstonedReference``,
  /// matching the "references a dead entity" framing every other tombstone
  /// check uses), and `.live` means a different live entity already sits at
  /// this id (``MutationRejectionReason/kindConflict``). `.unknown` is fine —
  /// nothing occupies the destination.
  ///
  /// For a create, only a *live* foreign occupant conflicts
  /// (``MutationRejectionReason/kindConflict``); a tombstoned foreign kind is
  /// an unrelated dead entity at a UUID that happens to coincide, which is not
  /// this op's concern.
  private static func kindOccupancyReason(
    _ mutation: Mutation, foreignStatus: (EntityKind) -> EntityStatus
  ) -> MutationRejectionReason? {
    let foreignKinds = relevantForeignKinds(mutation)
    guard !foreignKinds.isEmpty else { return nil }

    switch mutation.operation {
    case .convertToProject, .convertToAction:
      // Exactly one destination kind per `relevantForeignKinds(_:)`.
      switch foreignStatus(foreignKinds[0]) {
      case .tombstoned: return .tombstonedReference
      case .live: return .kindConflict
      case .unknown: return nil
      }

    case .createAction, .createProject, .createArea:
      return foreignKinds.contains { foreignStatus($0) == .live } ? .kindConflict : nil

    case .createTag, .createTagMembership, .createEnergyOption, .createBlocksLink,
      .createRelatesToLink, .setFields, .delete:
      return nil
    }
  }

  /// The §8.1/§8.4 single-parent containment verdict for `mutation`, evaluated
  /// against the *resulting* state it would leave — `nil` if it keeps the
  /// invariant, otherwise the reason it breaks it.
  ///
  /// The rule (PRD §8.4): an action may be parentless **only while in Triage**;
  /// every other category — Backlog, To Do, and the terminal Done/Cancelled —
  /// must have a parent. There are no floating actions. It is evaluated on the
  /// *post-application* state, not each field in isolation, so a `setFields`
  /// batch that moves Triage→To Do *and* assigns a parent passes, while one that
  /// clears the parent (or leaves it nil) as the action leaves Triage is
  /// rejected with ``MutationRejectionReason/missingParent``.
  ///
  /// The client optimistic-write path calls this directly (existence is the
  /// server's authoritative call), while the full ``reject(_:targetStatus:currentAction:foreignStatus:containerParent:parentStatus:)``
  /// runs it as its last pass — the identical containment rule at optimistic
  /// write and at server reconcile.
  ///
  /// `currentAction` is the target's live status/parent, needed to resolve the
  /// resulting state of a `setFields` that touches only one of the two fields.
  /// It is ignored for a `createAction` (whose snapshot is authoritative) and is
  /// `nil` for any non-action target: projects and areas may sit at the top
  /// level, and an area's parent is type-enforced to be an area (`EntityID<Area>?`), so
  /// neither kind needs a runtime containment check here.
  ///
  /// `parentStatus` is the caller's materialized "is this container live" lookup
  /// (FU-02, PRD §8.10): when the resulting parent is required (a non-Triage
  /// result), this rule rejects it with ``MutationRejectionReason/tombstonedReference``
  /// if the parent container is tombstoned — no floating action may reference a
  /// deleted subtree. It defaults to permissive `.live`, so a caller that hasn't
  /// threaded a real status map through preserves the pre-FU-02 behavior of
  /// accepting any non-nil parent. A *Triage* result is left permissive here
  /// (its parent is optional), so a stale reference on a Triage capture is not
  /// over-rejected.
  public static func containmentReason(
    _ mutation: Mutation, currentAction: ActionContainment?,
    parentStatus: (ContainerNode) -> EntityStatus = { _ in .live }, rejectAbsentParent: Bool = false
  ) -> MutationRejectionReason? {
    guard let resulting = resultingActionState(mutation, currentAction: currentAction) else {
      return nil
    }
    // Triage (the inbox) and terminal states are exempt from the parent-required
    // and live-parent checks. Triage is the one category §8.4 allows to be
    // parentless; a Done/Cancelled action has left engage entirely, so the
    // single-inheritance invariant — which exists only for engage visibility —
    // no longer applies, and a bare capture may be completed or cancelled
    // directly from Triage without filing (FU-01, §8.4).
    guard resulting.status != .triage, !resulting.status.isTerminal else { return nil }
    guard let parent = resulting.parent else { return .missingParent }
    // A non-Triage action may only reference a *live* container. A tombstoned
    // parent is always refused (re-parenting under a deleted subtree, §8.10).
    // An *absent* parent (`.unknown`) is refused only under authoritative server
    // validation (`rejectAbsentParent`): the server must never sequence a
    // dangling action, while the client tolerates a parent that simply hasn't
    // synced to this device yet.
    switch parentStatus(ContainerNode(parent)) {
    case .tombstoned: return .tombstonedReference
    case .unknown where rejectAbsentParent: return .tombstonedReference
    case .live, .unknown: return nil
    }
  }

  /// The action's *resulting* status and parent after `mutation` applies, or
  /// `nil` when the mutation has no action-containment state to evaluate: a
  /// non-action target, a `delete`/convert (a tombstone has no containment; a
  /// convert derives its snapshot from the shared mapping, which preserves the
  /// invariant by construction — a top-level project converts to a *Triage*
  /// action), or a `setFields` against an action the caller hasn't materialized
  /// (left to the existence pass — there is nothing to overlay the changes onto).
  ///
  /// This is the single derivation both ``containmentReason(_:currentAction:parentStatus:)``
  /// and ``referencedActionParent(_:currentAction:)`` read, so the resulting-state
  /// rule can never disagree between the two.
  private static func resultingActionState(_ mutation: Mutation, currentAction: ActionContainment?)
    -> (status: ActionStatusCategory, parent: ActionParent?)?
  {
    guard mutation.entityKind == .action else { return nil }
    switch mutation.operation {
    case .createAction(let action): return (action.status, action.parent)

    case .setFields(let changes):
      guard let currentAction else { return nil }
      var status = currentAction.status
      var parent = currentAction.parent
      for change in changes {
        // Route through the projection so a future action field is
        // compiler-flagged here: does it affect containment or not?
        guard case .action(let field) = change.routed else { continue }
        switch field {
        case .status(let value): status = value
        case .parent(let value): parent = value
        case .title, .priority, .dueDate, .deferDate, .plannedDate, .timeAvailable, .energy:
          continue
        }
      }
      return (status, parent)

    case .createProject, .createArea, .createTag, .createTagMembership, .createEnergyOption,
      .createBlocksLink, .createRelatesToLink, .delete, .convertToProject, .convertToAction:
      return nil
    }
  }

  /// The container an action write would file its target under **and** whose
  /// liveness the containment pass will check — i.e. the resulting parent when
  /// the mutation leaves the action non-Triage and parented (FU-02). `nil`
  /// whenever no live-parent check applies (a Triage or parentless result, or a
  /// non-action mutation), so a fold backed by a database can prefetch a status
  /// for precisely the one node ``containmentReason(_:currentAction:parentStatus:)``
  /// consults and issue no query at all otherwise.
  public static func referencedActionParent(_ mutation: Mutation, currentAction: ActionContainment?)
    -> ContainerNode?
  {
    guard let resulting = resultingActionState(mutation, currentAction: currentAction),
      resulting.status != .triage, let parent = resulting.parent
    else { return nil }
    return ContainerNode(parent)
  }

  /// The containment-cycle verdict (PRD §8.1/§8.10, JB-277): `nil` unless
  /// `mutation` would make its own target an ancestor of itself in the
  /// project/area containment graph, in which case ``MutationRejectionReason/cycle``.
  ///
  /// Only a `createProject`/`createArea`, or a `setFields` that writes
  /// ``FieldChange/projectParent(_:)``/``FieldChange/areaParent(_:)``, can
  /// introduce a parent edge between containers — see ``containerEdit(_:)``.
  /// Every other mutation (including every action write: actions are leaves
  /// and can never be a parent, so an action's own `parent` field can never
  /// create a cycle *among containers*) is `nil` here without consulting
  /// `containerParent` at all.
  ///
  /// `containerParent` is the caller's materialized "what is this node's
  /// current parent" lookup (an in-memory dictionary read, a SQLite row fetch,
  /// or a prefetched Postgres map — see the call sites in
  /// `InMemoryMutationStore`/`PostgresMutationStore`/`DatabaseClient`), so the
  /// identical walk below runs unchanged against whatever a store already has
  /// materialized. This is the same rule the optimistic client write and the
  /// server reconcile both call (PRD §8.10): a mutation that is locally
  /// cycle-free can still close a loop once checked against a materialized
  /// state that has since moved (the concurrent-reconcile case).
  ///
  /// The walk starts at the *proposed* parent (not the target itself, so a
  /// mutation that only ever touches a leaf field never allocates a `seen`
  /// set) and climbs one ancestor at a time. Finding the target again means
  /// this mutation would close a loop — including the trivial case where the
  /// proposed parent *is* the target (self-parent, caught on the first
  /// iteration with no lookup at all). A `seen` set — not a fixed depth limit
  /// — bounds the walk: revisiting a node that isn't the target means the
  /// *stored* graph already contains a cycle this mutation didn't create (a
  /// state that should never arise, since this same rule guards every write
  /// that could have produced it), and the walk stops rather than loop
  /// forever, reporting no cycle since this mutation isn't the cause.
  ///
  /// `currentAction` supplies the source action's live parent for a
  /// `convertToProject`: a convert carries no payload, so the container it
  /// re-materializes as inherits the parent the source action currently has,
  /// and that inherited edge is what the walk must inspect to catch a convert
  /// that would close a loop (FU-03). It is unused for every other mutation and
  /// may be omitted.
  public static func cycleReason(
    _ mutation: Mutation, currentAction: ActionContainment? = nil,
    containerParent: (ContainerNode) -> ContainerNode?
  ) -> MutationRejectionReason? {
    guard let edit = containerEdit(mutation, currentAction: currentAction) else { return nil }

    var seen: Set<ContainerNode> = []
    var current = edit.proposedParent
    while let node = current {
      if node == edit.target { return .cycle }
      guard seen.insert(node).inserted else { return nil }
      current = containerParent(node)
    }
    return nil
  }

  /// The containment edge `mutation` proposes, if any: the container it
  /// targets and the container it would be parented under. `nil` when the
  /// mutation cannot write a container's parent field at all — every action
  /// mutation, a `delete`, a coefficient write, or a `setFields` batch that
  /// never touches `projectParent`/`areaParent`.
  private static func containerEdit(_ mutation: Mutation, currentAction: ActionContainment?) -> (
    target: ContainerNode, proposedParent: ContainerNode?
  )? {
    switch mutation.operation {
    case .createProject(let project):
      guard mutation.entityKind == .project else { return nil }
      return (
        .project(EntityID(rawValue: mutation.entityID)), project.parent.map(ContainerNode.init)
      )

    case .createArea(let area):
      guard mutation.entityKind == .area else { return nil }
      return (.area(EntityID(rawValue: mutation.entityID)), area.parent.map(ContainerNode.area))

    case .setFields(let changes):
      // The first parent write is the *only* parent write in any batch that
      // reaches this pass: ``malformedReason(_:)`` runs first everywhere this
      // walk does and rejects a batch writing the same field twice, so the
      // walk can never be checking a parent the folds won't apply (FU-11).
      switch mutation.entityKind {
      case .project:
        for change in changes {
          guard case .projectParent(let value) = change else { continue }
          return (.project(EntityID(rawValue: mutation.entityID)), value.map(ContainerNode.init))
        }
        return nil

      case .area:
        for change in changes {
          guard case .areaParent(let value) = change else { continue }
          return (.area(EntityID(rawValue: mutation.entityID)), value.map(ContainerNode.area))
        }
        return nil

      case .action, .coefficientConfig, .tag, .tagMembership, .energyOption, .blocksLink,
        .relatesToLink:
        // Actions are leaves (an action's `parent` field can never create a
        // cycle among containers); the coefficient config, tags,
        // tag-membership rows, energy options, and blocks/relates-to links
        // have no containment at all.
        return nil
      }

    case .createAction, .createTag, .createTagMembership, .createEnergyOption, .createBlocksLink,
      .createRelatesToLink, .delete:
      return nil

    case .convertToProject:
      // A convert carries no payload: the project it re-materializes as
      // inherits the parent the source action currently has (FU-03). That
      // inherited edge *can* close a loop — a prior `convertToAction` may have
      // left the action filed under a project that itself descends from this
      // id — so the walk must inspect it, mapping the source action's
      // ``ActionParent`` case-wise to the ``ContainerNode`` the new project
      // will carry (mirroring ``SharedModels/Project/init(converting:)``).
      guard mutation.entityKind == .action else { return nil }
      return (
        .project(EntityID(rawValue: mutation.entityID)),
        currentAction?.parent.map(ContainerNode.init)
      )

    case .convertToAction:
      // The result is a leaf action, which can never be another entity's
      // parent, so it introduces no container edge a walk could inspect —
      // orphaning of its former children is the ``orphanReason(_:hasLiveChildren:)``
      // pass's concern, not this one's.
      return nil
    }
  }

  /// The FU-03 orphan verdict: `nil` unless `mutation` is a `convertToAction`
  /// whose target still holds live children, in which case
  /// ``MutationRejectionReason/wouldOrphanChildren``.
  ///
  /// A `convertToAction` removes the project's container node — an action is a
  /// leaf — so any live action or sub-project still filed under it would be left
  /// pointing at a parent that no longer exists as a container. Until §8.10's
  /// cascade-delete lands (P16), the convert is refused rather than silently
  /// orphaning them. Only projects can be an action-converted source *and* a
  /// parent endpoint, so the one node checked is `.project(entityID)`; areas
  /// nest only under areas and never convert, so they never reach here.
  ///
  /// `hasLiveChildren` is the caller's materialized "does this container still
  /// hold a live child" lookup (an in-memory scan of the reference projection, a
  /// SQLite `EXISTS`, or a Postgres `EXISTS` — see the call sites in
  /// `InMemoryMutationStore`/`PostgresMutationStore`/`DatabaseClient`), so the
  /// identical rule runs against whatever a store already has materialized.
  public static func orphanReason(_ mutation: Mutation, hasLiveChildren: (ContainerNode) -> Bool)
    -> MutationRejectionReason?
  {
    guard case .convertToAction = mutation.operation, mutation.entityKind == .project else {
      return nil
    }
    return hasLiveChildren(.project(EntityID(rawValue: mutation.entityID)))
      ? .wouldOrphanChildren : nil
  }

  /// The well-formedness verdict: `nil` unless the operation is structurally
  /// invalid for its envelope's kind, or a `setFields` batch writes the same
  /// field more than once, in which case ``MutationRejectionReason/malformedOperation``.
  ///
  /// Public so the client's optimistic write can refuse a malformed mutation
  /// up front with the identical rule the server applies at reconcile — the
  /// same reasoning as the containment/cycle/orphan passes. It is pure (no
  /// materialized-state lookups), so a call site needs no closures.
  ///
  /// The duplicate-field rule exists because ``FieldChange/fieldKey`` is the
  /// granularity at which last-writer-wins resolves *between* mutations;
  /// within one batch a repeated key has no defined winner, so rather than
  /// silently picking one (and risking validators and folds picking
  /// differently — FU-11) the batch is refused outright. Downstream passes
  /// (``cycleReason(_:currentAction:containerParent:)`` in particular) may
  /// therefore assume a surviving batch writes each field at most once.
  public static func malformedReason(_ mutation: Mutation) -> MutationRejectionReason? {
    switch mutation.operation {
    case .createAction: return mutation.entityKind == .action ? nil : .malformedOperation
    case .createProject: return mutation.entityKind == .project ? nil : .malformedOperation
    case .createArea: return mutation.entityKind == .area ? nil : .malformedOperation
    case .createTag: return mutation.entityKind == .tag ? nil : .malformedOperation
    case .createTagMembership:
      return mutation.entityKind == .tagMembership ? nil : .malformedOperation
    case .createEnergyOption:
      return mutation.entityKind == .energyOption ? nil : .malformedOperation
    case .createBlocksLink: return mutation.entityKind == .blocksLink ? nil : .malformedOperation
    case .createRelatesToLink:
      return mutation.entityKind == .relatesToLink ? nil : .malformedOperation

    // A convert names its *source* kind (§8.4, JB-278): only an action can
    // become a project, and only a project can become an action.
    case .convertToProject: return mutation.entityKind == .action ? nil : .malformedOperation
    case .convertToAction: return mutation.entityKind == .project ? nil : .malformedOperation

    case .delete:
      // Every kind with a create lifecycle can be tombstoned; the singleton
      // coefficient config cannot.
      switch mutation.entityKind {
      case .action, .project, .area, .tag, .tagMembership, .energyOption, .blocksLink,
        .relatesToLink:
        return nil
      case .coefficientConfig: return .malformedOperation
      }

    case .setFields(let changes):
      // A set-fields op is well-formed only when every field it writes belongs
      // to the entity kind the envelope targets. A coefficient write against an
      // action, or a project field against an area, is malformed.
      guard changes.allSatisfy({ $0.owningKind == mutation.entityKind }) else {
        return .malformedOperation
      }
      // ...and when it writes each field at most once. Kind-homogeneity above
      // makes the bare `fieldKey` unambiguous here (the keys deliberately
      // repeat across kinds — "title" is action, project, *and* area).
      var seen: Set<String> = []
      for change in changes where !seen.insert(change.fieldKey).inserted {
        return .malformedOperation
      }
      return nil
    }
  }
}
