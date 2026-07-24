import Foundation
import SharedModels
import SharedMutations
import SharedUtilities
import Testing
import URLRouting

@testable import SharedAPI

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
}
