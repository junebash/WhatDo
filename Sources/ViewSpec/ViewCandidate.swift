import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// Everything ``evaluate(view:candidates:scores:now:visibility:)`` needs to
/// know about one item being filtered/sorted/grouped by a ``ViewSpec``.
///
/// This module deliberately does not depend on ``SharedModels/Action``
/// directly (nor on `DatabaseClient`/`SyncEngine`) — a `ViewCandidate`
/// conformance is the seam a caller builds once from whatever materialized
/// row shape it has (a plain `Action`, a SQLiteData query row, a test
/// fixture), keeping this module pure and independently testable per DO-38's
/// "Done when." `areaID`/`projectID` are the candidate's own resolved
/// container reference (however the caller chooses to resolve one — an
/// action's immediate parent, or a walked ancestor — this module only reads
/// whichever value the caller hands in for grouping/filtering by container).
public protocol ViewCandidate: Sendable, Equatable {
  associatedtype ID: Hashable, Sendable

  var id: ID { get }
  var title: String { get }
  var status: ActionStatusCategory { get }
  var priority: Priority { get }
  var tagIDs: Set<EntityID<Tag>> { get }
  var energyID: EntityID<EnergyOption>? { get }
  var areaID: EntityID<Area>? { get }
  var projectID: EntityID<Project>? { get }
  /// Seconds; matches ``SharedModels/Action/timeAvailable``.
  var timeAvailable: Int? { get }
  var dueDate: Date? { get }
  var deferDate: Date? { get }
  var plannedDate: Date? { get }
  var createdAt: Date { get }
  /// The candidate's derived availability (PRD §8.5) — computed upstream by
  /// the blocking/availability work (DO-41/42), consumed here only as data.
  /// See ``Availability``.
  var availability: Availability { get }
}
