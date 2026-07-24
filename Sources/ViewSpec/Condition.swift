import Foundation
import SharedModels
import SharedUtilities
import Tagged

/// One row in a ``ViewFilter``'s condition list: a typed, field-keyed
/// predicate over a single field (DO-99 §4.1). Modeled as an enum — not a
/// generic `(field, operator, value)` triple — so a condition can never
/// pair the wrong operator or value shape with a field: "is any of" only
/// exists for set-valued fields, "≤" only for the duration field, and so on.
/// The editor's Field/Operator menus (DO-99 §3.3) are a UI-layer
/// enumeration over these cases, not a separate source of truth.
///
/// ``unknown`` is the forward-compatibility escape hatch (DO-99 §4.2
/// call-out 4): see ``RawCondition`` and this type's hand-written `Codable`
/// conformance below.
public enum Condition: Equatable, Sendable, Hashable {
  case status(SetMatch<ActionStatusCategory>)
  case tag(SetMatch<EntityID<Tag>>)
  case priority(SetMatch<Priority>)
  case energy(SetMatch<EntityID<EnergyOption>>)
  case area(SetMatch<EntityID<Area>>)
  /// Seconds — matches ``SharedModels/Action/timeAvailable``'s storage unit;
  /// human-friendly bucketing (5 / 15 / 30 min …) is a display-layer concern
  /// (DO-99 §3.3), not this type's.
  case timeAvailable(RangeMatch<Int>)
  case due(DateMatch)
  case deferred(DateMatch)
  case planned(DateMatch)
  case availability(Availability)
  /// A rank-relative membership rule, not a value comparison: "this
  /// candidate is among the `count` highest-scored candidates in the base
  /// pool" (DO-99 §3.3/§4.2 call-out 2). Can only be resolved once every
  /// candidate has been scored — see
  /// ``evaluate(view:candidates:scores:now:visibility:)``'s two-pass
  /// structure.
  case topUrgency(count: Int)
  /// An unrecognized condition, preserved verbatim. Renders as a disabled
  /// row in an editor ("Unknown filter — ignored on this device," DO-99
  /// §3.7) and never matches during evaluation — see
  /// ``ViewFilter/matches(_:rankSets:now:calendar:)``.
  case unknown(RawCondition)
}

extension Condition: Codable {
  /// Mirrors every non-``unknown`` case 1:1. Its compiler-synthesized
  /// `Codable` conformance is the single source of truth for each known
  /// condition's wire shape (the same `{"caseName":{"label":value}}`
  /// convention ``SharedMutations/FieldChange`` already established), so
  /// ``Condition``'s hand-written conformance only has to add the
  /// ``unknown`` fallback around it rather than re-specify every case's
  /// encoding by hand.
  private enum Known: Codable, Equatable, Hashable {
    case status(SetMatch<ActionStatusCategory>)
    case tag(SetMatch<EntityID<Tag>>)
    case priority(SetMatch<Priority>)
    case energy(SetMatch<EntityID<EnergyOption>>)
    case area(SetMatch<EntityID<Area>>)
    case timeAvailable(RangeMatch<Int>)
    case due(DateMatch)
    case deferred(DateMatch)
    case planned(DateMatch)
    case availability(Availability)
    case topUrgency(count: Int)
  }

  private var known: Known? {
    switch self {
    case .status(let match): return .status(match)
    case .tag(let match): return .tag(match)
    case .priority(let match): return .priority(match)
    case .energy(let match): return .energy(match)
    case .area(let match): return .area(match)
    case .timeAvailable(let match): return .timeAvailable(match)
    case .due(let match): return .due(match)
    case .deferred(let match): return .deferred(match)
    case .planned(let match): return .planned(match)
    case .availability(let match): return .availability(match)
    case .topUrgency(let count): return .topUrgency(count: count)
    case .unknown: return nil
    }
  }

  private init(known: Known) {
    switch known {
    case .status(let match): self = .status(match)
    case .tag(let match): self = .tag(match)
    case .priority(let match): self = .priority(match)
    case .energy(let match): self = .energy(match)
    case .area(let match): self = .area(match)
    case .timeAvailable(let match): self = .timeAvailable(match)
    case .due(let match): self = .due(match)
    case .deferred(let match): self = .deferred(match)
    case .planned(let match): self = .planned(match)
    case .availability(let match): self = .availability(match)
    case .topUrgency(let count): self = .topUrgency(count: count)
    }
  }

  public init(from decoder: Decoder) throws {
    // Try every known case first. `Decoder`'s underlying storage (Foundation's
    // `JSONDecoder`) is a read-only value tree, so a failed decode attempt
    // never consumes or mutates it — retrying with a different target type
    // against the same `decoder` below is safe. A known field name whose
    // *payload* happens to be malformed also falls through to `.unknown`
    // rather than throwing — a deliberate choice: a preset with one
    // corrupted row degrades to "ignored on this device" instead of failing
    // to decode the entire preset.
    if let known = try? Known(from: decoder) {
      self.init(known: known)
      return
    }
    let container = try decoder.container(keyedBy: DynamicCodingKey.self)
    guard container.allKeys.count == 1, let key = container.allKeys.first else {
      throw DecodingError.dataCorruptedError(
        in: try decoder.singleValueContainer(),
        debugDescription: "Expected a condition object with exactly one key naming its case"
      )
    }
    let payload = try container.decode(JSONValue.self, forKey: key)
    self = .unknown(RawCondition(field: key.stringValue, payload: payload))
  }

  public func encode(to encoder: Encoder) throws {
    switch self {
    case .unknown(let raw):
      // Re-emit the `{field: payload}` shape it was decoded from, so an
      // unrecognized condition round-trips rather than being silently
      // dropped (DO-99 §4.2 call-out 4). "Round-trips" means the payload's
      // numeric value and structure survive intact (see ``JSONValue``'s
      // `.number` case) — not a guarantee of byte-identical re-encoded text
      // for every input; e.g. `.sortedKeys` re-orders object keys, and a
      // scientific-notation numeral re-encodes in expanded form.
      var container = encoder.container(keyedBy: DynamicCodingKey.self)
      try container.encode(raw.payload, forKey: DynamicCodingKey(stringValue: raw.field))
    default:
      // Every other case has a `known` mirror by construction (see
      // `known`/`init(known:)` above); `try known?.encode` never actually
      // no-ops here, but spelling it as an optional chain — rather than a
      // force-unwrap — costs nothing and keeps this file crash-free even if
      // that invariant is ever violated by a future edit.
      try known?.encode(to: encoder)
    }
  }
}
