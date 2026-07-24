import Foundation
import SharedUtilities
import Tagged

/// One endpoint of a ``BlocksLink`` — deliberately **not** ``ProjectParent``/
/// ``ActionParent`` (which both admit an area) nor a generic
/// `(EntityKind, UUID)` pair, but its own closed enum with exactly the two
/// cases DO-51 permits.
///
/// This is the type-level half of DO-51's "Areas can never block — this must
/// be unrepresentable at the type level, not merely runtime-rejected"
/// requirement: there is no `.area` case to construct, so a
/// `BlocksLink(from: .area(id), …)` is a compile error, not a validation
/// branch someone could forget to write or a runtime check someone could
/// bypass. Contrast ``RelatesToEndpoint``, whose three-case enum admits an
/// area because "relates to" has no such restriction.
public enum BlocksEndpoint: Codable, Sendable, Equatable, Hashable {
  case project(EntityID<Project>)
  case action(EntityID<Action>)

  /// The raw entity id this endpoint names, regardless of which kind it is.
  ///
  /// Cycle detection (DO-87) reasons about containment ancestry *by id*: a
  /// project and an action can never be live at the same id (kind-occupancy
  /// forbids it), so the raw UUID is a stable identity for a graph node even
  /// when an endpoint's stored *kind label* has gone stale — e.g. a link minted
  /// against `.action(x)` before `x` was converted to a project. Comparing on
  /// the id sidesteps that staleness entirely.
  public var id: UUID {
    switch self {
    case .project(let id): return id.rawValue
    case .action(let id): return id.rawValue
    }
  }
}

/// A typed "blocks" relationship between a project or action and another
/// project or action (PRD §8.1) — independent of containment, and its own
/// UUID'd row rather than a field on either endpoint. Endpoints are stored as
/// **create/delete rows, never arrays**, for the identical reason
/// ``SharedModels/TagMembership`` is a link row (DO-53): an array of blocking
/// ids on the blocked entity would lose members under concurrent offline
/// edits from two devices (PRD §8.1's membership-loss trap).
///
/// `blocks` carries **no cycle-detection guarantee** — that is DO-87,
/// deliberately scoped as a separate, later work item so its riskier graph
/// algorithm doesn't block this ticket's plumbing. A `BlocksLink` here is
/// only ever created or deleted, never edited in place (there is no
/// `setFields`): changing what blocks what means deleting the old link and
/// creating a new one, keeping the "membership" story as simple as
/// ``SharedModels/TagMembership``'s.
///
/// `from` is the blocking endpoint, `to` is the blocked endpoint — i.e. `from`
/// blocks `to`. See ``SharedMutations/WorldState/blocking(from:)``/
/// ``SharedMutations/WorldState/blockedBy(_:)`` for the adjacency queries
/// built on this direction.
public struct BlocksLink: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier for this link row, assigned at
  /// creation offline (PRD §8.10).
  public var id: EntityID<BlocksLink>

  /// The blocking endpoint.
  public var from: BlocksEndpoint

  /// The blocked endpoint.
  public var to: BlocksEndpoint

  /// When the link was created.
  public var createdAt: Date

  public init(
    id: SharedUtilities.EntityID<BlocksLink> = .generate(),
    from: BlocksEndpoint,
    to: BlocksEndpoint,
    createdAt: Date = currentDate()
  ) {
    self.id = id
    self.from = from
    self.to = to
    self.createdAt = createdAt
  }
}
