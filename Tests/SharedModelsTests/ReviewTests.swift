import Foundation
import SharedUtilities
import TestSupport
import Testing

@testable import SharedModels

/// DO-27: the review cadence arithmetic and the one shared "is this due"
/// predicate every review surface reads.
@Suite("Review (DO-27)") struct ReviewTests {
  /// A fixed gregorian/UTC calendar so cadence arithmetic is deterministic
  /// regardless of the test host's timezone.
  private static let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    if let utc = TimeZone(identifier: "UTC") { calendar.timeZone = utc }
    return calendar
  }()

  /// Build a UTC date from its components — robust and readable, unlike a raw
  /// epoch literal.
  private static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
    var components = DateComponents()
    (components.year, components.month, components.day, components.hour) = (year, month, day, hour)
    return utcCalendar.date(from: components) ?? Date(timeIntervalSince1970: 0)
  }

  @Test("day-based cadences advance by an exact number of days") func dayBasedCadences() {
    let anchor = Self.date(2026, 3, 15)
    let cases: [(ReviewFrequency, Int)] = [(.daily, 1), (.weekly, 7), (.biweekly, 14)]
    for (frequency, days) in cases {
      let next = frequency.nextDate(after: anchor, calendar: Self.utcCalendar)
      #expect(next == anchor.addingTimeInterval(Double(days) * 86_400), "\(frequency)")
    }
  }

  @Test("calendar cadences advance by whole months/years, same day-of-month")
  func calendarCadences() {
    let anchor = Self.date(2026, 3, 15)
    #expect(
      ReviewFrequency.monthly.nextDate(after: anchor, calendar: Self.utcCalendar)
        == Self.date(2026, 4, 15)
    )
    #expect(
      ReviewFrequency.quarterly.nextDate(after: anchor, calendar: Self.utcCalendar)
        == Self.date(2026, 6, 15)
    )
    #expect(
      ReviewFrequency.yearly.nextDate(after: anchor, calendar: Self.utcCalendar)
        == Self.date(2027, 3, 15)
    )
  }

  @Test("monthly advance clamps to the shorter month, not a flat 30 days")
  func monthlyIsCalendarAware() {
    // Jan 31 + monthly → Feb 28 (2026 is not a leap year): calendar-clamped,
    // which a flat +30 days (→ Mar 2) would get wrong.
    let next = ReviewFrequency.monthly.nextDate(
      after: Self.date(2026, 1, 31),
      calendar: Self.utcCalendar
    )
    #expect(next == Self.date(2026, 2, 28))
  }

  @Test("needsReview is true only for a scheduled, past-due, non-terminal node")
  func needsReviewPredicate() {
    let fixedDate = Self.date(2026, 3, 15)
    var context = Context.current
    context.date = { fixedDate }
    context.uuid = incrementingUUID()
    Context.$current.withValue(context) {
      let now = Self.date(2026, 3, 15)
      let past = now.addingTimeInterval(-1)
      let future = now.addingTimeInterval(1)

      // Due: scheduled at/just-before now, active.
      #expect(Project(title: "Due", status: .active, reviewDate: past).needsReview(now: now))
      #expect(Project(title: "Exactly now", status: .active, reviewDate: now).needsReview(now: now))

      // Not due: no date, future date, or terminal status.
      #expect(!Project(title: "Unscheduled", status: .active).needsReview(now: now))
      #expect(!Project(title: "Future", status: .active, reviewDate: future).needsReview(now: now))
      #expect(!Project(title: "Done", status: .done, reviewDate: past).needsReview(now: now))

      // Areas share the predicate; a retired area is never due.
      #expect(Area(title: "Health", status: .active, reviewDate: past).needsReview(now: now))
      #expect(!Area(title: "Retired", status: .retired, reviewDate: past).needsReview(now: now))
    }
  }

  // The append-only mutation log stores whole Project/Area snapshots in its
  // `createProject`/`createArea` payloads (PRD §8.10) and re-decodes them on
  // every pull. A payload written before DO-27 carries no review keys, so this
  // pins that such a payload still decodes — checklist empty, the two nullable
  // fields nil — guarding the custom `init(from:)` against a future deletion
  // that would silently re-break historical-log replay.
  @Test("a pre-DO-27 Project/Area payload (no review keys) still decodes")
  func decodesLegacyPayloadWithoutReviewKeys() throws {
    let projectJSON = #"""
      {"id":"66666666-6666-6666-6666-666666666666","title":"Legacy project",
       "status":"onHold","createdAt":"2026-01-01T00:00:00.000Z"}
      """#
    let project = try JSONDecoder.whatDo.decode(Project.self, from: Data(projectJSON.utf8))
    #expect(project.reviewChecklist == [])
    #expect(project.reviewFrequency == nil)
    #expect(project.reviewDate == nil)

    let areaJSON = #"""
      {"id":"BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB","title":"Legacy area",
       "status":"active","createdAt":"2026-01-01T00:00:00.000Z"}
      """#
    let area = try JSONDecoder.whatDo.decode(Area.self, from: Data(areaJSON.utf8))
    #expect(area.reviewChecklist == [])
    #expect(area.reviewFrequency == nil)
    #expect(area.reviewDate == nil)
  }

  @Test("nextReviewDate advances when a cadence is set and clears otherwise")
  func nextReviewDateSemantics() {
    let anchor = Self.date(2026, 3, 15)
    var context = Context.current
    context.date = { anchor }
    context.uuid = incrementingUUID()
    Context.$current.withValue(context) {
      let weekly = Project(title: "Weekly", reviewFrequency: .weekly)
      #expect(
        weekly.nextReviewDate(reviewedAt: anchor, calendar: Self.utcCalendar)
          == anchor.addingTimeInterval(7 * 86_400)
      )

      // No cadence → marking reviewed clears the one-off date.
      let oneOff = Project(title: "One-off", reviewFrequency: nil)
      #expect(oneOff.nextReviewDate(reviewedAt: anchor, calendar: Self.utcCalendar) == nil)
    }
  }
}
