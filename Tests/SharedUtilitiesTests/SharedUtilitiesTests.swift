import Foundation
import TestSupport
import Testing

@testable import SharedUtilities

private enum Action {}
private enum Project {}
private enum ExpectedError: Error { case thrown }

private let zeroUUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
private let oneUUID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))

@Suite("SharedUtilities") struct SharedUtilitiesTests {
  @Suite("ID generation") struct IDGeneration {
    @Test("generate() draws from the supplied context") func generateUsesSuppliedContext() {
      var context = Context.current
      context.uuid = incrementingUUID()
      Context.$current.withValue(context) {
        let first = EntityID<Action>.generate()
        let second = EntityID<Action>.generate()
        #expect(first == EntityID<Action>(rawValue: zeroUUID))
        #expect(second == EntityID<Action>(rawValue: oneUUID))
        #expect(first != second)
      }
    }

    @Test("generate() is deterministic under a constant generator") func generateWithConstantUUID()
    {
      let fixed = UUID()
      var context = Context.current
      context.uuid = { fixed }
      Context.$current.withValue(context) {
        #expect(EntityID<Action>.generate() == EntityID<Action>(rawValue: fixed))
      }
    }

    @Test("incrementing UUIDs remain unique beyond one byte under concurrency")
    func incrementsBeyondOneByte() async {
      let uuid = incrementingUUID()
      var values: [UUID] = []
      await withTaskGroup(of: UUID.self) { group in
        for _ in 0...256 { group.addTask { uuid() } }
        for await value in group { values.append(value) }
      }
      #expect(Set(values).count == 257)
      #expect(values.contains(UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0))))
    }

    @Test("IDs for different entity tags are distinct types") func idsArePhantomTyped() {
      let actionID = EntityID<Action>(rawValue: zeroUUID)
      let projectID = EntityID<Project>(rawValue: zeroUUID)
      // Same underlying UUID, but the compiler keeps the two types apart —
      // this line wouldn't type-check if it didn't:
      // let _: EntityID<Action> = projectID
      #expect(actionID.rawValue == projectID.rawValue)
    }
  }

  @Suite("Clock") struct ClockTests {
    @Test("currentDate() draws from the supplied context") func currentDateUsesSuppliedContext() {
      let fixed = Date(timeIntervalSince1970: 1_700_000_000)
      var context = Context.current
      context.date = { fixed }
      Context.$current.withValue(context) { #expect(currentDate() == fixed) }
    }
  }

  @Suite("Context isolation") struct ContextIsolationTests {
    @Test("nested overrides restore the outer context after a throw")
    func nestedThrowRestoresOuterContext() {
      let outerDate = Date(timeIntervalSince1970: 1)
      let innerDate = Date(timeIntervalSince1970: 2)
      var outer = Context.current
      outer.date = { outerDate }

      Context.$current.withValue(outer) {
        do {
          var inner = Context.current
          inner.date = { innerDate }
          try Context.$current.withValue(inner) {
            #expect(currentDate() == innerDate)
            throw ExpectedError.thrown
          }
        } catch { #expect(error is ExpectedError) }
        #expect(currentDate() == outerDate)
      }
    }

    @Test("concurrent child overrides do not leak into siblings")
    func concurrentOverridesAreIsolated() async {
      let firstDate = Date(timeIntervalSince1970: 1)
      let secondDate = Date(timeIntervalSince1970: 2)
      var firstContext = Context.current
      firstContext.date = { firstDate }
      firstContext.uuid = { zeroUUID }
      var secondContext = Context.current
      secondContext.date = { secondDate }
      secondContext.uuid = { oneUUID }

      async let first = Context.$current.withValue(firstContext) {
        await Task.yield()
        return (currentDate(), EntityID<Action>.generate().rawValue)
      }
      async let second = Context.$current.withValue(secondContext) {
        await Task.yield()
        return (currentDate(), EntityID<Action>.generate().rawValue)
      }

      let values = await (first, second)
      #expect(values.0 == (firstDate, zeroUUID))
      #expect(values.1 == (secondDate, oneUUID))
    }
  }

  @Suite("JSON") struct JSONTests {
    struct Envelope: Codable, Equatable { var createdAt: Date }

    @Test("UUID JSON uses canonical uppercase spelling without requiring RFC version bits")
    func uuidWireSpelling() throws {
      let lower = try #require(UUID(uuidString: "aaaaaaaa-aaaa-0aaa-0aaa-aaaaaaaaaaaa"))
      let upper = try #require(UUID(uuidString: "AAAAAAAA-AAAA-0AAA-0AAA-AAAAAAAAAAAA"))

      #expect(lower == upper)
      #expect(
        String(decoding: try JSONEncoder.whatDo.encode(lower), as: UTF8.self)
          == #""AAAAAAAA-AAAA-0AAA-0AAA-AAAAAAAAAAAA""#
      )
    }

    @Test("encode/decode round-trips through the shared date format") func roundTrips() throws {
      let date = Date(timeIntervalSince1970: 1_700_000_000.123)
      let envelope = Envelope(createdAt: date)

      let data = try JSONEncoder.whatDo.encode(envelope)
      let decoded = try JSONDecoder.whatDo.decode(Envelope.self, from: data)

      // Fractional-second ISO 8601 has millisecond precision; compare at
      // that granularity rather than exact Double equality.
      #expect(abs(decoded.createdAt.timeIntervalSince1970 - date.timeIntervalSince1970) < 0.001)
    }

    @Test("dates encode as ISO 8601 strings with fractional seconds") func encodesAsISO8601() throws
    {
      let envelope = Envelope(createdAt: Date(timeIntervalSince1970: 0))
      let data = try JSONEncoder.whatDo.encode(envelope)
      let json = String(decoding: data, as: UTF8.self)

      #expect(json.contains("1970-01-01T00:00:00.000Z"))
    }

    @Test("output keys are sorted for deterministic byte-for-byte encoding") func sortsKeys() throws
    {
      struct Multi: Codable {
        var zebra: Int
        var apple: Int
      }
      let data = try JSONEncoder.whatDo.encode(Multi(zebra: 1, apple: 2))
      let json = String(decoding: data, as: UTF8.self)

      let appleIndex = json.firstIndex(of: "a")
      let zebraIndex = json.firstIndex(of: "z")
      #expect(appleIndex != nil)
      #expect(zebraIndex != nil)
      if let appleIndex, let zebraIndex { #expect(appleIndex < zebraIndex) }
    }

    @Test("decoding rejects non-ISO-8601 date strings") func rejectsInvalidDates() {
      let json = Data(#"{"createdAt":"not-a-date"}"#.utf8)
      #expect(throws: (any Error).self) { try JSONDecoder.whatDo.decode(Envelope.self, from: json) }
    }
  }
}
