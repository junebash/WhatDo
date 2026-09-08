import Foundation
import SharedUtilities
import Tagged

/// A multi-step outcome that groups actions toward a goal (PRD §8.1).
///
/// This is the domain-expansion subset of the project model: the fields the
/// containment hierarchy, visibility gating, and sync round-trip need.
/// Deferred fields (sequencing) are intentionally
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

  /// Optional plain-text notes attached to the project.
  public var notes: String?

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

  /// The flat list of prompted review questions (PRD §8.8, DO-27). Empty by
  /// default — a project acquires a checklist only when the user gives it one.
  /// Replaced atomically as a whole value (per-field last-writer-wins on the
  /// list, not per-item), mirroring how a preset's ``ViewSpec/ViewSpec`` syncs;
  /// the v1.x CSS-cascade inheritance the PRD defers is a non-breaking addition
  /// on top of this flat shape.
  public var reviewChecklist: [String]

  /// How often this project asks to be reviewed, or `nil` for no recurring
  /// review (PRD §8.8, DO-27). Drives how ``reviewDate`` advances when the node
  /// is marked reviewed.
  public var reviewFrequency: ReviewFrequency?

  /// When this project next asks to be reviewed, or `nil` if none is scheduled
  /// (PRD §8.8, DO-27). A node is "due for review" when this is at or before now
  /// — see ``SharedModels/Reviewable/needsReview(now:)``. Contributes no
  /// urgency; review is a passive badge/view, never a schedule that gates
  /// availability.
  public var reviewDate: Date?

  public init(
    id: SharedUtilities.EntityID<Project> = .generate(),
    title: String,
    notes: String? = nil,
    status: ProjectStatusCategory = .onHold,
    parent: ProjectParent? = nil,
    dueDate: Date? = nil,
    deferDate: Date? = nil,
    plannedDate: Date? = nil,
    createdAt: Date = currentDate(),
    urgencyCoefficient: Double? = nil,
    reviewChecklist: [String] = [],
    reviewFrequency: ReviewFrequency? = nil,
    reviewDate: Date? = nil
  ) {
    self.id = id
    self.title = title
    self.notes = notes
    self.status = status
    self.parent = parent
    self.dueDate = dueDate
    self.deferDate = deferDate
    self.plannedDate = plannedDate
    self.createdAt = createdAt
    self.urgencyCoefficient = urgencyCoefficient
    self.reviewChecklist = reviewChecklist
    self.reviewFrequency = reviewFrequency
    self.reviewDate = reviewDate
  }
}

extension Project: Reviewable {
  /// A project is terminal for review purposes exactly when its lifecycle status
  /// is (Done/Cancelled) — see ``SharedModels/Reviewable``.
  public var isReviewStatusTerminal: Bool { status.isTerminal }
}

extension Project {
  /// Custom decode so the mutation log stays replayable across the DO-27 field
  /// addition. `createProject` stores a whole `Project` snapshot in the
  /// append-only log's payload (PRD §8.10); a payload written before DO-27 has
  /// no `reviewChecklist` key, and synthesized `Codable` would throw
  /// `keyNotFound` on that non-optional field, permanently breaking replay of
  /// historical logs. Decoding the checklist with `decodeIfPresent … ?? []`
  /// defines that error out of existence — a missing checklist reads as empty.
  /// The two nullable review fields need no special handling (synthesized
  /// `decodeIfPresent` already reads an absent key as `nil`); only `encode(to:)`
  /// and `CodingKeys` stay synthesized.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(EntityID<Project>.self, forKey: .id)
    title = try container.decode(String.self, forKey: .title)
    notes = try container.decodeIfPresent(String.self, forKey: .notes)
    status = try container.decode(ProjectStatusCategory.self, forKey: .status)
    parent = try container.decodeIfPresent(ProjectParent.self, forKey: .parent)
    dueDate = try container.decodeIfPresent(Date.self, forKey: .dueDate)
    deferDate = try container.decodeIfPresent(Date.self, forKey: .deferDate)
    plannedDate = try container.decodeIfPresent(Date.self, forKey: .plannedDate)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    urgencyCoefficient = try container.decodeIfPresent(Double.self, forKey: .urgencyCoefficient)
    reviewChecklist = try container.decodeIfPresent([String].self, forKey: .reviewChecklist) ?? []
    reviewFrequency = try container.decodeIfPresent(ReviewFrequency.self, forKey: .reviewFrequency)
    reviewDate = try container.decodeIfPresent(Date.self, forKey: .reviewDate)
  }
}
