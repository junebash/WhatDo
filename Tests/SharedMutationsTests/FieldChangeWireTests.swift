import Foundation
import SharedModels
import SharedUtilities
import Testing
import ViewSpec

@testable import SharedMutations

/// Pins ``FieldChange``'s wire format to pre-FU-05 JSON literals. The flat
/// cases are what the mutation log and outboxes store, so the in-memory
/// ``FieldChange/routed`` projection must never change how they encode — this
/// suite turns that invariant into a failing test if a future edit ever
/// respells a flat case.
@Suite("FieldChange wire format") struct FieldChangeWireTests {
  private static let areaID = EntityID<Area>(
    rawValue: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID())
  private static let projectID = EntityID<Project>(
    rawValue: UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID())

  private static let pinned: [(json: String, expected: FieldChange)] = [
    (#"{"title":{"_0":"Buy milk"}}"#, .title("Buy milk")),
    (#"{"status":{"_0":"triage"}}"#, .status(.triage)),
    (
      #"{"parent":{"_0":{"project":{"_0":"22222222-2222-2222-2222-222222222222"}}}}"#,
      .parent(.project(projectID))
    ), (#"{"coefficient":{"_0":"high","_1":1.5}}"#, .coefficient(.high, 1.5)),
    (#"{"timeAvailable":{"_0":1800}}"#, .timeAvailable(1_800)),
    // DO-43 term knobs — new cases, but pinned from the start so a later edit
    // can't silently respell one.
    (#"{"dueCoefficient":{"_0":0.5}}"#, .dueCoefficient(0.5)),
    (#"{"plannedCoefficient":{"_0":1}}"#, .plannedCoefficient(1)),
    (#"{"plannedBaseBoost":{"_0":3}}"#, .plannedBaseBoost(3)),
    (#"{"plannedGrowthPerDay":{"_0":0.5}}"#, .plannedGrowthPerDay(0.5)),
    (#"{"plannedCap":{"_0":10}}"#, .plannedCap(10)),
    (#"{"triageModifierCoefficient":{"_0":8}}"#, .triageModifierCoefficient(8)),
    (#"{"blockingMagnitudeCoefficient":{"_0":2}}"#, .blockingMagnitudeCoefficient(2)),
    (#"{"projectTitle":{"_0":"Renovate"}}"#, .projectTitle("Renovate")),
    (#"{"projectStatus":{"_0":"onHold"}}"#, .projectStatus(.onHold)),
    (#"{"projectUrgencyCoefficient":{"_0":2.5}}"#, .projectUrgencyCoefficient(2.5)),
    // DO-27 review fields — pinned from the start.
    (
      #"{"projectReviewChecklist":{"_0":["Still worth doing?"]}}"#,
      .projectReviewChecklist(["Still worth doing?"])
    ), (#"{"projectReviewFrequency":{"_0":"weekly"}}"#, .projectReviewFrequency(.weekly)),
    (#"{"areaTitle":{"_0":"Home"}}"#, .areaTitle("Home")),
    (#"{"areaParent":{"_0":"11111111-1111-1111-1111-111111111111"}}"#, .areaParent(areaID)),
    (#"{"areaUrgencyCoefficient":{"_0":1.75}}"#, .areaUrgencyCoefficient(1.75)),
    (#"{"areaReviewChecklist":{"_0":["Balanced?"]}}"#, .areaReviewChecklist(["Balanced?"])),
    (#"{"areaReviewFrequency":{"_0":"monthly"}}"#, .areaReviewFrequency(.monthly)),
    // DO-35 preset fields. `presetView`'s own wrapper shape is pinned here
    // too, but its *payload* (a `ViewSpec`) is a large nested Codable value
    // whose own wire stability is ``ViewSpecWireTests``' job, not
    // hand-duplicated as a giant literal in this suite.
    (#"{"presetName":{"_0":"Today"}}"#, .presetName("Today")),
    (#"{"presetSortIndex":{"_0":3}}"#, .presetSortIndex(3)),
  ]

  @Test("pre-refactor JSON literals still decode to the same cases") func pinnedLiteralsDecode()
    throws
  {
    for (json, expected) in Self.pinned {
      let decoded = try JSONDecoder.whatDo.decode(FieldChange.self, from: Data(json.utf8))
      #expect(decoded == expected, "literal \(json)")
    }
  }

  @Test("re-encoding a pinned case round-trips through the shared coders")
  func pinnedCasesRoundTrip() throws {
    for (_, change) in Self.pinned {
      let data = try JSONEncoder.whatDo.encode(change)
      let decoded = try JSONDecoder.whatDo.decode(FieldChange.self, from: data)
      #expect(decoded == change)
    }
  }

  @Test("routed projection agrees with every flat case's owning kind") func routedOwningKindAgrees()
  {
    let byKind: [(EntityKind, [FieldChange])] = [
      (
        .action,
        [
          .title(""), .status(.triage), .priority(.low), .parent(nil), .dueDate(nil),
          .deferDate(nil), .plannedDate(nil), .timeAvailable(nil),
        ]
      ),
      (
        .coefficientConfig,
        [
          .coefficient(.none, 0), .dueCoefficient(0), .plannedCoefficient(0), .plannedBaseBoost(0),
          .plannedGrowthPerDay(0), .plannedCap(0), .triageModifierCoefficient(0),
          .blockingMagnitudeCoefficient(0),
        ]
      ),
      (
        .project,
        [
          .projectTitle(""), .projectStatus(.onHold), .projectParent(nil), .projectDueDate(nil),
          .projectDeferDate(nil), .projectPlannedDate(nil), .projectUrgencyCoefficient(nil),
          .projectReviewChecklist([]), .projectReviewFrequency(nil), .projectReviewDate(nil),
        ]
      ),
      (
        .area,
        [
          .areaTitle(""), .areaStatus(.active), .areaParent(nil), .areaUrgencyCoefficient(nil),
          .areaReviewChecklist([]), .areaReviewFrequency(nil), .areaReviewDate(nil),
        ]
      ), (.preset, [.presetName(""), .presetView(ViewSpec()), .presetSortIndex(0)]),
    ]
    for (kind, changes) in byKind {
      for change in changes { #expect(change.owningKind == kind, "\(change)") }
    }
  }
}
