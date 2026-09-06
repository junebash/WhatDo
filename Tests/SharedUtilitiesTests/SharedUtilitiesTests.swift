import Dependencies
import Foundation
import Testing

@testable import SharedUtilities

private enum Action {}
private enum Project {}

@Suite("SharedUtilities") struct SharedUtilitiesTests {
  @Suite("ID generation") struct IDGeneration {
    @Test("generate() draws from the injected uuid dependency") func generateUsesInjectedUUID() {
      withDependencies {
        $0.uuid = .incrementing
      } operation: {
        let first = EntityID<Action>.generate()
        let second = EntityID<Action>.generate()
        #expect(first == EntityID<Action>(rawValue: UUID(0)))
        #expect(second == EntityID<Action>(rawValue: UUID(1)))
        #expect(first != second)
      }
    }

    @Test("generate() is deterministic under a constant generator") func generateWithConstantUUID()
    {
      let fixed = UUID()
      withDependencies {
        $0.uuid = .constant(fixed)
      } operation: {
        #expect(EntityID<Action>.generate() == EntityID<Action>(rawValue: fixed))
      }
    }

    @Test("IDs for different entity tags are distinct types") func idsArePhantomTyped() {
      let actionID = EntityID<Action>(rawValue: UUID(0))
      let projectID = EntityID<Project>(rawValue: UUID(0))
      // Same underlying UUID, but the compiler keeps the two types apart —
      // this line wouldn't type-check if it didn't:
      // let _: EntityID<Action> = projectID
      #expect(actionID.rawValue == projectID.rawValue)
    }
  }

  @Suite("Clock") struct ClockTests {
    @Test("currentDate() draws from the injected date dependency")
    func currentDateUsesInjectedDate() {
      let fixed = Date(timeIntervalSince1970: 1_700_000_000)
      withDependencies {
        $0.date = .constant(fixed)
      } operation: {
        #expect(currentDate() == fixed)
      }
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
