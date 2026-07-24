import Foundation
import SharedUtilities
import Tagged

/// A named, saveable ``ViewSpec`` — the identity/config a bare `ViewSpec`
/// doesn't carry on its own (DO-99 §4). A `Preset` is a **plain value**
/// here: this module defines the shape only. Turning it into a synced
/// entity — its own `EntityKind`, create/rename/setView/reorder/delete
/// mutations, DatabaseClient storage — is DO-35's scope, deliberately not
/// this one's, so this type is what DO-35 builds sync plumbing *around*
/// rather than a second, competing definition.
public struct Preset: Codable, Equatable, Sendable, Hashable, Identifiable {
  public var id: EntityID<Preset>
  public var name: String
  public var view: ViewSpec

  /// Pill/list display order (DO-99 §3.2/§3.4's drag-to-reorder). Not
  /// necessarily contiguous or unique — the same "read tolerates gaps and
  /// ties" tolerance ``SharedModels/EnergyOption/sortIndex`` documents for
  /// the identical concurrent-offline-reorder reason; DO-35 owns the actual
  /// tie-break-on-read policy once presets sync.
  public var sortIndex: Int

  /// `true` only for a built-in, shipped preset (Today, and whatever else
  /// ships pre-seeded later) — enables "Reset to default" (DO-99 §3.5) and
  /// exempts the preset from deletion. A user-created preset is always
  /// `false`.
  public var isSeeded: Bool

  public init(
    id: EntityID<Preset> = .generate(),
    name: String,
    view: ViewSpec,
    sortIndex: Int,
    isSeeded: Bool = false
  ) {
    self.id = id
    self.name = name
    self.view = view
    self.sortIndex = sortIndex
    self.isSeeded = isSeeded
  }
}
