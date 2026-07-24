import Foundation
import SharedModels
import SharedUtilities

/// Builds the reference-cleanup mutations that must precede — or replace —
/// tombstoning an entity other rows *reference* (as opposed to *contain*):
/// DO-113's decision on the dangling-reference gap ``WorldState/applyDelete(entityID:kind:)``
/// deliberately leaves open (see that doc comment for the "today's actual,
/// unintentional behavior" characterization this type resolves).
///
/// ## The decision (DO-113)
///
/// A reference can dangle two ways — an existing reference outlives the
/// entity it named (delete-side), or a fresh reference is minted at an
/// entity that is *already* dead (create-side) — and the fix is two mint-time
/// mechanisms, one per side, mirroring the split PRD §8.10 already draws
/// between "cascade delete" (DO-19) and "reject an invalid write"
/// (``MutationValidation``):
///
/// - **Delete-side (this type).** Deleting an entity mints extra tombstone/
///   clear mutations for every live row that names it, *ahead of* its own
///   delete — a **mint-time cascade**, exactly ``CascadeDelete``'s own
///   discipline (DO-19's doc comment): the fold triplet (the reference
///   materializer, the client's SQL fold, the server's SQL fold) stays
///   exactly as narrow as documented — tombstone-by-id-only, no reach-through
///   to referencing rows — and cascading instead means every cleaned-up row
///   gets its own ordinary, replayable log entry. This is why the four
///   "characterization only" tests in `SharedMutationsTests.swift` that fold
///   a *bare* delete (no cascade batch) still see the reference survive:
///   that is correct and permanent under this design, not a bug the fold
///   should someday fix. The real behavioral pin is at this type's own
///   tests, which assert that materializing a bare delete *plus* the batch
///   this type mints leaves no dangling reference.
/// - **Create-side (``MutationValidation/referenceIntegrityReason(_:referencedStatus:rejectAbsentReference:)``).**
///   A cascade run at delete time cannot see a reference minted *after* it —
///   e.g. two devices racing a tag delete against a concurrent tag-and-write
///   on a different device, ordered delete-then-create at reconcile. Closing
///   that race is a validation reject, not a cascade: a `createTagMembership`/
///   `createBlocksLink`/`createRelatesToLink` naming a tombstoned endpoint, or
///   a `setFields` writing ``FieldChange/energy(_:)`` to a tombstoned option,
///   is refused with the identical ``MutationRejectionReason/tombstonedReference``
///   a containment write to a dead parent already earns — one reason, every
///   reference shape.
///
/// ## What this does NOT close: the residual concurrency window
///
/// The two mechanisms together are NOT a global "no dangling reference ever
/// survives" invariant, and no test or doc here should claim one. The cascade
/// is minted from the *deleter's local snapshot*, so it can only clean
/// references that snapshot already holds; the create-side reject fires only
/// when the endpoint is *already tombstoned* at validation time. A reference
/// ordered at server sequence M < the delete's sequence N, but ABSENT from the
/// deleter's snapshot when it minted the cascade, slips between both: it is
/// validated while its endpoint is still live (accepted at M), then orphaned by
/// the delete at N. Concretely — device B creates TagMembership M naming tag T
/// and pushes; device A, not yet having pulled M, deletes T (its cascade scans
/// its own memberships, M is absent, so the batch is just `[deleteTag(T)]`);
/// the server orders M then the delete, and M references a tombstoned T on
/// every device thereafter. No background sweep repairs it. This is contained
/// today only because every read path defends against a dangling endpoint
/// (``Availability`` treats a missing blocker as resolved, tag chips inner-join
/// live tags, ``UrgencyEngine/TagCoefficientTerm`` nil-skips a dead tag). Truly
/// closing the window means re-deriving the cascade against the server's own
/// authoritative (total-ordered) state when it orders a delete — a deliberate
/// shift of cascade derivation off the client, tracked as its own follow-up,
/// not something these two mint-time mechanisms provide.
///
/// ## Why not reject the delete instead (the road not taken)
///
/// The alternative PRD §8.10 leaves open — refuse a delete while a live
/// reference exists (Postgres `ON DELETE RESTRICT`'s shape) — was rejected.
/// DO-19 already answered this exact question for *containment* references
/// (an action/project's `parent` field) by choosing cascade over restrict
/// ("Cascade is the only delete mode"); a restrict here would be the one
/// inconsistent reference shape in the whole model, and would surface as
/// exactly the friction DO-19's own doc calls out avoiding — a user unable to
/// delete a tag, energy option, or blocked/related item until every
/// membership or link naming it is manually removed first, often from a
/// surface (the *other* entity's tag/link editor) they didn't come here to
/// visit.
///
/// ## Why the energy scalar cascades a clear, not a cascade-tombstone
///
/// ``SharedModels/Action/energy`` is a plain scalar field, not a join row —
/// there is no membership entity to tombstone. The reference-clean mutation
/// for a deleted ``SharedModels/EnergyOption`` is therefore an ordinary
/// `setFields` write clearing the field to `nil` on every action that named
/// it, mirroring ``CascadeResolution``'s own scalar-write (not tombstone)
/// shape for the same reason: some cleanups are "make this row stop pointing
/// there," not "this row is gone too."
public enum ReferenceCascade {
  /// The cleanup mutations that must precede tombstoning `id` (an entity of
  /// `kind`) — one delete/clear per live row that references it. Does **not**
  /// include a delete of `id` itself: a caller deleting a single entity
  /// appends that afterward (see the `deleting…` convenience wrappers below);
  /// ``CascadeDelete`` splices this in for every descendant plus the target
  /// node it already walks.
  ///
  /// One arm per referencing shape:
  /// - **``EntityKind/tag``**: every live ``SharedModels/TagMembership`` whose
  ///   `tagID` names it (DO-53's OR-set membership rows).
  /// - **``EntityKind/action``**: every live membership whose `actionID`
  ///   names it, plus every live `blocks`/`relates-to` link with this action
  ///   as an endpoint (DO-51).
  /// - **``EntityKind/project``**: every live `blocks`/`relates-to` link with
  ///   this project as an endpoint. No memberships — only an action carries
  ///   tags.
  /// - **``EntityKind/area``**: every live `relates-to` link with this area as
  ///   an endpoint. Never a `blocks` link — ``SharedModels/BlocksEndpoint``
  ///   has no `.area` case, DO-51's "areas can never block" unrepresentable
  ///   at the type level.
  /// - **``EntityKind/energyOption``**: a scalar clear (`setFields([.energy(nil)])`)
  ///   for every live action whose `energy` names it — see the type doc for
  ///   why this is a clear, not a tombstone.
  /// - Every other kind (a link/membership row itself, a preset, the
  ///   coefficient config) is referenced by nothing else in the model, so
  ///   this returns `[]`.
  public static func mutations(
    cleaningReferencesTo id: UUID,
    kind: EntityKind,
    in state: WorldState,
    author: DeviceID = .local,
    timestamp: Date = currentDate()
  ) -> [Mutation] {
    switch kind {
    case .tag:
      let tagID = EntityID<SharedModels.Tag>(rawValue: id)
      return state.tagMemberships.values.filter { $0.tagID == tagID }.map {
        .deleteTagMembership($0.id, author: author, timestamp: timestamp)
      }

    case .action:
      let actionID = EntityID<Action>(rawValue: id)
      var mutations = state.tagMemberships.values.filter { $0.actionID == actionID }.map {
        Mutation.deleteTagMembership($0.id, author: author, timestamp: timestamp)
      }
      mutations += blocksLinkCleanup(
        referencing: id,
        in: state,
        author: author,
        timestamp: timestamp
      )
      mutations += relatesToLinkCleanup(
        referencing: id,
        in: state,
        author: author,
        timestamp: timestamp
      )
      return mutations

    case .project:
      var mutations = blocksLinkCleanup(
        referencing: id,
        in: state,
        author: author,
        timestamp: timestamp
      )
      mutations += relatesToLinkCleanup(
        referencing: id,
        in: state,
        author: author,
        timestamp: timestamp
      )
      return mutations

    case .area:
      return relatesToLinkCleanup(referencing: id, in: state, author: author, timestamp: timestamp)

    case .energyOption:
      let optionID = EntityID<EnergyOption>(rawValue: id)
      return state.actions.values.filter { $0.energy == optionID }.map {
        .setActionFields($0.id, [.energy(nil)], author: author, timestamp: timestamp)
      }

    case .tagMembership, .blocksLink, .relatesToLink, .preset, .coefficientConfig: return []
    }
  }

  /// ``mutations(cleaningReferencesTo:kind:in:author:timestamp:)`` for one
  /// ``ContainmentDescendant`` — the shape ``CascadeDelete`` already walks, so
  /// it can splice this in per descendant without re-deriving `(id, kind)`.
  static func mutations(
    cleaningReferencesTo descendant: ContainmentDescendant,
    in state: WorldState,
    author: DeviceID,
    timestamp: Date
  ) -> [Mutation] {
    switch descendant {
    case .action(let id, _):
      return mutations(
        cleaningReferencesTo: id.rawValue,
        kind: .action,
        in: state,
        author: author,
        timestamp: timestamp
      )
    case .project(let id, _):
      return mutations(
        cleaningReferencesTo: id.rawValue,
        kind: .project,
        in: state,
        author: author,
        timestamp: timestamp
      )
    case .area(let id, _):
      return mutations(
        cleaningReferencesTo: id.rawValue,
        kind: .area,
        in: state,
        author: author,
        timestamp: timestamp
      )
    }
  }

  /// ``mutations(cleaningReferencesTo:kind:in:author:timestamp:)`` for a
  /// ``ContainerNode`` — the shape ``CascadeDelete``'s own `node` parameter
  /// takes, so the cascade's target gets the identical reference cleanup its
  /// descendants do.
  static func mutations(
    cleaningReferencesTo node: ContainerNode,
    in state: WorldState,
    author: DeviceID,
    timestamp: Date
  ) -> [Mutation] {
    switch node {
    case .project(let id):
      return mutations(
        cleaningReferencesTo: id.rawValue,
        kind: .project,
        in: state,
        author: author,
        timestamp: timestamp
      )
    case .area(let id):
      return mutations(
        cleaningReferencesTo: id.rawValue,
        kind: .area,
        in: state,
        author: author,
        timestamp: timestamp
      )
    }
  }

  private static func blocksLinkCleanup(
    referencing id: UUID,
    in state: WorldState,
    author: DeviceID,
    timestamp: Date
  ) -> [Mutation] {
    state.liveBlocksLinks.filter { $0.from.id == id || $0.to.id == id }.map {
      .deleteBlocksLink($0.id, author: author, timestamp: timestamp)
    }
  }

  private static func relatesToLinkCleanup(
    referencing id: UUID,
    in state: WorldState,
    author: DeviceID,
    timestamp: Date
  ) -> [Mutation] {
    state.liveRelatesToLinks.filter { $0.from.id == id || $0.to.id == id }.map {
      .deleteRelatesToLink($0.id, author: author, timestamp: timestamp)
    }
  }

  // MARK: - Standalone (non-container) delete convenience

  /// The full delete batch for a tag: every referencing membership's cleanup,
  /// then the tag's own tombstone last — the standalone counterpart to
  /// ``CascadeDelete`` for a kind that is never a ``ContainerNode``.
  public static func mutations(
    deletingTag id: EntityID<SharedModels.Tag>,
    in state: WorldState,
    author: DeviceID = .local,
    timestamp: Date = currentDate()
  ) -> [Mutation] {
    mutations(
      cleaningReferencesTo: id.rawValue,
      kind: .tag,
      in: state,
      author: author,
      timestamp: timestamp
    ) + [.deleteTag(id, author: author, timestamp: timestamp)]
  }

  /// The full delete batch for an energy option: every referencing action's
  /// `energy` field cleared, then the option's own tombstone last.
  public static func mutations(
    deletingEnergyOption id: EntityID<EnergyOption>,
    in state: WorldState,
    author: DeviceID = .local,
    timestamp: Date = currentDate()
  ) -> [Mutation] {
    mutations(
      cleaningReferencesTo: id.rawValue,
      kind: .energyOption,
      in: state,
      author: author,
      timestamp: timestamp
    ) + [.deleteEnergyOption(id, author: author, timestamp: timestamp)]
  }

  /// The full delete batch for a single leaf action deleted **outside** a
  /// container cascade (an action is never a ``ContainerNode``, so
  /// ``CascadeDelete`` never targets one directly): its memberships and
  /// blocks/relates-to links cleaned up, then its own tombstone last.
  public static func mutations(
    deletingAction id: EntityID<Action>,
    in state: WorldState,
    author: DeviceID = .local,
    timestamp: Date = currentDate()
  ) -> [Mutation] {
    mutations(
      cleaningReferencesTo: id.rawValue,
      kind: .action,
      in: state,
      author: author,
      timestamp: timestamp
    ) + [.deleteAction(id, author: author, timestamp: timestamp)]
  }
}
