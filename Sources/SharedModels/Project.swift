import Foundation
import SharedUtilities
import Tagged

/// A multi-step outcome that groups actions toward a goal (PRD §8.1).
///
/// This is the domain-expansion subset of the project model: the fields the
/// containment hierarchy, visibility gating, and sync round-trip need.
/// Deferred fields (notes, review cadence, sequencing) are intentionally
/// absent; the shape is kept extensible so they can be added without reworking
/// the boundary.
///
/// `Project` is a pure value type with no platform imports, so the identical
/// shape crosses the sync boundary and persists on both the SQLite client and
/// the Postgres server.
public struct Project: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier, assigned at creation offline
  /// (PRD §8.10). Phantom-typed so an `EntityID<Project>` can't be confused with any
  /// other entity's id.
  public var id: EntityID<Project>

  /// The project's human-readable title.
  public var title: String

  /// Where the project sits in its lifecycle (PRD §8.4). New projects default
  /// to ``ProjectStatusCategory/onHold`` until deliberately activated.
  public var status: ProjectStatusCategory

  /// The container this project is filed under: a parent project or an area.
  /// `nil` means the project is top-level.
  public var parent: ProjectParent?

  /// Hard deadline; feeds the due-proximity urgency term for the project's
  /// actions (PRD §8.2/§8.3).
  public var dueDate: Date?

  /// Available date; a deferred-future project keeps its actions out of
  /// engage until this date (PRD §8.2).
  public var deferDate: Date?

  /// Soft scheduling date ("do this when"); feeds urgency but does not gate
  /// availability (PRD §8.2/§8.3).
  public var plannedDate: Date?

  /// When the project was created. Anchors age accrual when no defer date is
  /// set (PRD §8.3).
  public var createdAt: Date

  /// A user-set urgency multiplier specific to this node (PRD §8.3 "specific-
  /// node coefficients"), distinct from the per-priority/per-tag coefficient
  /// config surfaces: this one is a property of the node itself. `nil` means
  /// "no override" rather than zero, so an unset project contributes nothing
  /// extra rather than actively suppressing urgency. Flows down the
  /// containment chain to every descendant action, combined by *max* (not
  /// sum) across the ancestor chain — the inheritance term that consumes this
  /// field is DO-45; this field only carries the value.
  public var urgencyCoefficient: Double?

  public init(
    id: SharedUtilities.EntityID<Project> = .generate(), title: String,
    status: ProjectStatusCategory = .onHold, parent: ProjectParent? = nil, dueDate: Date? = nil,
    deferDate: Date? = nil, plannedDate: Date? = nil, createdAt: Date = currentDate(),
    urgencyCoefficient: Double? = nil
  ) {
    self.id = id
    self.title = title
    self.status = status
    self.parent = parent
    self.dueDate = dueDate
    self.deferDate = deferDate
    self.plannedDate = plannedDate
    self.createdAt = createdAt
    self.urgencyCoefficient = urgencyCoefficient
  }
}
