import Foundation
import SharedUtilities
import Tagged

/// One "action carries tag" fact — a create/delete link row, never a field on
/// either side (PRD §8.1's membership-loss trap).
///
/// ## Why a link row and not an array field
///
/// The obvious-looking alternative — `Action.tagIDs: [EntityID<Tag>]` — loses
/// memberships under concurrent offline edits: per-field last-writer-wins
/// (PRD §8.11) resolves a whole array as one field, so if device A adds tag X
/// while device B (offline, from the same starting array) adds tag Y, only
/// one array wins at reconcile and the other device's addition silently
/// vanishes. Modeling each membership as its own row with its own id sidesteps
/// this entirely: two devices adding different tags mint two different rows,
/// both survive, and a live action's tag set is simply *every live
/// `TagMembership` row naming that action* — a query, not a field. This
/// mirrors ``SharedModels/BlocksLink``/``SharedModels/RelatesToLink`` (DO-51),
/// which apply the identical create/delete-row treatment to relationship
/// links.
///
/// ## Why membership rows never get a deterministic (action, tag)-derived id
///
/// A tombstone is terminal (PRD §8.10): once an id is deleted, no later write
/// at that id — including a re-create — ever revives it. If `id` were derived
/// from `(actionID, tagID)` (so "the" membership row for a pair always had
/// the same id), untagging and then re-tagging the same pair would mint the
/// *same* id twice — the second `create` would silently no-op against the
/// first's tombstone, and the tag could never be re-applied. Each `id` is
/// therefore freshly minted per tag/untag action (``EntityID/generate()``),
/// exactly like every other entity's id.
///
/// ## Convergent tag/untag (the OR-set discipline)
///
/// Because a pair can have more than one live membership row at once — two
/// devices independently tagging the same action with the same tag while
/// offline both mint their own row — the membership set behaves as an
/// OR-set (add-wins set), and every caller must respect its two halves:
///
/// - **tag(action, tag)**: mint a fresh-id row *only if the caller's local
///   projection shows no live row for this exact (actionID, tagID) pair* —
///   an optimization against needless duplicate rows, not a correctness
///   requirement (a duplicate live row is harmless; reads collapse it, see
///   below).
/// - **untag(action, tag)**: emit a delete for **every** live membership row
///   the caller's local projection currently knows for this pair, not just
///   "the" row the UI happened to be showing. Deleting only one known row
///   while a peer device's independently-added row survives elsewhere would
///   leave the action still tagged after the user asked to remove it — the
///   membership never gets lost, but the *removal* would.
/// - **read**: an action's tag set is the *distinct* set of `tagID`s across
///   its live membership rows (``SharedMutations/WorldState/tagIDs(for:)``),
///   which is naturally idempotent to however many rows a concurrent double
///   add left behind.
public struct TagMembership: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier for this membership row — distinct
  /// from both `actionID` and `tagID`. See the type doc for why this is
  /// always freshly minted, never derived from the pair it names.
  public var id: EntityID<TagMembership>

  /// The action carrying the tag.
  public var actionID: EntityID<Action>

  /// The tag the action carries.
  public var tagID: EntityID<Tag>

  /// When this membership was created.
  public var createdAt: Date

  public init(
    id: SharedUtilities.EntityID<TagMembership> = .generate(),
    actionID: SharedUtilities.EntityID<Action>,
    tagID: SharedUtilities.EntityID<Tag>,
    createdAt: Date = currentDate()
  ) {
    self.id = id
    self.actionID = actionID
    self.tagID = tagID
    self.createdAt = createdAt
  }
}
