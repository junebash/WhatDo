/// The JSON that events, records and sync messages are written in, which only carries strings, integers, booleans,
/// arrays and objects: nothing WhatDo sends or reads has a fraction, so numbers are integers and a double is a decoding
/// failure. Foundation-free, so the web app's Embedded build shares it with the Mac and the server.
public enum JSON: Sendable {
  case null
  case bool(Bool)
  case int(Int64)
  case string(String)
  case array([JSON])
  /// In the order written. The objects here are small, so finding a key by scanning beats hashing.
  case object([(String, JSON)])

  public subscript(key: String) -> JSON? {
    guard case .object(let fields) = self else { return nil }
    for (name, value) in fields where name == key { return value }
    return nil
  }

  public var string: String? { if case .string(let value) = self { value } else { nil } }
  public var int: Int? { if case .int(let value) = self { Int(exactly: value) } else { nil } }
  public var int64: Int64? { if case .int(let value) = self { value } else { nil } }
  public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
  public var array: [JSON]? { if case .array(let value) = self { value } else { nil } }

  /// Nil for anything that isn't one JSON value of the kinds above.
  public static func parse(_ bytes: UnsafeBufferPointer<UInt8>) -> JSON? {
    var parser = Parser(bytes: bytes)
    guard let value = parser.value() else { return nil }
    parser.skipSpace()
    return parser.at == bytes.count ? value : nil
  }

  public static func parse(_ text: String) -> JSON? {
    var text = text
    return text.withUTF8 { parse($0) }
  }

  /// The value as JSON text.
  public var text: String {
    var writer = JSONWriter()
    writer.value(self)
    return String(decoding: writer.bytes, as: UTF8.self)
  }
}

private struct Parser {
  let bytes: UnsafeBufferPointer<UInt8>
  var at = 0

  mutating func skipSpace() {
    while at < bytes.count, bytes[at] == 0x20 || bytes[at] == 0x0A || bytes[at] == 0x0D || bytes[at] == 0x09 {
      at += 1
    }
  }

  mutating func take(_ byte: UInt8) -> Bool {
    skipSpace()
    guard at < bytes.count, bytes[at] == byte else { return false }
    at += 1
    return true
  }

  mutating func word(_ text: StaticString) -> Bool {
    let count = text.utf8CodeUnitCount
    guard bytes.count - at >= count else { return false }
    for i in 0..<count where bytes[at + i] != text.utf8Start[i] { return false }
    at += count
    return true
  }

  mutating func value() -> JSON? {
    skipSpace()
    guard at < bytes.count else { return nil }
    switch bytes[at] {
    case UInt8(ascii: "{"):
      at += 1
      var fields: [(String, JSON)] = []
      if take(UInt8(ascii: "}")) { return .object(fields) }
      repeat {
        skipSpace()
        guard let key = string(), take(UInt8(ascii: ":")), let value = value() else { return nil }
        fields.append((key, value))
      } while take(UInt8(ascii: ","))
      return take(UInt8(ascii: "}")) ? .object(fields) : nil
    case UInt8(ascii: "["):
      at += 1
      var values: [JSON] = []
      if take(UInt8(ascii: "]")) { return .array(values) }
      repeat {
        guard let value = value() else { return nil }
        values.append(value)
      } while take(UInt8(ascii: ","))
      return take(UInt8(ascii: "]")) ? .array(values) : nil
    case UInt8(ascii: "\""): return string().map { .string($0) }
    case UInt8(ascii: "t"): return word("true") ? .bool(true) : nil
    case UInt8(ascii: "f"): return word("false") ? .bool(false) : nil
    case UInt8(ascii: "n"): return word("null") ? .null : nil
    default: return integer().map { .int($0) }
    }
  }

  mutating func integer() -> Int64? {
    let negative = at < bytes.count && bytes[at] == UInt8(ascii: "-")
    if negative { at += 1 }
    let start = at
    var value: Int64 = 0
    while at < bytes.count, bytes[at] >= UInt8(ascii: "0"), bytes[at] <= UInt8(ascii: "9") {
      let (times, overflow) = value.multipliedReportingOverflow(by: 10)
      guard !overflow else { return nil }
      value = times + Int64(bytes[at] - UInt8(ascii: "0"))
      at += 1
    }
    return at == start ? nil : negative ? -value : value
  }

  mutating func string() -> String? {
    guard at < bytes.count, bytes[at] == UInt8(ascii: "\"") else { return nil }
    at += 1
    var out: [UInt8] = []
    while at < bytes.count {
      let byte = bytes[at]
      at += 1
      switch byte {
      case UInt8(ascii: "\""):
        return String(decoding: out, as: UTF8.self)
      case UInt8(ascii: "\\"):
        guard at < bytes.count else { return nil }
        let escape = bytes[at]
        at += 1
        switch escape {
        case UInt8(ascii: "n"): out.append(0x0A)
        case UInt8(ascii: "t"): out.append(0x09)
        case UInt8(ascii: "r"): out.append(0x0D)
        case UInt8(ascii: "b"): out.append(0x08)
        case UInt8(ascii: "f"): out.append(0x0C)
        case UInt8(ascii: "u"):
          guard var unit = hex() else { return nil }
          // A character outside the Basic Multilingual Plane is written as a surrogate pair of escapes.
          if unit >= 0xD800, unit < 0xDC00, word("\\u"), let low = hex(), low >= 0xDC00, low < 0xE000 {
            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
          }
          // JavaScript strings can hold a lone surrogate, which no Swift string can.
          UTF8.encode(Unicode.Scalar(unit) ?? "\u{FFFD}") { out.append($0) }
        default: out.append(escape)
        }
      default:
        out.append(byte)
      }
    }
    return nil
  }

  mutating func hex() -> UInt32? {
    guard bytes.count - at >= 4 else { return nil }
    var value: UInt32 = 0
    for _ in 0..<4 {
      let byte = bytes[at]
      let digit: UInt8
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
      case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
      default: return nil
      }
      value = value * 16 + UInt32(digit)
      at += 1
    }
    return value
  }
}

/// Writes JSON straight into bytes, which is what the web app reads back. Commas go in by themselves: every value
/// or key written after another one in the same container gets one.
public struct JSONWriter {
  public var bytes: [UInt8] = []
  private var needsComma = false

  public init() {}

  private mutating func separate() {
    if needsComma { bytes.append(UInt8(ascii: ",")) }
    needsComma = true
  }

  private mutating func raw(_ text: StaticString) {
    bytes.append(contentsOf: UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount))
  }

  public mutating func beginObject() {
    separate()
    bytes.append(UInt8(ascii: "{"))
    needsComma = false
  }

  public mutating func endObject() {
    bytes.append(UInt8(ascii: "}"))
    needsComma = true
  }

  public mutating func beginArray() {
    separate()
    bytes.append(UInt8(ascii: "["))
    needsComma = false
  }

  public mutating func endArray() {
    bytes.append(UInt8(ascii: "]"))
    needsComma = true
  }

  public mutating func key(_ name: StaticString) {
    separate()
    bytes.append(UInt8(ascii: "\""))
    raw(name)
    raw("\":")
    needsComma = false
  }

  /// A key that isn't known when the code is written, such as one in a value being passed on.
  public mutating func key(_ name: String) {
    string(name)
    bytes.append(UInt8(ascii: ":"))
    needsComma = false
  }

  /// Writes a parsed value back out, keys in the order they were read.
  public mutating func value(_ value: JSON) {
    switch value {
    case .null: null()
    case .bool(let flag): bool(flag)
    case .int(let number): int(number)
    case .string(let text): string(text)
    case .array(let values):
      beginArray()
      for value in values { self.value(value) }
      endArray()
    case .object(let fields):
      beginObject()
      for (name, value) in fields {
        key(name)
        self.value(value)
      }
      endObject()
    }
  }

  /// Writes JSON text written elsewhere, such as an event as it's stored, as one value. It must be one whole value.
  public mutating func json(_ text: String) {
    separate()
    bytes.append(contentsOf: text.utf8)
  }

  public mutating func null() {
    separate()
    raw("null")
  }

  public mutating func bool(_ value: Bool) {
    separate()
    if value { raw("true") } else { raw("false") }
  }

  public mutating func int<T: BinaryInteger>(_ value: T) {
    separate()
    if value < 0 { bytes.append(UInt8(ascii: "-")) }
    var magnitude = UInt64(value.magnitude)
    let start = bytes.count
    repeat {
      bytes.append(UInt8(ascii: "0") + UInt8(magnitude % 10))
      magnitude /= 10
    } while magnitude > 0
    bytes[start...].reverse()
  }

  /// In the shortest form that reads back as the same double, as JavaScript writes it (bar a trailing ".0").
  public mutating func double(_ value: Double) {
    separate()
    bytes.append(contentsOf: "\(value)".utf8)
  }

  public mutating func string(_ value: String) {
    separate()
    bytes.append(UInt8(ascii: "\""))
    for byte in value.utf8 {
      switch byte {
      case UInt8(ascii: "\""): raw("\\\"")
      case UInt8(ascii: "\\"): raw("\\\\")
      // The short escapes JSON.stringify writes, so text matches what JavaScript would write byte for byte.
      case 0x0A: raw("\\n")
      case 0x09: raw("\\t")
      case 0x0D: raw("\\r")
      case 0x08: raw("\\b")
      case 0x0C: raw("\\f")
      case 0..<0x20:
        let hex: StaticString = "0123456789abcdef"
        raw("\\u00")
        bytes.append(hex.utf8Start[Int(byte >> 4)])
        bytes.append(hex.utf8Start[Int(byte & 0xF)])
      default: bytes.append(byte)
      }
    }
    bytes.append(UInt8(ascii: "\""))
  }
}
