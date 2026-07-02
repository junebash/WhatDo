import Foundation
import SharedModels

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
/// materialized world. Containment/`blocks` cycle detection (the PRD's
/// `.cycle` reason) is a documented stub for this slice — the slice has no
/// containment graph yet, so there is nothing to cycle-check — and is left for
/// a follow-up once projects/areas exist.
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
  /// Runs three passes, cheapest and most fundamental first: the op must be
  /// well-formed for its kind, the target must exist and not be tombstoned, and
  /// finally the write must not break the §8.1/§8.4 containment invariant. Every
  /// ``MutationStore`` (and the reference materializer) calls this one function,
  /// so no two folds can disagree about what a valid mutation is.
  ///
  /// `currentAction` supplies the target action's live status/parent so the
  /// containment pass can evaluate a `setFields` batch against the resulting
  /// state (see ``containmentReason(_:currentAction:)``); it is unused for every
  /// other kind and may be omitted.
  public static func reject(
    _ mutation: Mutation, targetStatus: EntityStatus, currentAction: ActionContainment? = nil
  ) -> MutationRejectionReason? {
    if let malformed = malformedOperationReason(mutation) { return malformed }
    if let existence = existenceReason(mutation, targetStatus: targetStatus) { return existence }
    return containmentReason(mutation, currentAction: currentAction)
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
        case .setFields, .delete: return .unknownEntity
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
    }

    if resultingStatus != .triage, resultingParent == nil { return .missingParent }
    return nil
  }

  private static func malformedOperationReason(_ mutation: Mutation) -> MutationRejectionReason? {
    switch mutation.operation {
    case .createAction: return mutation.entityKind == .action ? nil : .malformedOperation
    case .createProject: return mutation.entityKind == .project ? nil : .malformedOperation
    case .createArea: return mutation.entityKind == .area ? nil : .malformedOperation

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
  /// reject a `setFields` that mixes a field into the wrong entity.
  fileprivate var owningKind: EntityKind {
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
