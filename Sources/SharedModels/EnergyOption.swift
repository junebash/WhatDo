import Foundation
import SharedUtilities
import Tagged

/// One entry in the user-configurable, reorderable energy option set (PRD
/// §8.2) — the engage filter field that answers "how much energy does this
/// action take."
///
/// Unlike ``Priority`` (a closed, built-in enum), energy levels are entirely
/// user-managed: renamed and reordered at will, ships with a default
/// High/Medium/Low set but is not limited to exactly three. That is why
/// energy is modeled as its own synced entity with a per-row ``sortIndex``
/// rather than a fixed enum — the same reasoning that makes
/// ``SharedModels/Tag`` an entity rather than a case set, and the *ordering*
/// itself gets the identical create/delete-row membership treatment PRD
/// §8.1's membership-loss trap requires for anything user-reorderable: a
/// plain `[EntityID<EnergyOption>]` order array on some singleton config
/// would suffer the same concurrent-edit clobber ``SharedModels/TagMembership``
/// avoids, so ordering instead lives on each row (`sortIndex`), settable
/// independently per option under per-field last-writer-wins.
///
/// `EnergyOption` is a pure value type with no platform imports, so the
/// identical shape crosses the sync boundary and persists on both the
/// SQLite client and the Postgres server.
public struct EnergyOption: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier, assigned at creation offline
  /// (PRD §8.10). Phantom-typed so an `EntityID<EnergyOption>` can't be
  /// confused with any other entity's id.
  public var id: EntityID<EnergyOption>

  /// The option's human-readable name (e.g. "High", "Deep focus").
  public var name: String

  /// Where this option sits in the user's chosen display order — ascending,
  /// lower first. Not necessarily contiguous or unique (a concurrent reorder
  /// from two offline devices can leave gaps or ties); a stable read always
  /// breaks ties by `createdAt` then `id` (see
  /// ``SharedMutations/WorldState/liveEnergyOptions``) so equal indexes never
  /// produce a flapping order.
  public var sortIndex: Int

  /// When the option was created.
  public var createdAt: Date

  public init(
    id: SharedUtilities.EntityID<EnergyOption> = .generate(),
    name: String,
    sortIndex: Int,
    createdAt: Date = currentDate()
  ) {
    self.id = id
    self.name = name
    self.sortIndex = sortIndex
    self.createdAt = createdAt
  }
}
