import Foundation
import SharedUtilities
import Tagged

/// One endpoint of a ``RelatesToLink`` — spans all three container-or-leaf
/// kinds, unlike ``BlocksEndpoint`` (project/action only). "Relates to" is a
/// loose, informational cross-link (PRD §8.1) with none of `blocks`'
/// endpoint restriction, so an area is a legal participant.
public enum RelatesToEndpoint: Codable, Sendable, Equatable, Hashable {
  case area(EntityID<Area>)
  case project(EntityID<Project>)
  case action(EntityID<Action>)

  /// The raw entity id this endpoint names, regardless of which kind it is —
  /// mirroring ``BlocksEndpoint/id``. DO-113's reference-cascade delete
  /// (`SharedMutations/ReferenceCascade`) compares a deleted entity's raw id
  /// against every live link's endpoints without threading the endpoint's
  /// kind through the walk.
  public var id: UUID {
    switch self {
    case .area(let id): return id.rawValue
    case .project(let id): return id.rawValue
    case .action(let id): return id.rawValue
    }
  }
}

/// A typed "relates to" relationship between any two of {area, project,
/// action} (PRD §8.1) — a loose, non-blocking cross-reference independent of
/// containment. Its own UUID'd row, stored as **create/delete rows, never
/// arrays**, for the identical membership-loss reason as
/// ``SharedModels/BlocksLink``/``SharedModels/TagMembership``.
///
/// Unlike `blocks`, "relates to" has no inherent direction — `from`/`to` name
/// the two endpoints for a uniform shape with `BlocksLink` (and so the wire
/// format and every fold can share the identical two-endpoint create/delete
/// pattern), but no ordering is semantically meaningful between them. A
/// `RelatesToLink` carries no `setFields` for the same reason `BlocksLink`
/// doesn't: changing which two entities relate means deleting the old link
/// and creating a new one.
public struct RelatesToLink: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier for this link row, assigned at
  /// creation offline (PRD §8.10).
  public var id: EntityID<RelatesToLink>

  /// One endpoint of the relationship. No directional meaning relative to
  /// `to` — see the type doc.
  public var from: RelatesToEndpoint

  /// The other endpoint of the relationship.
  public var to: RelatesToEndpoint

  /// When the link was created.
  public var createdAt: Date

  public init(
    id: SharedUtilities.EntityID<RelatesToLink> = .generate(),
    from: RelatesToEndpoint,
    to: RelatesToEndpoint,
    createdAt: Date = currentDate()
  ) {
    self.id = id
    self.from = from
    self.to = to
    self.createdAt = createdAt
  }
}
