import Foundation

/// A calendar day with no time or zone, written "YYYY-MM-DD" as the server writes it. The server says what today
/// is, in its own time zone, so the app never works out today from the Mac's clock.
public struct LocalDate: Hashable, Comparable, Sendable, CustomStringConvertible {
  public let year: Int
  public let month: Int
  public let day: Int

  public init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  public init?(_ text: String) {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
      let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
    else { return nil }
    self.init(year: year, month: month, day: day)
  }

  /// The day `date` falls on in `calendar`'s time zone, for a day the user picked.
  public init(_ date: Date, in calendar: Calendar) {
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(year: components.year!, month: components.month!, day: components.day!)
  }

  /// The start of this day in `calendar`'s time zone.
  public func date(in calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day))!
  }

  public func adding(days: Int) -> LocalDate {
    LocalDate(Self.utc.date(byAdding: .day, value: days, to: date(in: Self.utc))!, in: Self.utc)
  }

  /// Whole days from this day to `other`, negative when `other` comes first.
  public func days(until other: LocalDate) -> Int {
    Self.utc.dateComponents([.day], from: date(in: Self.utc), to: other.date(in: Self.utc)).day!
  }

  public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
  }

  // Day arithmetic in UTC, where every day is 24 hours long.
  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()
}

extension LocalDate: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let date = LocalDate(text) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a YYYY-MM-DD day: \(text)")
    }
    self = date
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}
