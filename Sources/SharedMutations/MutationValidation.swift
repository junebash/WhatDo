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
  /// The mutation references a non-live entity (PRD §8.10). Three sources,
  /// same verdict:
  /// - It *targets* an entity the server has already tombstoned.
  /// - For a non-Triage action write, it files (or leaves) the action under a
  ///   **parent** container that is not live: a tombstoned parent
  ///   (re-parenting under a deleted subtree) always, or — under
  ///   authoritative server validation only (`rejectAbsentParent`) — a parent
  ///   the folder has never seen at all.
  /// - It mints a **fresh** reference naming a tombstoned entity — a
  ///   `createTagMembership`/`createBlocksLink`/`createRelatesToLink` whose
  ///   endpoint is dead, or a `setFields` writing ``FieldChange/energy(_:)``
  ///   to a tombstoned option (DO-113, see
  ///   ``referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``)
  ///   — or, under authoritative server validation only
  ///   (`rejectAbsentReference`), one the folder has never seen at all.
  ///
  /// All three are references to a dead or dangling entity.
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

  /// Applying the mutation would close a cycle in the **combined** graph of
  /// containment **and** `blocks` edges (PRD §8.1/§8.10) — a permanent deadlock
  /// that is rejected identically whichever edge kind closes it. Two sources,
  /// same verdict:
  /// - **Containment** (JB-277): the target made its own ancestor — e.g. a
  ///   project reparented under one of its own sub-projects, or an area nested
  ///   under one of its own descendant areas. See
  ///   ``MutationValidation/cycleReason(_:currentAction:containerParent:)``.
  /// - **Blocks** (DO-87/DO-50): a `blocks` edge (or a re-parent seen *through*
  ///   existing `blocks` edges) that leaves some entity transitively blocked on
  ///   itself — a `blocks` cycle is a permanent deadlock, every node in it
  ///   unavailable forever (§8.5), so it is treated exactly like a containment
  ///   cycle. See ``MutationValidation/blocksCycleReason(_:liveBlocksLinks:containmentParent:)``.
  case cycle

  /// A `convertToAction` (§8.4, FU-03) would strip the container node the entity
  /// occupied while still a project, orphaning every live action or sub-project
  /// filed under it into a dangling parent edge. Until §8.10's cascade-delete is
  /// implemented (P16), such a convert is refused rather than silently orphaning
  /// its children. See ``MutationValidation/orphanReason(_:hasLiveChildren:)``.
  case wouldOrphanChildren

  /// A `projectStatus`/`areaStatus` write would move the target into a terminal
  /// category (Done/Cancelled for a project, Retired for an area) while it
  /// still has a live, non-terminal descendant (PRD §8.4, DO-39): "a container
  /// cannot move to a terminal status... while it has non-terminal descendants;
  /// the user must resolve them first." Unlike ``wouldOrphanChildren`` (refused
  /// outright, no escape hatch yet), the PRD pairs this rejection with an
  /// explicit UX escape hatch — a one-tap "Cancel remaining N" bulk resolve
  /// (``SharedMutations/CascadeResolution``) — so the rejection is the norm, not
  /// a dead end. See ``MutationValidation/terminalDescendantsReason(_:hasNonTerminalDescendant:)``.
  case terminalRequiresResolvedDescendants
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

  /// The raw entity id this node names, regardless of which kind it is — the
  /// identity the combined containment+blocks cycle walk (DO-87) compares on,
  /// so a containment ancestor and a blocks endpoint at the same id match
  /// without threading their (project vs area vs action) kind through the walk.
  public var id: UUID {
    switch self {
    case .project(let id): return id.rawValue
    case .area(let id): return id.rawValue
    }
  }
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
  ///
  /// `liveBlocksLinks` and `containmentParent` feed the combined containment +
  /// `blocks` cycle pass (DO-87/DO-50, see ``blocksCycleReason(_:liveBlocksLinks:containmentParent:)``):
  /// the caller's live `blocks` link rows and a raw-id containment-parent lookup.
  /// Both default to empty/permissive, so a caller that hasn't threaded the
  /// blocks graph through catches only the trivial self-block and keeps today's
  /// result; a store that has folds them in for the full check. They are read
  /// only for the two mutations that can close a blocks cycle — a
  /// `createBlocksLink` or an action/project re-parent — and ignored otherwise.
  ///
  /// `hasNonTerminalDescendant` feeds the terminal-descendants pass (PRD §8.4,
  /// DO-39, see ``terminalDescendantsReason(_:hasNonTerminalDescendant:)``): the
  /// caller's "does this container still have a live, non-terminal descendant"
  /// lookup for the one node ``terminalTransitionNode(_:)`` names. Defaults to
  /// permissive `false`, so a caller that hasn't threaded a real descendant walk
  /// through still compiles and keeps the pre-DO-39 (unchecked) result.
  ///
  /// `referencedStatus` and `rejectAbsentReference` feed the reference-integrity
  /// pass (DO-113/DO-18, see
  /// ``referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``):
  /// the caller's materialized status lookup for the entities a
  /// `createTagMembership`/`createBlocksLink`/`createRelatesToLink`/energy
  /// write names, keyed by `(EntityKind, UUID)` since a membership's two
  /// endpoints are of *different* kinds. `referencedStatus` defaults to
  /// permissive "everything referenced is live" and `rejectAbsentReference`
  /// defaults to `false`, so a caller that hasn't threaded a real lookup
  /// through still compiles and keeps the pre-DO-113 (unchecked) result; the
  /// two server stores set `rejectAbsentReference` the same way they set
  /// `rejectAbsentParent` — a reference the server has never seen must never
  /// be sequenced.
  public static func reject(
    _ mutation: Mutation,
    targetStatus: EntityStatus,
    currentAction: ActionContainment? = nil,
    foreignStatus: (EntityKind) -> EntityStatus = { _ in .unknown },
    containerParent: (ContainerNode) -> ContainerNode? = { _ in nil },
    parentStatus: (ContainerNode) -> EntityStatus = { _ in .live },
    rejectAbsentParent: Bool = false,
    hasLiveChildren: (ContainerNode) -> Bool = { _ in false },
    liveBlocksLinks: [BlocksLink] = [],
    containmentParent: (UUID) -> ContainerNode? = { _ in nil },
    hasNonTerminalDescendant: (ContainerNode) -> Bool = { _ in false },
    referencedStatus: (EntityKind, UUID) -> EntityStatus = { _, _ in .live },
    rejectAbsentReference: Bool = false
  ) -> MutationRejectionReason? {
    if let malformed = malformedReason(mutation) { return malformed }
    if let existence = existenceReason(mutation, targetStatus: targetStatus) { return existence }
    if let kindConflict = kindOccupancyReason(mutation, foreignStatus: foreignStatus) {
      return kindConflict
    }
    if let referenceIntegrity = referenceIntegrityReason(
      mutation,
      referencedStatus: referencedStatus,
      rejectAbsentReference: rejectAbsentReference
    ) {
      return referenceIntegrity
    }
    if let containment = containmentReason(
      mutation,
      currentAction: currentAction,
      parentStatus: parentStatus,
      rejectAbsentParent: rejectAbsentParent
    ) {
      return containment
    }
    if let cycle = cycleReason(
      mutation,
      currentAction: currentAction,
      containerParent: containerParent
    ) {
      return cycle
    }
    if let blocksCycle = blocksCycleReason(
      mutation,
      liveBlocksLinks: liveBlocksLinks,
      containmentParent: containmentParent
    ) {
      return blocksCycle
    }
    if let orphan = orphanReason(mutation, hasLiveChildren: hasLiveChildren) { return orphan }
    return terminalDescendantsReason(mutation, hasNonTerminalDescendant: hasNonTerminalDescendant)
  }

  /// The lifecycle (existence/tombstone) verdict, independent of containment: a
  /// write to a tombstoned entity is terminal, and a non-create write to an
  /// entity the server has never seen is orphaned.
  private static func existenceReason(
    _ mutation: Mutation,
    targetStatus: EntityStatus
  ) -> MutationRejectionReason? {
    switch mutation.entityKind {
    case .coefficientConfig:
      // The coefficient config is a single, implicit, always-live entity — it
      // has no create/delete lifecycle, so existence checks don't apply.
      return nil

    case .action, .project, .area, .tag, .energyOption, .preset:
      // Actions, projects, areas, tags, energy options, and presets all share
      // the same create/delete lifecycle: a write to a tombstoned entity is
      // terminal — including a second delete, which is rejected exactly like
      // any other write to a dead entity.
      switch targetStatus {
      case .tombstoned: return .tombstonedReference
      case .unknown:
        switch mutation.operation {
        case .createAction, .createProject, .createArea, .createTag, .createEnergyOption,
          .createPreset:
          return nil
        case .setFields, .delete, .convertToProject, .convertToAction: return .unknownEntity
        case .createTagMembership, .createBlocksLink, .createRelatesToLink: return .unknownEntity
        }
      case .live:
        // A create at an already-*live* id is *accepted*, not rejected — and
        // this is deliberate (DO-114). The only way a keyed create reaches a
        // live id is a well-known-id seeding race; the create-fold folds it as
        // a no-op (first-create-wins, see
        // ``WorldState/applyCreate(_:entityID:)-(Preset,_)``). Rejecting it
        // here instead would roll back the offline seeder's optimistic write
        // and surface a spurious error, even though the converged state is
        // identical. Accept-and-no-op lets the seeder converge silently. (A
        // *foreign*-kind live occupant is a different matter — that is
        // ``kindConflict``, caught by ``kindOccupancyReason(_:foreignStatus:)``
        // in the next pass.)
        return nil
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
      // optimistic write and surface a spurious "references an item that's no
      // longer available" error, even though the next pull would show the same
      // converged state
      // (SyncEngine's `didRollBack`/`rejectionMessage`). Every other write
      // against a tombstoned row (there is none for these kinds — no
      // `setFields` exists) remains terminal exactly like the shared arm
      // above.
      switch targetStatus {
      case .tombstoned:
        switch mutation.operation {
        case .delete: return nil
        case .createTagMembership, .createBlocksLink, .createRelatesToLink, .createAction,
          .createProject, .createArea, .createTag, .createEnergyOption, .createPreset, .setFields,
          .convertToProject, .convertToAction:
          return .tombstonedReference
        }
      case .unknown:
        switch mutation.operation {
        case .createTagMembership, .createBlocksLink, .createRelatesToLink: return nil
        case .createAction, .createProject, .createArea, .createTag, .createEnergyOption,
          .createPreset, .setFields, .delete, .convertToProject, .convertToAction:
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
    // Tags, tag-membership rows, energy options, blocks/relates-to links, and
    // presets mint freshly-generated ids with no shared id-space or convert
    // path with any other kind (unlike action/project/area, which alias ids
    // across a kind-conversion), so there is no foreign kind whose occupancy
    // at the same id could ever matter (DO-53, DO-52, DO-51, DO-35).
    case .createTag, .createTagMembership, .createEnergyOption, .createBlocksLink,
      .createRelatesToLink, .createPreset:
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
    _ mutation: Mutation,
    foreignStatus: (EntityKind) -> EntityStatus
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
      .createRelatesToLink, .createPreset, .setFields, .delete:
      return nil
    }
  }

  // MARK: - Reference integrity (DO-113/DO-18)

  /// The DO-113/DO-18 reference-integrity verdict: `nil` unless `mutation`
  /// mints a **fresh** reference — a `createTagMembership`/`createBlocksLink`/
  /// `createRelatesToLink`'s endpoint, or a `setFields` writing
  /// ``FieldChange/energy(_:)`` — naming an entity that is already
  /// tombstoned, in which case ``MutationRejectionReason/tombstonedReference``:
  /// the identical reason a containment write to a dead parent earns
  /// (``containmentReason(_:currentAction:parentStatus:rejectAbsentParent:)``),
  /// because §8.10's "no reference to a dead entity" rule applies uniformly
  /// across every reference shape, not just containment's `parent` field.
  ///
  /// This is the **create-side** half of DO-113's two-sided decision (see
  /// ``ReferenceCascade``'s doc for the full contract): a delete cascades to
  /// clean up references that already existed at the time it ran, but it
  /// cannot see a reference minted *after* it — e.g. two devices racing a tag
  /// delete against a concurrent tag-and-write on a different device, ordered
  /// delete-then-create at reconcile. Only a reject at the create itself
  /// closes that race; a cascade re-run after the fact would have to notice
  /// and revert someone else's already-accepted write, which nothing else in
  /// this model ever does.
  ///
  /// `referencedStatus` is the caller's materialized "is this entity live"
  /// lookup, keyed by `(EntityKind, UUID)` — a membership's two endpoints are
  /// of *different* kinds, so (unlike `parentStatus`'s single `ContainerNode`
  /// lookup) the kind must travel with the id. Consulted only for the
  /// entities ``referencedEntities(_:)`` names — every other mutation issues
  /// no lookup at all. `rejectAbsentReference` mirrors `rejectAbsentParent`:
  /// promotes an *absent* (`.unknown`) reference from tolerated to rejected,
  /// set by the two server stores (a reference the server has never seen must
  /// never be sequenced) but left permissive by default so the client
  /// tolerates a reference to an entity that simply hasn't synced to this
  /// device yet.
  public static func referenceIntegrityReason(
    _ mutation: Mutation,
    referencedStatus: (EntityKind, UUID) -> EntityStatus = { _, _ in .live },
    rejectAbsentReference: Bool = false
  ) -> MutationRejectionReason? {
    for reference in referencedEntities(mutation) {
      switch referencedStatus(reference.kind, reference.id) {
      case .tombstoned: return .tombstonedReference
      case .unknown where rejectAbsentReference: return .tombstonedReference
      case .live, .unknown: continue
      }
    }
    return nil
  }

  /// Every entity `mutation` names as a live **reference** — as opposed to
  /// the entity it *targets* (``Mutation/entityID``/``Mutation/entityKind``),
  /// which the existence pass (``existenceReason(_:targetStatus:)``) already
  /// covers. The lookup set ``referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``
  /// checks, and the set a store prefetches instead of a naive per-mutation
  /// scan (mirroring ``relevantForeignKinds(_:)``'s role for the kind-occupancy
  /// pass). Empty for every mutation that references nothing outside itself —
  /// which is most of them: a plain `setFields` batch that doesn't touch
  /// `energy`, a delete, a convert, or a create whose payload names no other
  /// entity.
  public static func referencedEntities(_ mutation: Mutation) -> [(kind: EntityKind, id: UUID)] {
    switch mutation.operation {
    case .createTagMembership(let membership):
      return [(.action, membership.actionID.rawValue), (.tag, membership.tagID.rawValue)]

    case .createBlocksLink(let link):
      return [blocksEndpointReference(link.from), blocksEndpointReference(link.to)]

    case .createRelatesToLink(let link):
      return [relatesToEndpointReference(link.from), relatesToEndpointReference(link.to)]

    case .setFields(let changes):
      guard mutation.entityKind == .action else { return [] }
      for change in changes {
        guard case .energy(let optionID) = change, let optionID else { continue }
        return [(.energyOption, optionID.rawValue)]
      }
      return []

    case .createAction, .createProject, .createArea, .createTag, .createEnergyOption, .createPreset,
      .delete, .convertToProject, .convertToAction:
      return []
    }
  }

  private static func blocksEndpointReference(
    _ endpoint: BlocksEndpoint
  ) -> (kind: EntityKind, id: UUID) {
    switch endpoint {
    case .project(let id): return (.project, id.rawValue)
    case .action(let id): return (.action, id.rawValue)
    }
  }

  private static func relatesToEndpointReference(
    _ endpoint: RelatesToEndpoint
  ) -> (kind: EntityKind, id: UUID) {
    switch endpoint {
    case .area(let id): return (.area, id.rawValue)
    case .project(let id): return (.project, id.rawValue)
    case .action(let id): return (.action, id.rawValue)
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
    _ mutation: Mutation,
    currentAction: ActionContainment?,
    parentStatus: (ContainerNode) -> EntityStatus = { _ in .live },
    rejectAbsentParent: Bool = false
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
  private static func resultingActionState(
    _ mutation: Mutation,
    currentAction: ActionContainment?
  ) -> (status: ActionStatusCategory, parent: ActionParent?)? {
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
        case .title, .notes, .priority, .dueDate, .deferDate, .plannedDate, .timeAvailable, .energy:
          continue
        }
      }
      return (status, parent)

    case .createProject, .createArea, .createTag, .createTagMembership, .createEnergyOption,
      .createBlocksLink, .createRelatesToLink, .createPreset, .delete, .convertToProject,
      .convertToAction:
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
  public static func referencedActionParent(
    _ mutation: Mutation,
    currentAction: ActionContainment?
  ) -> ContainerNode? {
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
    _ mutation: Mutation,
    currentAction: ActionContainment? = nil,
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
  private static func containerEdit(
    _ mutation: Mutation,
    currentAction: ActionContainment?
  ) -> (target: ContainerNode, proposedParent: ContainerNode?)? {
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
        .relatesToLink, .preset:
        // Actions are leaves (an action's `parent` field can never create a
        // cycle among containers); the coefficient config, tags,
        // tag-membership rows, energy options, blocks/relates-to links, and
        // presets have no containment at all.
        return nil
      }

    case .createAction, .createTag, .createTagMembership, .createEnergyOption, .createBlocksLink,
      .createRelatesToLink, .createPreset, .delete:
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

  // MARK: - Combined containment + blocks cycle detection (DO-87, DO-50)

  /// The combined-graph cycle verdict (PRD §8.1/§8.5/§8.10): `nil` unless
  /// `mutation` would close a cycle once **containment and `blocks` edges are
  /// considered together**, in which case ``MutationRejectionReason/cycle`` —
  /// the identical reason a pure containment cycle earns, because a `blocks`
  /// cycle is a permanent deadlock (every node in it unavailable forever, §8.5)
  /// and so must be rejected exactly the same way.
  ///
  /// ## The graph model
  ///
  /// A `blocks(B, C)` link means *C is unavailable until B completes* (§8.5).
  /// Two containment propagations both follow from that single semantics and
  /// both are load-bearing here:
  ///
  /// - **Blocking rolls *down*** (§8.5, "this one task blocks the rest"): if B
  ///   blocks a container C, every descendant of C is blocked too — you express
  ///   "one task blocks a whole project" as a single `Action → Project` edge.
  /// - **Completion rolls *up***: C waits until B *and everything under B* has
  ///   completed, because a container isn't done until its contents are — an
  ///   action blocked by a project is transitively blocked by everything under
  ///   that project.
  ///
  /// So the true deadlock ("waits-for") relation is: `u` waits for `v` iff some
  /// link `blocks(B, C)` has `u ∈ subtree(C)` **and** `v ∈ subtree(B)`, where
  /// `subtree(·)` is the containment descendants-or-self set. A deadlock is a
  /// cycle in that relation. This is a genuinely different graph shape from the
  /// containment parent-walk — `blocks` edges are arbitrary cross-links, and the
  /// deadlock flows through containment on *both* endpoints.
  ///
  /// ## Why the link-condensation formulation (designed twice)
  ///
  /// Formulation A — an explicit node-level product graph (entity × {ascend,
  /// descend} phases, or a reachability that follows children *down* and
  /// blockers-of-ancestors *up*) — is correct but needs a *downward* `children`
  /// lookup (an awkward reverse query for a SQL store), a larger graph, and an
  /// error-prone phase state machine to keep pure-containment (non-`blocks`)
  /// 2-cycles from being falsely reported.
  ///
  /// Formulation B (**chosen**) contracts the relation onto the links
  /// themselves. Nodes are the live `blocks` links; there is an edge `Lᵢ → Lⱼ`
  /// iff `subtree(blockerᵢ) ∩ subtree(blockedⱼ) ≠ ∅`. This condensation is
  /// *exact*: an R-cycle `u₁→…→uₖ→u₁` forces `u_{i+1} ∈ subtree(Bᵢ) ∩
  /// subtree(C_{i+1})`, giving a link-graph cycle; conversely a link-graph cycle
  /// picks one node from each nonempty intersection to rebuild an R-cycle. A
  /// single link is a self-loop iff `subtree(B) ∩ subtree(C) ≠ ∅` (self-block,
  /// blocking your own ancestor, or blocking your own descendant).
  ///
  /// The decisive simplification: single-parent containment is a **forest**, so
  /// two descendants-or-self sets intersect iff one root is an ancestor-or-self
  /// of the other. Every edge test is therefore two *upward* ancestor walks —
  /// the same direction (and the same `containmentParent` lookup) the store
  /// already serves — and **no descendant lookup is ever needed**.
  ///
  /// ## What triggers the check, and re-parents
  ///
  /// Only a `createBlocksLink` or an action/project re-parent can close a blocks
  /// cycle (see ``blocksCycleEdit(_:)``). A re-parent is handled by resolving the
  /// moved node's parent to its *proposed* new parent while every other node
  /// keeps its stored parent — so a re-parent that closes a cycle *only* because
  /// of an existing `blocks` edge is caught. Area re-parents are skipped: an area
  /// parent is area-only and no `blocks` endpoint is an area, so no ancestor test
  /// between two block endpoints can ever flip. `createProject`/`createArea`
  /// (brand-new, empty container) and `convert` (containment unchanged, no new
  /// link) likewise cannot close a blocks cycle.
  ///
  /// ## Robustness and complexity
  ///
  /// Every ancestor walk is bounded by an inserted-set guard, so a corrupt
  /// stored containment cycle the mutation didn't create terminates the walk
  /// rather than hanging it (mirroring ``cycleReason(_:currentAction:containerParent:)``).
  /// Parents are resolved **by raw id**, so a stale endpoint kind (a link minted
  /// against `.action(x)` before `x` converted to a project) still resolves to
  /// whatever is live at that id. The *detection* only visits links reachable
  /// from the *changed* links (the new link, or those with an endpoint under the
  /// moved target), and only reports a cycle that actually passes through a
  /// changed link — so an unrelated stray cycle is never blamed on this mutation,
  /// and the traversal is bounded by the affected subgraph, not the whole graph.
  ///
  /// Two distinct costs, both small in practice (L = live-link count, D =
  /// containment depth):
  /// - **Detection here**: a `createBlocksLink` is one seed, `O(L · D)`. A
  ///   re-parent seeds every link with an endpoint at-or-below the moved target
  ///   (up to `L` seeds), so `O(L² · D)` worst case; the `ancestorsOrSelf` cache
  ///   keeps each walk from repeating.
  /// - **The store's prefetch** (see `mayCloseBlocksCycle`): a triggering
  ///   mutation reads *all* live links and the *whole* containment-parent map
  ///   once — world-bounded, not subgraph-bounded — because the synchronous walk
  ///   can't issue its own queries. That is the same tradeoff the containment
  ///   cycle pass already makes with `containerParentMap`, and it is paid only on
  ///   the rare mutation that can actually close a `blocks` cycle.
  ///
  /// `liveBlocksLinks` is the caller's materialized set of live `blocks` link
  /// rows; `containmentParent` maps a raw entity id to its containment parent
  /// (resolved by whichever kind is live at that id). Both are consulted only for
  /// a triggering mutation.
  public static func blocksCycleReason(
    _ mutation: Mutation,
    liveBlocksLinks: [BlocksLink] = [],
    containmentParent: (UUID) -> ContainerNode? = { _ in nil }
  ) -> MutationRejectionReason? {
    guard let edit = blocksCycleEdit(mutation) else { return nil }

    // Working node set: for a new link, the live links plus the proposed one;
    // for a re-parent, the live links seen under the *edited* containment.
    var links = liveBlocksLinks
    if case .newLink(let link) = edit { links.append(link) }
    guard !links.isEmpty else { return nil }

    // Post-edit containment: a re-parent's target resolves to its proposed
    // parent, every other node to its stored parent. Keyed on the raw id so a
    // stale endpoint kind resolves by what is live, not by the label.
    func parentOf(_ id: UUID) -> ContainerNode? {
      if case .reparent(let target, let proposedParent) = edit, id == target {
        return proposedParent
      }
      return containmentParent(id)
    }

    // Ancestors-or-self of an entity id, memoized. The result set doubles as the
    // visited guard: a parent already present (a self-parent or a longer corrupt
    // stored loop) stops the climb, so the walk always terminates.
    var ancestorCache: [UUID: Set<UUID>] = [:]
    func ancestorsOrSelf(of id: UUID) -> Set<UUID> {
      if let cached = ancestorCache[id] { return cached }
      var result: Set<UUID> = [id]
      var current = parentOf(id)
      while let node = current {
        guard result.insert(node.id).inserted else { break }
        current = parentOf(node.id)
      }
      ancestorCache[id] = result
      return result
    }

    // Link-condensation edge Lᵢ → Lⱼ: the blocker subtree of `i` meets the
    // blocked subtree of `j`, i.e. (forest lemma) one root is an ancestor-or-self
    // of the other. `from` is the blocker, `to` is the blocked (see BlocksLink).
    func meets(_ i: Int, _ j: Int) -> Bool {
      let blocker = links[i].from.id
      let blocked = links[j].to.id
      return ancestorsOrSelf(of: blocked).contains(blocker)
        || ancestorsOrSelf(of: blocker).contains(blocked)
    }

    // A link is on a cycle iff it can reach itself along condensation edges.
    // Restricting the search to the *changed* links (below) means only a cycle
    // this mutation actually closes is ever reported — a pre-existing stray
    // cycle the mutation doesn't touch reaches itself but never reaches a
    // changed seed, so it isn't blamed here.
    func isOnCycle(_ seed: Int) -> Bool {
      var stack = links.indices.filter { meets(seed, $0) }
      var visited: Set<Int> = []
      while let node = stack.popLast() {
        if node == seed { return true }
        guard visited.insert(node).inserted else { continue }
        for next in links.indices where meets(node, next) { stack.append(next) }
      }
      return false
    }

    // The links the edit changed — the only ones a newly-closed cycle can pass
    // through. A new link is itself the change. A re-parent's new condensation
    // edges all involve an endpoint that now sits under the moved target, so any
    // link with `target` among an endpoint's ancestors-or-self is a candidate.
    let changed: [Int]
    switch edit {
    case .newLink: changed = [links.count - 1]
    case .reparent(let target, _):
      changed = links.indices.filter { i in
        ancestorsOrSelf(of: links[i].from.id).contains(target)
          || ancestorsOrSelf(of: links[i].to.id).contains(target)
      }
    }

    return changed.contains(where: isOnCycle) ? .cycle : nil
  }

  /// The blocks-cycle edit `mutation` proposes, if any — the single place that
  /// decides which mutations can close a `blocks` cycle (see
  /// ``blocksCycleReason(_:liveBlocksLinks:containmentParent:)``). `nil` for
  /// every mutation that provably cannot.
  private enum BlocksCycleEdit {
    /// A brand-new `blocks` link being created.
    case newLink(BlocksLink)
    /// A container/action re-parent: the moved entity's id and its proposed new
    /// parent (`nil` = moved to the top level).
    case reparent(target: UUID, proposedParent: ContainerNode?)
  }

  private static func blocksCycleEdit(_ mutation: Mutation) -> BlocksCycleEdit? {
    switch mutation.operation {
    case .createBlocksLink(let link):
      guard mutation.entityKind == .blocksLink else { return nil }
      return .newLink(link)

    case .setFields(let changes):
      // The first parent write is the only one in any surviving batch — the
      // malformed pass rejects a batch writing the same field twice (FU-11).
      switch mutation.entityKind {
      case .action:
        for change in changes {
          guard case .parent(let value) = change else { continue }
          return .reparent(target: mutation.entityID, proposedParent: value.map(ContainerNode.init))
        }
        return nil

      case .project:
        for change in changes {
          guard case .projectParent(let value) = change else { continue }
          return .reparent(target: mutation.entityID, proposedParent: value.map(ContainerNode.init))
        }
        return nil

      case .area, .coefficientConfig, .tag, .tagMembership, .energyOption, .blocksLink,
        .relatesToLink, .preset:
        // Area re-parents can't change any blocks-graph edge: an area parent is
        // area-only and no blocks endpoint is an area, so no ancestor-or-self
        // test between two block endpoints can flip. The other kinds have no
        // containment/blocks interaction at all.
        return nil
      }

    case .createAction, .createProject, .createArea, .createTag, .createTagMembership,
      .createEnergyOption, .createRelatesToLink, .createPreset, .delete, .convertToProject,
      .convertToAction:
      // createProject/createArea introduce a brand-new container with no blocks
      // links and nothing filed under it; a convert leaves containment unchanged
      // and adds no link; deletes and the other creates touch no
      // containment-or-blocks edge — none can close a blocks cycle.
      return nil
    }
  }

  /// Whether `mutation` can possibly close a combined containment + `blocks`
  /// cycle — the gate a store uses to skip prefetching the blocks graph (its
  /// live links and containment-parent map) for the vast majority of mutations
  /// that can't, exactly as the containment cycle pass gates its parent-map
  /// prefetch. Kept in lockstep with ``blocksCycleEdit(_:)`` by delegating to it.
  public static func mayCloseBlocksCycle(_ mutation: Mutation) -> Bool {
    blocksCycleEdit(mutation) != nil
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
  public static func orphanReason(
    _ mutation: Mutation,
    hasLiveChildren: (ContainerNode) -> Bool
  ) -> MutationRejectionReason? {
    guard case .convertToAction = mutation.operation, mutation.entityKind == .project else {
      return nil
    }
    return hasLiveChildren(.project(EntityID(rawValue: mutation.entityID)))
      ? .wouldOrphanChildren : nil
  }

  // MARK: - Terminal-requires-descendants-resolved (PRD §8.4, DO-39)

  /// The container node `mutation` would move into a terminal category, if
  /// any — `nil` for every mutation that cannot (an action write, since an
  /// action is a leaf with no descendants to resolve; a `createProject`/
  /// `createArea`, since a brand-new node has no descendants yet either way;
  /// any `setFields` batch that doesn't write `projectStatus`/`areaStatus`, or
  /// writes it to a *non*-terminal category).
  ///
  /// Shared by ``terminalDescendantsReason(_:hasNonTerminalDescendant:)`` (which
  /// consults it to decide whether to run the check at all) and a store's own
  /// prefetch gate (so the — comparatively expensive, see
  /// ``SharedMutations/WorldState/liveDescendants(of:)`` — descendant walk runs
  /// only for the one mutation, and one node, that could actually trigger it),
  /// mirroring how ``referencedActionParent(_:currentAction:)`` is shared
  /// between the containment pass and its own targeted prefetch.
  public static func terminalTransitionNode(_ mutation: Mutation) -> ContainerNode? {
    guard case .setFields(let changes) = mutation.operation else { return nil }
    switch mutation.entityKind {
    case .project:
      for change in changes {
        guard case .projectStatus(let value) = change else { continue }
        return value.isTerminal ? .project(EntityID(rawValue: mutation.entityID)) : nil
      }
      return nil

    case .area:
      for change in changes {
        guard case .areaStatus(let value) = change else { continue }
        return value.isTerminal ? .area(EntityID(rawValue: mutation.entityID)) : nil
      }
      return nil

    case .action, .coefficientConfig, .tag, .tagMembership, .energyOption, .blocksLink,
      .relatesToLink, .preset:
      // An action is a leaf (never a container, never has descendants); the
      // remaining kinds have no containment lifecycle at all.
      return nil
    }
  }

  /// The DO-39 terminal-descendants verdict (PRD §8.4): `nil` unless `mutation`
  /// would move a project or area into a terminal category while it still has
  /// a live, non-terminal descendant, in which case
  /// ``MutationRejectionReason/terminalRequiresResolvedDescendants``.
  ///
  /// Deliberately narrow: only a `setFields` that actually writes
  /// `projectStatus`/`areaStatus` **to a terminal value** can trigger this (see
  /// ``terminalTransitionNode(_:)``) — a write that leaves the category
  /// non-terminal, or touches an unrelated field, is `nil` here without
  /// consulting `hasNonTerminalDescendant` at all, exactly as
  /// ``cycleReason(_:currentAction:containerParent:)`` gates its own lookup on
  /// ``containerEdit(_:currentAction:)``.
  ///
  /// `hasNonTerminalDescendant` is the caller's materialized "does this
  /// container still have a live, non-terminal descendant" lookup — an
  /// in-memory ``SharedMutations/WorldState/liveDescendants(of:)`` scan, or a
  /// Postgres containment-map walk (see the call sites in
  /// `InMemoryMutationStore`/`PostgresMutationStore`) — so the identical rule
  /// runs against whatever a store already has materialized. It defaults to
  /// permissive `false`, so a caller that hasn't threaded a real descendant
  /// walk through still compiles and keeps the pre-DO-39 (unchecked) result.
  ///
  /// The escape hatch this rejection implies — "resolve the N remaining
  /// descendants, then retry" — is ``SharedMutations/CascadeResolution``, not
  /// anything here: this function only ever says yes or no to the one
  /// mutation it's handed.
  public static func terminalDescendantsReason(
    _ mutation: Mutation,
    hasNonTerminalDescendant: (ContainerNode) -> Bool = { _ in false }
  ) -> MutationRejectionReason? {
    guard let node = terminalTransitionNode(mutation) else { return nil }
    return hasNonTerminalDescendant(node) ? .terminalRequiresResolvedDescendants : nil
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
    case .createPreset: return mutation.entityKind == .preset ? nil : .malformedOperation

    // A convert names its *source* kind (§8.4, JB-278): only an action can
    // become a project, and only a project can become an action.
    case .convertToProject: return mutation.entityKind == .action ? nil : .malformedOperation
    case .convertToAction: return mutation.entityKind == .project ? nil : .malformedOperation

    case .delete:
      // Every kind with a create lifecycle can be tombstoned; the singleton
      // coefficient config cannot.
      switch mutation.entityKind {
      case .action, .project, .area, .tag, .tagMembership, .energyOption, .blocksLink,
        .relatesToLink, .preset:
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
