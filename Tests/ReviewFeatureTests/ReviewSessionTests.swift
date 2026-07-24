import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import Testing

@testable import DatabaseClient
@testable import ReviewFeature

private let sessionTestNow = Date(timeIntervalSince1970: 1_000_000)
private let sessionTestPast = sessionTestNow.addingTimeInterval(-86_400)

/// DO-26: the review session's step-through behavior and the mark-reviewed /
/// configure write intents (DO-27's "marking reviewed advances the date").
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(sessionTestNow)),
  .dependencies { try $0.bootstrapDatabase() }
) struct ReviewSessionTests {
  @Test("marking reviewed advances the next-review date by the node's frequency")
  func markReviewedAdvances() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = Project(
      title: "Kitchen",
      status: .active,
      reviewFrequency: .weekly,
      reviewDate: sessionTestPast
    )
    try await database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
    }

    let model = ReviewModel()
    try await model.load()
    let node = try #require(model.dueNodes.first)
    model.markReviewed(node)
    try await model.load()

    let advanced = model.node(for: .project(project.id))
    #expect(advanced?.reviewDate == ReviewFrequency.weekly.nextDate(after: sessionTestNow))
    // No longer due — its date is a week out.
    #expect(model.dueNodes.isEmpty)
  }

  @Test("marking a one-off (no frequency) reviewed clears its date") func markReviewedOneOff()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Inbox review", status: .active, reviewDate: sessionTestPast)
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    let model = ReviewModel()
    try await model.load()
    model.markReviewed(try #require(model.dueNodes.first))
    try await model.load()

    #expect(model.node(for: .area(area.id))?.reviewDate == nil)
    #expect(model.dueNodes.isEmpty)
  }

  @Test("setting a frequency on an unscheduled node makes it due now") func setFrequencySeedsDate()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let project = Project(title: "Kitchen", status: .active)
    try await database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
    }

    let model = ReviewModel()
    try await model.load()
    model.setFrequency(.monthly, for: try #require(model.node(for: .project(project.id))))
    try await model.load()

    let configured = model.node(for: .project(project.id))
    #expect(configured?.reviewFrequency == .monthly)
    #expect(configured?.reviewDate == sessionTestNow)
    #expect(model.dueNodes.map(\.title) == ["Kitchen"])
  }

  @Test("setting frequency to nil clears an existing reviewDate, dropping the node out of dueNodes")
  func setFrequencyNilClearsDate() async throws {
    @Dependency(\.defaultDatabase) var database
    let project = Project(
      title: "Kitchen",
      status: .active,
      reviewFrequency: .weekly,
      reviewDate: sessionTestPast
    )
    try await database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db)
    }

    let model = ReviewModel()
    try await model.load()
    #expect(model.dueCount == 1)

    model.setFrequency(nil, for: try #require(model.node(for: .project(project.id))))
    try await model.load()

    let cleared = model.node(for: .project(project.id))
    #expect(cleared?.reviewFrequency == nil)
    #expect(cleared?.reviewDate == nil)
    #expect(model.dueNodes.isEmpty)
    #expect(model.dueCount == 0)
  }

  @Test("editing the checklist replaces it") func setChecklist() async throws {
    @Dependency(\.defaultDatabase) var database
    let area = Area(title: "Health", status: .active)
    try await database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }

    let model = ReviewModel()
    try await model.load()
    model.setChecklist(
      ["Still balanced?", "Any new commitments?"],
      for: try #require(model.node(for: .area(area.id)))
    )
    try await model.load()

    #expect(
      model.node(for: .area(area.id))?.reviewChecklist == [
        "Still balanced?", "Any new commitments?",
      ]
    )
  }

  @Test("a session steps through the due set, marking and skipping") func sessionSteps()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let ancient = Area(
      title: "Ancient",
      status: .active,
      reviewFrequency: .weekly,
      reviewDate: sessionTestNow.addingTimeInterval(-864_000)
    )
    let recent = Project(
      title: "Recent",
      status: .active,
      reviewFrequency: .weekly,
      reviewDate: sessionTestNow.addingTimeInterval(-3_600)
    )
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(ancient) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(recent) }.execute(db)
    }

    let model = ReviewModel()
    try await model.load()
    model.beginSession()

    // Most-overdue first.
    #expect(model.currentSessionNode?.title == "Ancient")
    #expect(model.session?.position == 1)
    #expect(model.session?.total == 2)

    // Mark the first reviewed → advances its date and steps to the second.
    model.markCurrentReviewed()
    try await model.load()
    #expect(model.currentSessionNode?.title == "Recent")
    #expect(
      model.node(for: .area(ancient.id))?.reviewDate
        == ReviewFrequency.weekly.nextDate(after: sessionTestNow)
    )

    // Skip the second → session complete, none marked for it.
    model.skipCurrent()
    #expect(model.currentSessionNode == nil)
    #expect(model.session?.isComplete == true)

    model.endSession()
    #expect(model.session == nil)
  }

  @Test("beginning a session with nothing due is a no-op") func sessionNoOpWhenEmpty() async throws
  {
    let model = ReviewModel()
    try await model.load()
    model.beginSession()
    #expect(model.session == nil)
  }

  @Test(
    "a session skips a node tombstoned mid-pass, continuing to the next queued node rather than reporting false completion"
  ) func sessionSkipsTombstonedMidPass() async throws {
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.syncEngine) var syncEngine
    let first = Area(
      title: "First",
      status: .active,
      reviewDate: sessionTestNow.addingTimeInterval(-3 * 86_400)
    )
    let second = Project(
      title: "Second",
      status: .active,
      reviewDate: sessionTestNow.addingTimeInterval(-2 * 86_400)
    )
    let third = Project(
      title: "Third",
      status: .active,
      reviewDate: sessionTestNow.addingTimeInterval(-86_400)
    )
    try await database.write { db in
      try AreaRecord.upsert { AreaRecord(first) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(second) }.execute(db)
      try ProjectRecord.upsert { ProjectRecord(third) }.execute(db)
    }

    let model = ReviewModel()
    try await model.load()
    model.beginSession()

    // Most-overdue first: the frozen 3-node queue is [First, Second, Third].
    #expect(model.session?.total == 3)
    #expect(model.currentSessionNode?.title == "First")

    // Tombstone the 2nd queued node mid-session — as if another device
    // deleted it while this device still has it queued — before the session
    // has stepped anywhere near it.
    try syncEngine.write(.deleteProject(second.id))
    try await model.load()

    // Marking "First" reviewed steps the cursor onto the now-tombstoned
    // "Second". It must be skipped automatically, landing on "Third" — never
    // surfaced (it can't resolve) and never mistaken for "session complete".
    model.markCurrentReviewed()
    try await model.load()

    #expect(model.currentSessionNode?.title == "Third")
    #expect(model.session?.isComplete == false)

    // "Third" is still reachable and markable — the rest of the queue wasn't
    // silently abandoned.
    model.markCurrentReviewed()
    #expect(model.currentSessionNode == nil)
    #expect(model.session?.isComplete == true)
  }
}
