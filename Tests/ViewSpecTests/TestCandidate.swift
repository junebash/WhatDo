import Foundation
import SharedModels
import SharedUtilities
import Tagged

@testable import ViewSpec

/// A minimal, hand-rolled ``ViewCandidate`` fixture. `ViewSpec` deliberately
/// has no dependency on `SharedModels/Action`/`DatabaseClient`/`SyncEngine`
/// (see `ViewCandidate.swift`'s doc comment), so its own test suite proves
/// that decoupling by exercising evaluation against a plain, independently
/// constructed conformance rather than a real `Action`.
struct TestCandidate: ViewCandidate, Equatable {
  var id: String
  var title: String = ""
  var status: ActionStatusCategory = .toDo
  var priority: Priority = .none
  var tagIDs: Set<EntityID<Tag>> = []
  var energyID: EntityID<EnergyOption>?
  var areaID: EntityID<Area>?
  var projectID: EntityID<Project>?
  var timeAvailable: Int?
  var dueDate: Date?
  var deferDate: Date?
  var plannedDate: Date?
  var createdAt: Date = Date(timeIntervalSince1970: 0)
  var availability: Availability = .available
}

/// UTC-day-precise date construction shared by every ``ViewSpec`` test —
/// avoids each test hand-rolling `DateComponents` and keeps every fixture's
/// "day" unambiguous regardless of the host machine's time zone.
func utcDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current
  var components = DateComponents()
  components.year = year
  components.month = month
  components.day = day
  components.hour = hour
  return calendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
}
