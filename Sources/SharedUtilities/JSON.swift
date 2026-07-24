import Foundation

/// The shared JSON date format used on the wire between client and server:
/// ISO 8601 with fractional (millisecond) seconds, always UTC.
///
/// Mutation ordering ties are broken by field timestamp (PRD §8.10), so the
/// wire format needs sub-second precision and — more importantly — client
/// and server must agree on the exact same format, or a round-tripped date
/// could drift and break equality/ordering checks. Both sides get their
/// encoder/decoder from this file rather than constructing their own, so
/// they can never quietly diverge.
private struct WhatDoISO8601Formatter: @unchecked Sendable {
  let formatter: ISO8601DateFormatter

  init() {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    self.formatter = formatter
  }

  func string(from date: Date) -> String { formatter.string(from: date) }

  func date(from string: String) -> Date? { formatter.date(from: string) }
}

// `ISO8601DateFormatter` isn't `Sendable`, but it's read-only after
// `init` here (`formatOptions` is only ever set once, above), so sharing one
// instance across concurrent encode/decode calls is safe in practice.
private let whatDoISO8601Formatter = WhatDoISO8601Formatter()

extension JSONEncoder {
  /// The `JSONEncoder` configuration shared by every WhatDo client/server
  /// boundary: ISO 8601 dates with fractional seconds, sorted keys for
  /// deterministic (and diff-friendly) output.
  public static var whatDo: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .custom { date, encoder in  // TODO: why can't we use .iso8601
      var container = encoder.singleValueContainer()
      try container.encode(whatDoISO8601Formatter.string(from: date))
    }
    return encoder
  }
}

extension JSONDecoder {
  /// The `JSONDecoder` configuration matching ``JSONEncoder/whatDo``.
  public static var whatDo: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in  // TODO: why can't we use .iso8601
      let container = try decoder.singleValueContainer()
      let string = try container.decode(String.self)
      guard let date = whatDoISO8601Formatter.date(from: string) else {
        throw DecodingError.dataCorruptedError(
          in: container,
          debugDescription: "Expected an ISO 8601 date, got \(string)"
        )
      }
      return date
    }
    return decoder
  }
}
