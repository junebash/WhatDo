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
/// ``MutationValidation/containmentReason(_:currentAction:)`` needs this to
/// resolve the *resulting* state of a `setFields` batch that changes only one of
/// status/parent — the other field is carried over from here — so the §8.4
/// "parent required unless Triage" rule can be evaluated on the post-application
/// state rather than field-by-field.
///
/// `nil` at a call site means "not a live action": a `createAction` (whose
/// snapshot is authoritative on its own), an unknown/tombstoned target, or a
/// non-action kind. Projects and areas need no snapshot — both may sit at the
/// top level (a `nil` parent is legal), and an area's parent is type-enforced to
/// be an area (`ID<Area>?`).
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
  /// The mutation targets an entity the server has already tombstoned.
  case tombstonedReference

  /// The mutation targets an entity the server has never seen (e.g. a
  /// `setFields`/`delete` against an action that was never `create`d).
  case unknownEntity

  /// The operation is invalid for the target's ``EntityKind`` (e.g. a
  /// `createAction` op against the coefficient config, or a coefficient
  /// `FieldChange` against an action).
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
  /// descendant areas. See ``MutationValidation/cycleReason(_:containerParent:)``.
  case cycle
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
  case project(ID<Project>)
  case area(ID<Area>)
}

extension ContainerNode {
  /// Narrow a ``ProjectParent`` (project-or-area) into the node it names.
  public init(_ parent: ProjectParent) {
    switch parent {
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
  /// Runs four passes, cheapest and most fundamental first: the op must be
  /// well-formed for its kind, the target must exist and not be tombstoned, the
  /// write must not break the §8.1/§8.4 containment invariant, and finally it
  /// must not close a §8.1/§8.10 containment cycle (JB-277). Every
  /// ``MutationStore`` (and the reference materializer) calls this one function,
  /// so no two folds can disagree about what a valid mutation is.
  ///
  /// `currentAction` supplies the target action's live status/parent so the
  /// containment pass can evaluate a `setFields` batch against the resulting
  /// state (see ``containmentReason(_:currentAction:)``); it is unused for every
  /// other kind and may be omitted.
  ///
  /// `containerParent` is the caller's materialized "what does this project or
  /// area currently point at" lookup, used only by the final cycle pass (see
  /// ``cycleReason(_:containerParent:)``); it defaults to "nothing has a
  /// parent", under which only the trivial self-parent cycle is ever caught, so
  /// a caller that hasn't threaded a real containment map through still gets a
  /// correct (if incomplete) answer rather than a compile error.
  public static func reject(
    _ mutation: Mutation, targetStatus: EntityStatus, currentAction: ActionContainment? = nil,
    containerParent: (ContainerNode) -> ContainerNode? = { _ in nil }
  ) -> MutationRejectionReason? {
    if let malformed = malformedOperationReason(mutation) { return malformed }
    if let existence = existenceReason(mutation, targetStatus: targetStatus) { return existence }
    if let containment = containmentReason(mutation, currentAction: currentAction) {
      return containment
    }
    return cycleReason(mutation, containerParent: containerParent)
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

    case .action, .project, .area:
      // Actions, projects, and areas share the same create/delete lifecycle.
      switch targetStatus {
      case .tombstoned: return .tombstonedReference
      case .unknown:
        switch mutation.operation {
        case .createAction, .createProject, .createArea: return nil
        case .setFields, .delete, .convertToProject, .convertToAction: return .unknownEntity
        }
      case .live: return nil
      }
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
  /// server's authoritative call), while the full ``reject(_:targetStatus:currentAction:)``
  /// runs it as its last pass — the identical containment rule at optimistic
  /// write and at server reconcile.
  ///
  /// `currentAction` is the target's live status/parent, needed to resolve the
  /// resulting state of a `setFields` that touches only one of the two fields.
  /// It is ignored for a `createAction` (whose snapshot is authoritative) and is
  /// `nil` for any non-action target: projects and areas may sit at the top
  /// level, and an area's parent is type-enforced to be an area (`ID<Area>?`), so
  /// neither kind needs a runtime containment check here.
  public static func containmentReason(_ mutation: Mutation, currentAction: ActionContainment?)
    -> MutationRejectionReason?
  {
    guard mutation.entityKind == .action else { return nil }

    let resultingStatus: ActionStatusCategory
    let resultingParent: ActionParent?
    switch mutation.operation {
    case .createAction(let action):
      resultingStatus = action.status
      resultingParent = action.parent

    case .setFields(let changes):
      // Only a live action has a resulting state to evaluate; a set-fields
      // against an action the caller hasn't materialized is left to the
      // existence pass (unknown) — there is nothing to overlay the changes onto.
      guard let currentAction else { return nil }
      var status = currentAction.status
      var parent = currentAction.parent
      for change in changes {
        switch change {
        case .status(let value): status = value
        case .parent(let value): parent = value
        default: continue
        }
      }
      resultingStatus = status
      resultingParent = parent

    case .createProject, .createArea, .delete:
      // A tombstone has no containment; the two non-action creates never reach
      // here (kind is .action).
      return nil

    case .convertToProject, .convertToAction:
      // A convert (§8.4, JB-278) derives its resulting snapshot from the
      // shared mapping (``SharedModels/Project/init(converting:)`` /
      // ``SharedModels/Action/init(converting:)``), which preserves this
      // invariant by construction: a project may be parentless, and a
      // top-level project converts to a *Triage* action — the one category
      // §8.4 allows to be parentless. Nothing to evaluate here.
      return nil
    }

    if resultingStatus != .triage, resultingParent == nil { return .missingParent }
    return nil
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
  public static func cycleReason(
    _ mutation: Mutation, containerParent: (ContainerNode) -> ContainerNode?
  ) -> MutationRejectionReason? {
    guard let edit = containerEdit(mutation) else { return nil }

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
  private static func containerEdit(_ mutation: Mutation) -> (
    target: ContainerNode, proposedParent: ContainerNode?
  )? {
    switch mutation.operation {
    case .createProject(let project):
      guard mutation.entityKind == .project else { return nil }
      return (.project(ID(rawValue: mutation.entityID)), project.parent.map(ContainerNode.init))

    case .createArea(let area):
      guard mutation.entityKind == .area else { return nil }
      return (.area(ID(rawValue: mutation.entityID)), area.parent.map(ContainerNode.area))

    case .setFields(let changes):
      switch mutation.entityKind {
      case .project:
        for change in changes {
          guard case .projectParent(let value) = change else { continue }
          return (.project(ID(rawValue: mutation.entityID)), value.map(ContainerNode.init))
        }
        return nil

      case .area:
        for change in changes {
          guard case .areaParent(let value) = change else { continue }
          return (.area(ID(rawValue: mutation.entityID)), value.map(ContainerNode.area))
        }
        return nil

      case .action, .coefficientConfig:
        // Actions are leaves (an action's `parent` field can never create a
        // cycle among containers) and the coefficient config has no
        // containment at all.
        return nil
      }

    case .createAction, .delete: return nil

    case .convertToProject, .convertToAction:
      // A convert carries no payload, so it proposes no *new* parent edge the
      // walk could inspect — the converted entity inherits the parent it
      // already has. `convertToAction` only removes a container node (actions
      // are leaves), and `convertToProject` introduces a container at a UUID
      // no live container occupies, whose inherited parent chain could only
      // reach back to it through a reference left dangling by a prior reverse
      // conversion — a state the clarify flow does not produce. If stored
      // state ever did contain such a loop, the `seen` set in
      // ``cycleReason(_:containerParent:)`` still bounds every later walk.
      return nil
    }
  }

  private static func malformedOperationReason(_ mutation: Mutation) -> MutationRejectionReason? {
    switch mutation.operation {
    case .createAction: return mutation.entityKind == .action ? nil : .malformedOperation
    case .createProject: return mutation.entityKind == .project ? nil : .malformedOperation
    case .createArea: return mutation.entityKind == .area ? nil : .malformedOperation

    // A convert names its *source* kind (§8.4, JB-278): only an action can
    // become a project, and only a project can become an action.
    case .convertToProject: return mutation.entityKind == .action ? nil : .malformedOperation
    case .convertToAction: return mutation.entityKind == .project ? nil : .malformedOperation

    case .delete:
      // Every kind with a create lifecycle can be tombstoned; the singleton
      // coefficient config cannot.
      switch mutation.entityKind {
      case .action, .project, .area: return nil
      case .coefficientConfig: return .malformedOperation
      }

    case .setFields(let changes):
      // A set-fields op is well-formed only when every field it writes belongs
      // to the entity kind the envelope targets. A coefficient write against an
      // action, or a project field against an area, is malformed.
      return changes.allSatisfy { $0.owningKind == mutation.entityKind } ? nil : .malformedOperation
    }
  }
}

extension FieldChange {
  /// The one ``EntityKind`` this field write is meaningful against. Each case
  /// belongs to exactly one kind, which is what lets ``MutationValidation``
  /// reject a `setFields` that mixes a field into the wrong entity — and what
  /// lets ``WorldState/apply(_:)`` drop the same mispaired write so the
  /// reference fold agrees with the SQL folds' `guard kind == …`.
  var owningKind: EntityKind {
    switch self {
    case .title, .status, .priority, .parent, .dueDate, .deferDate, .plannedDate: return .action
    case .coefficient: return .coefficientConfig
    case .projectTitle, .projectStatus, .projectParent, .projectDueDate, .projectDeferDate,
      .projectPlannedDate:
      return .project
    case .areaTitle, .areaStatus, .areaParent: return .area
    }
  }
}
