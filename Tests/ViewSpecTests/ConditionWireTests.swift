import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import ViewSpec

/// Pins ``Condition``'s wire format to known-good JSON literals (the same
/// discipline ``SharedMutationsTests/FieldChangeWireTests`` applies to
/// ``SharedMutations/FieldChange``) — presets sync (DO-35), so a future edit
/// that accidentally respells a case's encoding would silently break every
/// already-synced preset's round trip, and this suite turns that into a
/// failing test instead. Every literal below was captured from this
/// module's own encoder, not hand-typed, so the fixtures assert the actual
/// wire shape rather than a guessed one.
@Suite("Condition wire format") struct ConditionWireTests {
  private static let tagID = EntityID<SharedModels.Tag>(
    rawValue: UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()
  )
  private static let areaID = EntityID<Area>(
    rawValue: UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID()
  )
  private static let energyID = EntityID<EnergyOption>(
    rawValue: UUID(uuidString: "33333333-3333-3333-3333-333333333333") ?? UUID()
  )

  private static let pinned: [(json: String, expected: Condition)] = [
    (
      #"{"status":{"_0":{"op":"anyOf","values":["toDo","backlog"]}}}"#,
      .status(SetMatch(op: .anyOf, values: [.toDo, .backlog]))
    ),
    (
      #"{"tag":{"_0":{"op":"noneOf","values":["11111111-1111-1111-1111-111111111111"]}}}"#,
      .tag(SetMatch(op: .noneOf, values: [tagID]))
    ),
    (
      #"{"priority":{"_0":{"op":"anyOf","values":["high"]}}}"#,
      .priority(SetMatch(op: .anyOf, values: [.high]))
    ),
    (
      #"{"energy":{"_0":{"op":"anyOf","values":["33333333-3333-3333-3333-333333333333"]}}}"#,
      .energy(SetMatch(op: .anyOf, values: [energyID]))
    ),
    (
      #"{"area":{"_0":{"op":"anyOf","values":["22222222-2222-2222-2222-222222222222"]}}}"#,
      .area(SetMatch(op: .anyOf, values: [areaID]))
    ),
    (
      #"{"timeAvailable":{"_0":{"lessThanOrEqual":{"_0":1800}}}}"#,
      .timeAvailable(.lessThanOrEqual(1_800))
    ),
    (
      #"{"timeAvailable":{"_0":{"between":{"_0":600,"_1":1800}}}}"#,
      .timeAvailable(.between(600, 1_800))
    ), (#"{"due":{"_0":{"isOnOrBefore":{"_0":{"today":{}}}}}}"#, .due(.isOnOrBefore(.today))),
    (#"{"due":{"_0":{"isBefore":{"_0":{"endOfWeek":{}}}}}}"#, .due(.isBefore(.endOfWeek))),
    (
      #"{"due":{"_0":{"isAfter":{"_0":{"absolute":{"_0":"1970-01-01T00:00:00.000Z"}}}}}}"#,
      .due(.isAfter(.absolute(Date(timeIntervalSince1970: 0))))
    ), (#"{"due":{"_0":{"isWithinDays":{"_0":3}}}}"#, .due(.isWithinDays(3))),
    (#"{"due":{"_0":{"isSet":{}}}}"#, .due(.isSet)),
    (#"{"due":{"_0":{"isNotSet":{}}}}"#, .due(.isNotSet)),
    (
      #"{"deferred":{"_0":{"isOnOrBefore":{"_0":{"today":{}}}}}}"#, .deferred(.isOnOrBefore(.today))
    ),
    (#"{"planned":{"_0":{"isOnOrBefore":{"_0":{"today":{}}}}}}"#, .planned(.isOnOrBefore(.today))),
    (#"{"availability":{"_0":"blocked"}}"#, .availability(.blocked)),
    (#"{"topUrgency":{"count":12}}"#, .topUrgency(count: 12)),
  ]

  @Test("pinned JSON literals decode to the expected case") func pinnedLiteralsDecode() throws {
    for (json, expected) in Self.pinned {
      let decoded = try JSONDecoder.whatDo.decode(Condition.self, from: Data(json.utf8))
      #expect(decoded == expected, "literal \(json)")
    }
  }

  @Test("re-encoding a pinned case round-trips through the shared coders")
  func pinnedCasesRoundTrip() throws {
    for (_, condition) in Self.pinned {
      let data = try JSONEncoder.whatDo.encode(condition)
      let decoded = try JSONDecoder.whatDo.decode(Condition.self, from: data)
      #expect(decoded == condition)
    }
  }

  // MARK: - The `unknown` forward-compat carrier (DO-99 §4.2 call-out 4)

  @Test("an unrecognized single-key condition decodes to .unknown, preserving field and payload")
  func unrecognizedConditionDecodesToUnknown() throws {
    let json = #"{"futureField":{"n":2,"op":"weird"}}"#
    let decoded = try JSONDecoder.whatDo.decode(Condition.self, from: Data(json.utf8))
    #expect(
      decoded
        == .unknown(
          RawCondition(
            field: "futureField",
            payload: .object(["op": .string("weird"), "n": .number(2)])
          )
        )
    )
  }

  @Test("an unrecognized condition round-trips, never dropped")
  func unrecognizedConditionRoundTrips() throws {
    let json = #"{"futureField":{"n":2,"op":"weird"}}"#
    let decoded = try JSONDecoder.whatDo.decode(Condition.self, from: Data(json.utf8))
    let reencoded = try JSONEncoder.whatDo.encode(decoded)
    // `.sortedKeys` output formatting means the re-encoded bytes are
    // deterministic even though this module never preserved the *original*
    // key order — the payload's semantic content (every key and value) is
    // what must survive, and that's what this equality proves. This
    // fixture's number (`2`) happens to also be byte-identical after
    // round-tripping, but that's incidental to small integers, not a
    // guarantee for every payload — see `largeIntegerPayloadRoundTripsExactly`
    // below for a case where the *value* survives but the literal text
    // could not (a `Double`-backed carrier would corrupt the value itself).
    #expect(String(data: reencoded, encoding: .utf8) == json)
  }

  @Test("a payload number beyond 2^53 survives round-tripping exactly, not lossily through Double")
  func largeIntegerPayloadRoundTripsExactly() throws {
    // 2^53 + 1 — the smallest integer a `Double` cannot represent exactly.
    // Decoded and re-encoded through a `Double`-backed `JSONValue.number`,
    // this silently becomes `9007199254740992` (off by one, no error raised)
    // — exactly the corruption `JSONValue.number(Decimal)` exists to rule
    // out for a forward-compat payload this build cannot otherwise validate.
    let json = #"{"futureField":{"n":9007199254740993}}"#
    let decoded = try JSONDecoder.whatDo.decode(Condition.self, from: Data(json.utf8))
    let reencoded = try JSONEncoder.whatDo.encode(decoded)
    #expect(String(data: reencoded, encoding: .utf8) == json)
  }

  @Test(
    "a known field name with a malformed payload also degrades to .unknown, not a decode failure"
  ) func malformedKnownPayloadDegradesToUnknown() throws {
    // `status`'s payload should be a `SetMatch<ActionStatusCategory>` object,
    // not a bare string — this exercises the "known key, unparseable shape"
    // branch of the try-Known-then-raw fallback (see `Condition.swift`'s
    // `init(from:)`), a deliberate choice: one corrupted row degrades to
    // "ignored on this device" rather than failing the whole preset's decode.
    let json = #"{"status":"not-a-set-match"}"#
    let decoded = try JSONDecoder.whatDo.decode(Condition.self, from: Data(json.utf8))
    guard case .unknown(let raw) = decoded else {
      Issue.record("expected .unknown, got \(decoded)")
      return
    }
    #expect(raw.field == "status")
    #expect(raw.payload == .string("not-a-set-match"))
  }
}
