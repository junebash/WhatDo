import Foundation

/// A minimal, general-purpose JSON value — used only to carry an
/// unrecognized ``Condition`` payload verbatim inside ``RawCondition``.
/// WhatDo has no existing "any JSON" type; this module is the first to need
/// one (decoding a condition this build doesn't know how to interpret,
/// DO-99 §3.7/§5), and the need is scoped narrowly enough that a small local
/// type beats reaching for a third-party dependency.
public indirect enum JSONValue: Codable, Equatable, Sendable, Hashable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else if let value = try? container.decode([String: JSONValue].self) {
      self = .object(value)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Unsupported JSON value")
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

/// An unrecognized ``Condition`` case, preserved verbatim across decode →
/// encode (DO-99 §4.2 call-out 4). A preset authored on a newer client can
/// carry a condition case this build doesn't know about — filtering, a
/// serialized synced ``Preset`` (DO-35) must never fail to decode over that,
/// and must never silently drop the unknown condition when this build later
/// re-encodes and re-syncs the preset. `field` is the single JSON key the
/// unrecognized case was nested under (the case name, in the synthesized-
/// Codable convention every other ``Condition`` case uses); `payload` is
/// whatever that key's value was.
public struct RawCondition: Codable, Equatable, Sendable, Hashable {
  public var field: String
  public var payload: JSONValue

  public init(field: String, payload: JSONValue) {
    self.field = field
    self.payload = payload
  }
}

/// A `CodingKey` for whatever single field name a JSON object happens to
/// carry — used only by ``Condition``'s hand-written `Codable` to read/write
/// the one key naming a condition's case, known or not.
struct DynamicCodingKey: CodingKey {
  var stringValue: String
  var intValue: Int? { nil }

  init(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { nil }
}
