/// A JSON document, parsed without Foundation so the vector checks run the same in the Mac's tests and in the
/// Embedded Wasm build. Object keys carry no order, as in the vectors.
public indirect enum JSONValue: Equatable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public subscript(key: String) -> JSONValue? {
    if case .object(let fields) = self { fields[key] } else { nil }
  }

  public var string: String? { if case .string(let value) = self { value } else { nil } }
  public var number: Double? { if case .number(let value) = self { value } else { nil } }
  public var int: Int? { number.map { Int($0) } }
  public var array: [JSONValue]? { if case .array(let value) = self { value } else { nil } }
  public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }

  /// Nil for anything that isn't one JSON value.
  public static func parse(_ bytes: [UInt8]) -> JSONValue? {
    var parser = Parser(bytes: bytes)
    guard let value = parser.value() else { return nil }
    parser.skipSpace()
    return parser.at == bytes.count ? value : nil
  }

  /// Compact, for messages.
  public var rendered: String {
    switch self {
    case .null: "null"
    case .bool(let value): value ? "true" : "false"
    case .number(let value): value == value.rounded() && abs(value) < 1e15 ? "\(Int64(value))" : "\(value)"
    case .string(let value): "\"\(value)\""
    case .array(let values): "[" + values.map { $0.rendered }.joined(separator: ",") + "]"
    case .object(let fields):
      "{" + fields.keys.sorted().map { "\"\($0)\":\(fields[$0]!.rendered)" }.joined(separator: ",") + "}"
    }
  }

  /// Where `actual` differs from `self`, one line per difference, each naming its path.
  public func differences(_ actual: JSONValue, at path: String = "") -> [String] {
    switch (self, actual) {
    case (.object(let expected), .object(let got)):
      return Set(expected.keys).union(got.keys).sorted().flatMap { key in
        let here = "\(path).\(key)"
        switch (expected[key], got[key]) {
        case (let x?, let y?): return x.differences(y, at: here)
        case (let x?, nil): return ["\(here): expected \(x.rendered), missing"]
        case (nil, let y?): return ["\(here): unexpected \(y.rendered)"]
        case (nil, nil): return []
        }
      }
    case (.array(let expected), .array(let got)) where expected.count == got.count:
      return zip(expected, got).enumerated().flatMap { i, pair in pair.0.differences(pair.1, at: "\(path)[\(i)]") }
    default:
      return self == actual ? [] : ["\(path): expected \(rendered), got \(actual.rendered)"]
    }
  }
}

private struct Parser {
  let bytes: [UInt8]
  var at = 0

  mutating func skipSpace() {
    while at < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[at]) { at += 1 }
  }

  mutating func value() -> JSONValue? {
    skipSpace()
    guard at < bytes.count else { return nil }
    switch bytes[at] {
    case UInt8(ascii: "{"):
      at += 1
      var fields: [String: JSONValue] = [:]
      skipSpace()
      if take("}") { return .object(fields) }
      repeat {
        skipSpace()
        guard let key = string() else { return nil }
        skipSpace()
        guard take(":"), let value = value() else { return nil }
        fields[key] = value
        skipSpace()
      } while take(",")
      return take("}") ? .object(fields) : nil
    case UInt8(ascii: "["):
      at += 1
      var values: [JSONValue] = []
      skipSpace()
      if take("]") { return .array(values) }
      repeat {
        guard let value = value() else { return nil }
        values.append(value)
        skipSpace()
      } while take(",")
      return take("]") ? .array(values) : nil
    case UInt8(ascii: "\""):
      return string().map { .string($0) }
    case UInt8(ascii: "t"):
      return word("true") ? .bool(true) : nil
    case UInt8(ascii: "f"):
      return word("false") ? .bool(false) : nil
    case UInt8(ascii: "n"):
      return word("null") ? .null : nil
    default:
      let start = at
      while at < bytes.count, "+-.eE0123456789".utf8.contains(bytes[at]) { at += 1 }
      return Double(String(decoding: bytes[start..<at], as: UTF8.self)).map { .number($0) }
    }
  }

  mutating func take(_ character: Unicode.Scalar) -> Bool {
    guard at < bytes.count, bytes[at] == UInt8(ascii: character) else { return false }
    at += 1
    return true
  }

  mutating func word(_ text: String) -> Bool {
    let utf8 = Array(text.utf8)
    guard bytes.count - at >= utf8.count, Array(bytes[at..<at + utf8.count]) == utf8 else { return false }
    at += utf8.count
    return true
  }

  mutating func string() -> String? {
    guard take("\"") else { return nil }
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
          // A surrogate pair is written as two escapes.
          if (0xD800..<0xDC00).contains(unit), word("\\u"), let low = hex() {
            unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)
          }
          guard let scalar = Unicode.Scalar(unit) else { return nil }
          UTF8.encode(scalar) { out.append($0) }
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
    for byte in bytes[at..<at + 4] {
      let digit: UInt8
      switch byte {
      case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
      case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
      case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
      default: return nil
      }
      value = value * 16 + UInt32(digit)
    }
    at += 4
    return value
  }
}
