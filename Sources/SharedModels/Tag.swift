import Foundation
import SharedUtilities
import Tagged

/// A user-defined label an ``Action`` can carry — the GTD "context" (PRD
/// §8.2: contexts are tags, there is no separate context field).
///
/// Unlike ``Priority`` (a closed, built-in enum), the set of tags is entirely
/// user-managed: created, renamed, and retired at will. That is why a tag is
/// modeled as its own synced entity rather than a case in a fixed enum — the
/// same reasoning that makes ``SharedModels/Project``/``SharedModels/Area``
/// entities rather than a status flag.
///
/// `Tag` is a pure value type with no platform imports, so the identical
/// shape crosses the sync boundary and persists on both the SQLite client and
/// the Postgres server.
public struct Tag: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier, assigned at creation offline
  /// (PRD §8.10). Phantom-typed so an `EntityID<Tag>` can't be confused with any
  /// other entity's id.
  public var id: EntityID<Tag>

  /// The tag's human-readable name (e.g. "@errands", "waiting-for").
  public var name: String

  /// A user-set urgency multiplier applied to every action carrying this tag
  /// (PRD §8.2 "per-tag coefficient") — consumed by the per-tag urgency term
  /// (DO-47), this field only carries the value. Unlike
  /// ``SharedModels/Project/urgencyCoefficient``/``SharedModels/Area/urgencyCoefficient``
  /// (which default to `nil`, "no override"), a tag's coefficient is not
  /// optional: a tag with no configured weight simply contributes zero, so
  /// `0` is both the default and a meaningful "off" value rather than a
  /// distinct "unset" state.
  public var coefficient: Double

  /// When the tag was created.
  public var createdAt: Date

  public init(
    id: SharedUtilities.EntityID<Tag> = .generate(),
    name: String,
    coefficient: Double = 0,
    createdAt: Date = currentDate()
  ) {
    self.id = id
    self.name = name
    self.coefficient = coefficient
    self.createdAt = createdAt
  }
}
