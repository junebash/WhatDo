import Foundation
import SharedUtilities
import Tagged

/// An ongoing sphere of responsibility that projects and actions are filed
/// under (PRD §8.1).
///
/// Unlike ``Action`` and ``Project``, an area has no finish line — it is a
/// standing area of life or work ("Health", "Finances") that is maintained
/// indefinitely rather than completed. That is why `Area` carries no
/// due/defer/planned dates: there is nothing to schedule against an outcome
/// that never arrives. Its lifecycle is expressed entirely through
/// ``AreaStatusCategory``.
///
/// Areas nest only under other areas, never under a project — mirroring the
/// containment rule that projects and actions may sit under either. That
/// constraint is expressed by typing `parent` as a plain `EntityID<Area>?` rather
/// than reusing ``ProjectParent``/``ActionParent``, which admit a project
/// parent.
///
/// `Area` is a pure value type with no platform imports, so the identical
/// shape crosses the sync boundary and persists on both the SQLite client and
/// the Postgres server.
public struct Area: Codable, Sendable, Equatable, Hashable, Identifiable {
  /// Client-generated, stable identifier, assigned at creation offline
  /// (PRD §8.10). Phantom-typed so an `EntityID<Area>` can't be confused with any
  /// other entity's id.
  public var id: EntityID<Area>

  /// The area's human-readable title.
  public var title: String

  /// Optional plain-text notes attached to the area.
  public var notes: String?

  /// Where the area sits in its lifecycle (PRD §8.4). New areas default to
  /// ``AreaStatusCategory/active``.
  public var status: AreaStatusCategory

  /// The parent area this area is nested under, if any. Areas nest only under
  /// areas — never under a project. `nil` means the area is top-level.
  public var parent: EntityID<Area>?

  /// When the area was created.
  public var createdAt: Date

  /// A user-set urgency multiplier specific to this node (PRD §8.3
  /// "specific-node coefficients") — the area analogue of
  /// ``SharedModels/Project/urgencyCoefficient``. `nil` means "no override".
  /// Flows down the containment chain to every descendant project/action,
  /// combined by *max* across the ancestor chain; the inheritance term that
  /// consumes this field is DO-45, this field only carries the value.
  public var urgencyCoefficient: Double?

  /// The flat list of prompted review questions (PRD §8.8, DO-27) — the area
  /// analogue of ``SharedModels/Project/reviewChecklist``, with the identical
  /// atomic-replace sync shape.
  public var reviewChecklist: [String]

  /// How often this area asks to be reviewed, or `nil` for no recurring review
  /// (PRD §8.8, DO-27) — the area analogue of
  /// ``SharedModels/Project/reviewFrequency``.
  public var reviewFrequency: ReviewFrequency?

  /// When this area next asks to be reviewed, or `nil` if none is scheduled
  /// (PRD §8.8, DO-27) — the area analogue of
  /// ``SharedModels/Project/reviewDate``. Contributes no urgency.
  public var reviewDate: Date?

  public init(
    id: SharedUtilities.EntityID<Area> = .generate(),
    title: String,
    notes: String? = nil,
    status: AreaStatusCategory = .active,
    parent: SharedUtilities.EntityID<Area>? = nil,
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
    self.createdAt = createdAt
    self.urgencyCoefficient = urgencyCoefficient
    self.reviewChecklist = reviewChecklist
    self.reviewFrequency = reviewFrequency
    self.reviewDate = reviewDate
  }
}

extension Area: Reviewable {
  /// An area is terminal for review purposes exactly when its lifecycle status
  /// is Retired — see ``SharedModels/Reviewable``.
  public var isReviewStatusTerminal: Bool { status.isTerminal }
}

extension Area {
  /// Custom decode so the mutation log stays replayable across the DO-27 field
  /// addition — the area analogue of ``SharedModels/Project/init(from:)``. A
  /// `createArea` payload written before DO-27 has no `reviewChecklist` key;
  /// `decodeIfPresent … ?? []` reads that absence as an empty checklist rather
  /// than throwing `keyNotFound` and breaking historical-log replay (PRD §8.10).
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(EntityID<Area>.self, forKey: .id)
    title = try container.decode(String.self, forKey: .title)
    notes = try container.decodeIfPresent(String.self, forKey: .notes)
    status = try container.decode(AreaStatusCategory.self, forKey: .status)
    parent = try container.decodeIfPresent(EntityID<Area>.self, forKey: .parent)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    urgencyCoefficient = try container.decodeIfPresent(Double.self, forKey: .urgencyCoefficient)
    reviewChecklist = try container.decodeIfPresent([String].self, forKey: .reviewChecklist) ?? []
    reviewFrequency = try container.decodeIfPresent(ReviewFrequency.self, forKey: .reviewFrequency)
    reviewDate = try container.decodeIfPresent(Date.self, forKey: .reviewDate)
  }
}
