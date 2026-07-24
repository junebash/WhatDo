import Foundation
import Testing

@testable import ViewSpec

/// Golden-fixture coverage for ``ResultLimit`` and ``SortSpec``'s wire
/// shapes — the container-level types around ``Condition``. See
/// ``ConditionWireTests`` for the condition-level fixtures and
/// ``TodayPresetTests`` for the full ``ViewSpec``/``Preset`` shape (Today's
/// own value, DO-34). Every literal here was likewise captured from this
/// module's own encoder.
@Suite("ViewSpec wire format") struct ViewSpecWireTests {
  @Test("ResultLimit.all encodes as an empty-payload case") func resultLimitAllWire() throws {
    let data = try JSONEncoder.whatDo.encode(ResultLimit.all)
    #expect(String(data: data, encoding: .utf8) == #"{"all":{}}"#)
    let decoded = try JSONDecoder.whatDo.decode(ResultLimit.self, from: data)
    #expect(decoded == .all)
  }

  @Test("ResultLimit.top(N) round-trips its count") func resultLimitTopWire() throws {
    let json = #"{"top":{"_0":5}}"#
    let decoded = try JSONDecoder.whatDo.decode(ResultLimit.self, from: Data(json.utf8))
    #expect(decoded == .top(5))
    let reencoded = try JSONEncoder.whatDo.encode(decoded)
    #expect(String(data: reencoded, encoding: .utf8) == json)
  }

  @Test("SortSpec pins field and direction keys") func sortSpecWire() throws {
    let json = #"{"direction":"ascending","field":"dueDate"}"#
    let decoded = try JSONDecoder.whatDo.decode(SortSpec.self, from: Data(json.utf8))
    #expect(decoded == SortSpec(field: .dueDate, direction: .ascending))
    let reencoded = try JSONEncoder.whatDo.encode(decoded)
    #expect(String(data: reencoded, encoding: .utf8) == json)
  }

  @Test("a full ViewSpec round-trips through the shared coders") func viewSpecRoundTrips() throws {
    // An arbitrary but representative `ViewSpec` — one condition per shape
    // category — independent of any particular preset's value (Today's own
    // wire shape is pinned separately in `TodayPresetTests`, DO-34).
    let json = """
      {"displayMode":"rankedList","filter":{"conditions":[{"planned":{"_0":{"isOnOrBefore":{"_0":\
      {"today":{}}}}}},{"due":{"_0":{"isOnOrBefore":{"_0":{"today":{}}}}}},{"topUrgency":{"count"\
      :3}}],"match":"any"},"grouping":"none","includeInbox":true,"limit":{"all":{}},"sort":{"dir\
      ection":"descending","field":"urgency"}}
      """
    let expected = ViewSpec(
      filter: ViewFilter(
        match: .any,
        conditions: [
          .planned(.isOnOrBefore(.today)), .due(.isOnOrBefore(.today)), .topUrgency(count: 3),
        ]
      ),
      sort: .urgencyDescending
    )
    let decoded = try JSONDecoder.whatDo.decode(ViewSpec.self, from: Data(json.utf8))
    #expect(decoded == expected)
    let reencoded = try JSONEncoder.whatDo.encode(decoded)
    #expect(String(data: reencoded, encoding: .utf8) == json)
  }
}
