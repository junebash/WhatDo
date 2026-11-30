/// A calendar day with no time or zone, written "YYYY-MM-DD" as the server writes it. The server says what today
/// is, in its own time zone, so the app never works out today from the Mac's clock.
///
/// No Foundation, so the core builds for Embedded Swift on Wasm: day arithmetic counts days in the proleptic
/// Gregorian calendar instead of asking a UTC `Calendar`. Conversions to and from `Date` live in WhatDoFeatures.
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

  /// Out-of-range months and days roll over the way `Calendar` rolls them: month 13 is January of the next year,
  /// February 30 is March 1 or 2.
  public func adding(days: Int) -> LocalDate {
    LocalDate(daysSince1970: daysSince1970 + days)
  }

  /// Whole days from this day to `other`, negative when `other` comes first.
  public func days(until other: LocalDate) -> Int {
    other.daysSince1970 - daysSince1970
  }

  /// 0 for Sunday through 6 for Saturday.
  public var weekday: Int {
    // 1 January 1970 was a Thursday.
    (daysSince1970 + 4).floorModulo(7)
  }

  /// The first day of this day's month, or of the month `months` after it.
  public func startOfMonth(adding months: Int = 0) -> LocalDate {
    LocalDate(year: year, month: month + months, day: 1).adding(days: 0)
  }

  /// Every day of this day's month, in order.
  public var daysOfMonth: [LocalDate] {
    let first = startOfMonth()
    return (0..<first.days(until: startOfMonth(adding: 1))).map { first.adding(days: $0) }
  }

  /// As `String(format: "%04d-%02d-%02d")` writes it.
  public var description: String {
    func padded(_ value: Int, _ width: Int) -> String {
      let digits = String(value.magnitude)
      let sign = value < 0 ? "-" : ""
      return sign + String(repeating: "0", count: max(0, width - sign.count - digits.count)) + digits
    }
    return "\(padded(year, 4))-\(padded(month, 2))-\(padded(day, 2))"
  }

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
  }

  // Howard Hinnant's days_from_civil and civil_from_days: years start in March, so the leap day is the last day of
  // the year and month lengths repeat every five months (153 days).

  private var daysSince1970: Int {
    let months = year * 12 + (month - 1)
    let civilYear = months.floorDivided(by: 12)
    let civilMonth = months - civilYear * 12 + 1
    let y = civilMonth <= 2 ? civilYear - 1 : civilYear
    let era = y.floorDivided(by: 400)
    let yearOfEra = y - era * 400
    let dayOfYear = (153 * ((civilMonth + 9) % 12) + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146_097 + dayOfEra - 719_468
  }

  private init(daysSince1970: Int) {
    let z = daysSince1970 + 719_468
    let era = z.floorDivided(by: 146_097)
    let dayOfEra = z - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let shifted = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * shifted + 2) / 5 + 1
    let month = shifted < 10 ? shifted + 3 : shifted - 9
    self.init(year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month: month, day: day)
  }
}

extension Int {
  fileprivate func floorDivided(by divisor: Int) -> Int {
    let quotient = self / divisor
    return self % divisor < 0 ? quotient - 1 : quotient
  }

  fileprivate func floorModulo(_ divisor: Int) -> Int {
    self - floorDivided(by: divisor) * divisor
  }
}
