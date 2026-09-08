import Foundation
import SharedUtilities
import Tagged

/// The executable unit of work — what the engage list ranks (PRD §8.1).
///
/// This is the first-vertical-slice subset of the action model: just the fields
/// the urgency sort and the sync round-trip need. Deferred fields (tags, energy,
/// time-available, links) are intentionally absent; the shape is kept extensible
/// so they can be added without reworking the boundary.
///
/// `Action` is a pure value type with no platform imports, so the identical
/// shape crosses the sync boundary and persists on both the SQLite client and
/// the Postgres server.
public struct Action: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier, assigned at creation offline
  /// (PRD §8.10). Phantom-typed so an `EntityID<Action>` can't be confused with any
  /// other entity's id.
  public var id: EntityID<Action>

  /// The action's human-readable title.
  public var title: String

  /// Optional plain-text notes attached to the action.
  public var notes: String?

  /// Where the action sits in its lifecycle (PRD §8.4). New captures default to
  /// ``ActionStatusCategory/triage``.
  public var status: ActionStatusCategory

  /// The action's priority level; a coefficient source for urgency (PRD §8.2).
  public var priority: Priority

  /// The container this action is filed under. `nil` only while in Triage
  /// (PRD §8.4); the invariant is enforced by the mutation layer, not the type.
  public var parent: ActionParent?

  /// Hard deadline; feeds the due-proximity urgency term (PRD §8.2/§8.3).
  public var dueDate: Date?

  /// Available date; gates availability and anchors age accrual. A
  /// deferred-future action is hidden from engage until this date (PRD §8.2).
  public var deferDate: Date?

  /// Soft scheduling date ("do this when"); feeds urgency but does not gate
  /// availability (PRD §8.2/§8.3).
  public var plannedDate: Date?

  /// When the action was created. Anchors age accrual when no defer date is set
  /// (PRD §8.3).
  public var createdAt: Date

  /// Estimated effort, in seconds — a plain `Int` scalar rather than an
  /// entity (unlike Energy/Tags/Links, DO-52/DO-53/DO-51), because there is
  /// nothing polymorphic or user-managed about it: one number per action.
  /// Stored in seconds rather than a bucketed enum so the domain layer keeps
  /// full precision; human-friendly bucketing ("15 min", "1 hr") is a display
  /// concern the UI layer owns later (T-TIME), not this type.
  public var timeAvailable: Int?

  /// The energy option this action is tagged with, if any — a reference into
  /// the user-configurable ``SharedModels/EnergyOption`` set (DO-52). Unlike
  /// tags (many-to-many, DO-53) or links (DO-51), an action has at most one
  /// energy level, so this is a plain nullable reference field rather than a
  /// link-row entity — there is no array to lose members from. `nil` means no
  /// energy level has been assigned.
  public var energy: EntityID<EnergyOption>?

  public init(
    id: SharedUtilities.EntityID<Action> = .generate(),
    title: String,
    notes: String? = nil,
    status: ActionStatusCategory = .triage,
    priority: Priority = .none,
    parent: ActionParent? = nil,
    dueDate: Date? = nil,
    deferDate: Date? = nil,
    plannedDate: Date? = nil,
    createdAt: Date = currentDate(),
    timeAvailable: Int? = nil,
    energy: SharedUtilities.EntityID<EnergyOption>? = nil
  ) {
    self.id = id
    self.title = title
    self.notes = notes
    self.status = status
    self.priority = priority
    self.parent = parent
    self.dueDate = dueDate
    self.deferDate = deferDate
    self.plannedDate = plannedDate
    self.createdAt = createdAt
    self.timeAvailable = timeAvailable
    self.energy = energy
  }
}
