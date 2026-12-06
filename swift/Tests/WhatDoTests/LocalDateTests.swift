import Foundation
import Testing
import WhatDoCore
import WhatDoFeatures

/// LocalDate counts days itself so WhatDoCore needs no Foundation. These check it against what it replaced: the same
/// arithmetic done by a UTC Gregorian `Calendar`, written here as the old LocalDate wrote it.
struct LocalDateCalendarParityTests {
  private static let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  private static func reference(_ date: LocalDate) -> Date {
    utc.date(from: DateComponents(year: date.year, month: date.month, day: date.day))!
  }

  private static func referenceDay(_ date: Date) -> LocalDate {
    let components = utc.dateComponents([.year, .month, .day], from: date)
    return LocalDate(year: components.year!, month: components.month!, day: components.day!)
  }

  private static func referenceAdding(_ days: Int, to date: LocalDate) -> LocalDate {
    referenceDay(utc.date(byAdding: .day, value: days, to: reference(date))!)
  }

  private static func referenceDays(from: LocalDate, to: LocalDate) -> Int {
    utc.dateComponents([.day], from: reference(from), to: reference(to)).day!
  }

  /// Foundation's Gregorian calendar switches to the Julian calendar before 15 October 1582, while LocalDate is
  /// proleptic Gregorian, so parity holds from 1583 on. Nobody does a routine in the sixteenth century.
  private static let first = LocalDate(year: 1583, month: 1, day: 1)
  private static let last = LocalDate(year: 2600, month: 12, day: 31)

  /// A deterministic stream, so a failure reproduces.
  private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  @Test func walksEveryDayFrom1583To2600TheWayCalendarDoes() {
    // Each step is the next day by Calendar; LocalDate has to agree on it, on its description, and on the count.
    var day = Self.first
    var expected = Self.reference(day)
    var count = 0
    var mismatches: [String] = []
    while day <= Self.last {
      let next = day.adding(days: 1)
      expected = Self.utc.date(byAdding: .day, value: 1, to: expected)!
      let calendarNext = Self.referenceDay(expected)
      if next != calendarNext { mismatches.append("\(day) + 1: \(next), Calendar \(calendarNext)") }
      if next.adding(days: -1) != day { mismatches.append("\(next) - 1: \(next.adding(days: -1))") }
      if day.description != String(format: "%04d-%02d-%02d", day.year, day.month, day.day) {
        mismatches.append("description \(day)")
      }
      count += 1
      if Self.first.days(until: next) != count { mismatches.append("\(Self.first) until \(next) isn't \(count)") }
      if mismatches.count > 20 { break }
      day = next
    }
    #expect(mismatches == [])
    // 1018 years, 247 of them leap: 1600, 2000 and 2400 are, 1700, 1800, 1900, 2100, 2200, 2300 and 2500 aren't.
    #expect(count == Self.referenceDays(from: Self.first, to: Self.last) + 1)
  }

  @Test func addsAndCountsLongSpansInBothDirectionsTheWayCalendarDoes() {
    var random = SplitMix(state: 2026_11_29)
    let span = Self.first.days(until: Self.last)
    var mismatches: [String] = []
    for _ in 0..<20_000 {
      let from = Self.first.adding(days: Int.random(in: 0...span, using: &random))
      let to = Self.first.adding(days: Int.random(in: 0...span, using: &random))
      let days = from.days(until: to)
      let calendarDays = Self.referenceDays(from: from, to: to)
      if days != calendarDays { mismatches.append("\(from) until \(to): \(days), Calendar \(calendarDays)") }
      if from.adding(days: days) != to { mismatches.append("\(from) + \(days) isn't \(to)") }
      if from.adding(days: days) != Self.referenceAdding(days, to: from) {
        mismatches.append("\(from) + \(days): \(from.adding(days: days)), Calendar \(Self.referenceAdding(days, to: from))")
      }
      if mismatches.count > 20 { break }
    }
    #expect(mismatches == [])
  }

  @Test(arguments: [
    // Leap days, and the century years that are and aren't leap.
    ("2024-02-28", 1, "2024-02-29"), ("2024-02-29", 1, "2024-03-01"), ("2023-02-28", 1, "2023-03-01"),
    ("2000-02-28", 1, "2000-02-29"), ("1900-02-28", 1, "1900-03-01"), ("2100-02-28", 1, "2100-03-01"),
    ("2400-02-28", 1, "2400-02-29"), ("2024-03-01", -1, "2024-02-29"), ("2100-03-01", -1, "2100-02-28"),
    ("2024-02-29", 365, "2025-02-28"), ("2024-02-29", 366, "2025-03-01"), ("2024-02-29", 1461, "2028-02-29"),
    // Year and month ends both ways, and the epoch the count is measured from.
    ("2026-12-31", 1, "2027-01-01"), ("2027-01-01", -1, "2026-12-31"), ("2026-04-30", 1, "2026-05-01"),
    ("1970-01-01", -1, "1969-12-31"), ("1969-12-31", 1, "1970-01-01"), ("1970-01-01", 0, "1970-01-01"),
    // Daylight saving changes nothing: in UTC every day is a day.
    ("2026-03-07", 1, "2026-03-08"), ("2026-11-01", 1, "2026-11-02"), ("2026-03-29", 1, "2026-03-30"),
    // A whole 400-year cycle is exactly 146,097 days.
    ("2000-01-01", 146_097, "2400-01-01"), ("2400-01-01", -146_097, "2000-01-01"),
  ])
  func addsAcrossTheEdgesThatTripUpDateMath(start: String, days: Int, end: String) throws {
    let from = try #require(LocalDate(start))
    let to = try #require(LocalDate(end))
    #expect(from.adding(days: days) == to)
    #expect(from.days(until: to) == days)
    #expect(to.days(until: from) == -days)
    #expect(Self.referenceAdding(days, to: from) == to)
    #expect(Self.referenceDays(from: from, to: to) == days)
  }

  @Test func rollsOverOutOfRangeMonthsAndDaysTheWayCalendarDoes() {
    // The old LocalDate went through DateComponents, which is lenient; nothing should make such a day, but if
    // something does, it should land where it used to.
    var mismatches: [String] = []
    for year in [1999, 2000, 2023, 2024, 2100] {
      for month in -13...26 {
        for day in -40...70 {
          let date = LocalDate(year: year, month: month, day: day)
          let calendar = Self.referenceAdding(0, to: date)
          if date.adding(days: 0) != calendar { mismatches.append("\(year)/\(month)/\(day): \(date.adding(days: 0)), Calendar \(calendar)") }
          let anchor = LocalDate(year: 2000, month: 1, day: 1)
          if anchor.days(until: date) != Self.referenceDays(from: anchor, to: date) {
            mismatches.append("2000-01-01 until \(year)/\(month)/\(day)")
          }
          if mismatches.count > 20 { break }
        }
      }
    }
    #expect(mismatches == [])
  }

  @Test func writesDaysAsStringFormatDid() {
    for (year, month, day) in [(2026, 1, 5), (987, 12, 31), (5, 3, 9), (12345, 10, 10), (-5, 1, 1), (0, 1, 1)] {
      #expect(
        LocalDate(year: year, month: month, day: day).description
          == String(format: "%04d-%02d-%02d", year, month, day))
    }
  }

  @Test(arguments: ["America/Los_Angeles", "Pacific/Kiritimati", "Pacific/Pago_Pago", "Europe/London", "Australia/Lord_Howe"])
  func roundTripsThroughThePickersCalendarInAnyTimeZone(zone: String) throws {
    // The date picker hands back a Date in the Mac's zone; a LocalDate has to come back as the same day, even on a
    // day when the clocks change.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    var day = try #require(LocalDate("2026-01-01"))
    for _ in 0..<730 {
      #expect(LocalDate(day.date(in: calendar), in: calendar) == day)
      let noon = calendar.date(byAdding: .hour, value: 12, to: day.date(in: calendar))!
      #expect(LocalDate(noon, in: calendar) == day)
      day = day.adding(days: 1)
    }
  }
}
