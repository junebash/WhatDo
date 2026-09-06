import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import Testing
import URLRouting

@testable import SharedAPI

private struct ActionSliceFixture: Codable, Equatable {
  struct Expected: Codable, Equatable {
    var liveActions: [Action]
    var tombstonedActionIDs: [EntityID<Action>]
  }

  var expected: Expected
  var generatedBy: String
  var pullResponse: PullResponse
}

@Suite("SharedAPI") struct SharedAPITests {
  // MARK: Fixtures

  /// A deterministic UUID from a small integer, no force-unwrapping.
  private static func uuid(_ n: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
  }

  /// A fixed instant on a whole second — round-trips exactly through the shared
  /// millisecond-precision ISO 8601 wire format.
  private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

  private static func sampleMutations() -> [Mutation] {
    let actionID = EntityID<Action>(rawValue: uuid(10))
    let action = Action(
      id: actionID,
      title: "Buy milk",
      status: .triage,
      priority: .high,
      createdAt: fixedDate
    )
    return [
      .create(
        action,
        id: EntityID<Mutation>(rawValue: uuid(1)),
        timestamp: fixedDate,
        sequence: nil
      ),
      .setActionFields(
        actionID,
        [.title("Buy oat milk"), .priority(.medium)],
        id: EntityID<Mutation>(rawValue: uuid(2)),
        timestamp: fixedDate,
        sequence: nil
      ),
      .setCoefficient(
        .high,
        to: 2.5,
        id: EntityID<Mutation>(rawValue: uuid(3)),
        timestamp: fixedDate,
        sequence: nil
      ), .deleteAction(actionID, id: EntityID<Mutation>(rawValue: uuid(4)), timestamp: fixedDate),
    ]
  }

  // MARK: Router round-trips (print → parse)

  @Test("push route prints to POST /sync/push and parses back unchanged") func pushRoundTrip()
    throws
  {
    let route = SyncRoute.push(PushRequest(mutations: Self.sampleMutations()))

    var data = try syncRouter.print(route)

    #expect(data.method == "POST")
    #expect(Array(data.path) == ["sync", "push"])

    let parsed = try syncRouter.parse(&data)
    #expect(parsed == route)
  }

  @Test("pull route prints to POST /sync/pull and parses back unchanged") func pullRoundTrip()
    throws
  {
    let route = SyncRoute.pull(PullRequest(cursor: PullCursor(lastSequence: 42)))

    var data = try syncRouter.print(route)

    #expect(data.method == "POST")
    #expect(Array(data.path) == ["sync", "pull"])

    let parsed = try syncRouter.parse(&data)
    #expect(parsed == route)
  }

  @Test("pull route round-trips an initial (nil) cursor") func pullInitialCursorRoundTrip() throws {
    let route = SyncRoute.pull(PullRequest(cursor: .initial))

    var data = try syncRouter.print(route)
    let parsed = try syncRouter.parse(&data)

    #expect(parsed == route)
  }

  @Test("parse then print recovers the same request bytes") func parsePrintRoundTrip() throws {
    let route = SyncRoute.push(PushRequest(mutations: Self.sampleMutations()))

    let printed = try syncRouter.print(route)
    var toParse = printed
    let parsed = try syncRouter.parse(&toParse)
    let reprinted = try syncRouter.print(parsed)

    #expect(reprinted == printed)
  }

  // MARK: Response DTO Codable round-trips (not addressed by URL)

  @Test("PushResponse round-trips through the shared JSON coder")
  func pushResponseCodableRoundTrip() throws {
    let response = PushResponse(
      accepted: [
        EntityID<Mutation>(rawValue: Self.uuid(1)), EntityID<Mutation>(rawValue: Self.uuid(2)),
      ],
      rejected: [
        RejectedMutation(id: EntityID<Mutation>(rawValue: Self.uuid(3)), reason: .cycle),
        RejectedMutation(
          id: EntityID<Mutation>(rawValue: Self.uuid(4)),
          reason: .tombstonedReference
        ),
        RejectedMutation(
          id: EntityID<Mutation>(rawValue: Self.uuid(5)),
          reason: .other("clock skew too large")
        ),
      ],
      cursor: PullCursor(lastSequence: 42)
    )

    let data = try JSONEncoder.whatDo.encode(response)
    let decoded = try JSONDecoder.whatDo.decode(PushResponse.self, from: data)

    #expect(decoded == response)
  }

  @Test("PullResponse round-trips through the shared JSON coder")
  func pullResponseCodableRoundTrip() throws {
    var ordered = Self.sampleMutations()
    for index in ordered.indices { ordered[index].sequence = index + 1 }
    let response = PullResponse(mutations: ordered, cursor: PullCursor(lastSequence: ordered.count))

    let data = try JSONEncoder.whatDo.encode(response)
    let decoded = try JSONDecoder.whatDo.decode(PullResponse.self, from: data)

    #expect(decoded == response)
    #expect(decoded.cursor.lastSequence == ordered.count)
  }

  @Test("every SyncRejectionReason case round-trips") func rejectionReasonRoundTrip() throws {
    let reasons: [SyncRejectionReason] = [
      .cycle, .tombstonedReference, .unknownEntity, .malformedOperation, .missingParent,
      .kindConflict, .wouldOrphanChildren, .other("boom"),
    ]
    for reason in reasons {
      let data = try JSONEncoder.whatDo.encode(reason)
      let decoded = try JSONDecoder.whatDo.decode(SyncRejectionReason.self, from: data)
      #expect(decoded == reason)
    }
  }

  @Test("MutationRejectionReason lifts onto the wire reason it maps to")
  func rejectionReasonBridge() {
    #expect(SyncRejectionReason(.tombstonedReference) == .tombstonedReference)
    #expect(SyncRejectionReason(.unknownEntity) == .unknownEntity)
    #expect(SyncRejectionReason(.malformedOperation) == .malformedOperation)
    #expect(SyncRejectionReason(.missingParent) == .missingParent)
    #expect(SyncRejectionReason(.kindConflict) == .kindConflict)
    #expect(SyncRejectionReason(.wouldOrphanChildren) == .wouldOrphanChildren)
  }

  @Test("an unknown SyncRejectionReason wire case degrades to .other")
  func unknownReasonDegradesToOther() throws {
    let withDetail = try JSONDecoder.whatDo.decode(
      SyncRejectionReason.self,
      from: Data(#"{"futureReason":{"_0":"detail from the future"}}"#.utf8)
    )
    #expect(withDetail == .other("detail from the future"))

    let withoutDetail = try JSONDecoder.whatDo.decode(
      SyncRejectionReason.self,
      from: Data(#"{"futureReason":{}}"#.utf8)
    )
    #expect(withoutDetail == .other("futureReason"))
  }

  @Test("the TypeScript action-slice fixture is generated by Swift's canonical wire coder")
  func actionSliceFixtureMatchesSwiftEncoding() throws {
    func uuid(_ value: String) throws -> UUID { try #require(UUID(uuidString: value)) }
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let t1 = t0.addingTimeInterval(1)
    let firstID = EntityID<Action>(rawValue: try uuid("00000000-0000-0000-0000-000000000010"))
    let secondID = EntityID<Action>(rawValue: try uuid("00000000-0000-0000-0000-000000000020"))
    let first = Action(id: firstID, title: "Build a skeleton", createdAt: t0)
    let second = Action(id: secondID, title: "Discard me", priority: .low, createdAt: t1)
    let mutations: [Mutation] = [
      .create(
        first,
        id: EntityID(rawValue: try uuid("00000000-0000-0000-0000-000000000101")),
        timestamp: t0,
        sequence: 1
      ),
      .setActionFields(
        firstID,
        [.title("Ship the skeleton"), .priority(.high), .dueDate(nil)],
        id: EntityID(rawValue: try uuid("00000000-0000-0000-0000-000000000102")),
        timestamp: t1,
        sequence: 2
      ),
      .create(
        second,
        id: EntityID(rawValue: try uuid("00000000-0000-0000-0000-000000000103")),
        timestamp: t1,
        sequence: 3
      ),
      .deleteAction(
        secondID,
        id: EntityID(rawValue: try uuid("00000000-0000-0000-0000-000000000104")),
        timestamp: t1,
        sequence: 4
      ),
    ]
    let state = WorldState.materialize(mutations)
    let generated = ActionSliceFixture(
      expected: .init(
        liveActions: state.liveActions,
        tombstonedActionIDs: state.tombstonedActions.sorted {
          $0.rawValue.uuidString < $1.rawValue.uuidString
        }
      ),
      generatedBy: "Swift JSONEncoder.whatDo",
      pullResponse: PullResponse(mutations: mutations, cursor: PullCursor(lastSequence: 4))
    )
    let fixtureURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("typescript/packages/core/fixtures/action-slice-v1.json")
    let fixtureData = try Data(contentsOf: fixtureURL)
    let fixture = try JSONDecoder.whatDo.decode(ActionSliceFixture.self, from: fixtureData)

    #expect(fixture == generated)
  }
}
