import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import Testing

@testable import DatabaseClient
@testable import InboxFeature

@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct InboxFeatureTests {
  @Test("the inbox starts empty when there are no Triage actions") func startsEmpty() async throws {
    let model = InboxModel()
    try await model.load()

    #expect(model.isEmpty)
    #expect(model.triageActions.isEmpty)
  }

  @Test("a Triage action appears in the inbox") func triageActionAppears() async throws {
    @Dependency(\.defaultDatabase) var database

    try seed(database, title: "Call the dentist", createdAt: Date(timeIntervalSince1970: 1_000_000))

    let model = InboxModel()
    try await model.load()

    #expect(model.triageActions.map(\.title) == ["Call the dentist"])
  }

  @Test(
    "a non-Triage action is excluded",
    arguments: ActionStatusCategory.allCases.filter { $0 != .triage }
  ) func nonTriageActionExcluded(status: ActionStatusCategory) async throws {
    @Dependency(\.defaultDatabase) var database

    try seed(
      database,
      title: "Already filed",
      status: status,
      createdAt: Date(timeIntervalSince1970: 1_000_000)
    )

    let model = InboxModel()
    try await model.load()

    #expect(model.isEmpty)
  }

  @Test("a tombstoned Triage action is excluded") func tombstonedTriageActionExcluded() async throws
  {
    @Dependency(\.defaultDatabase) var database

    try seed(
      database,
      title: "Deleted",
      createdAt: Date(timeIntervalSince1970: 1_000_000),
      tombstoned: true
    )

    let model = InboxModel()
    try await model.load()

    #expect(model.isEmpty)
  }

  @Test("the inbox orders items oldest-first") func ordersOldestFirst() async throws {
    @Dependency(\.defaultDatabase) var database

    try seed(database, title: "third", createdAt: Date(timeIntervalSince1970: 3000))
    try seed(database, title: "first", createdAt: Date(timeIntervalSince1970: 1000))
    try seed(database, title: "second", createdAt: Date(timeIntervalSince1970: 2000))

    let model = InboxModel()
    try await model.load()

    #expect(model.triageActions.map(\.title) == ["first", "second", "third"])
  }

  @Test("a deferred Triage action still appears — Inbox applies no availability gating")
  func deferredActionStillAppears() async throws {
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.date) var date

    let now = date.now
    try await database.write { db in
      try ActionRecord.upsert {
        ActionRecord(
          Action(
            title: "Later",
            status: .triage,
            deferDate: now.addingTimeInterval(90 * 24 * 60 * 60),
            createdAt: now
          )
        )
      }.execute(db)
    }

    let model = InboxModel()
    try await model.load()

    #expect(model.triageActions.map(\.title) == ["Later"])
  }

  @Test("an item clarified out of Triage disappears live") func clarifiedItemDisappears()
    async throws
  {
    @Dependency(\.defaultDatabase) var database

    let action = Action(
      title: "Needs filing",
      status: .triage,
      createdAt: Date(timeIntervalSince1970: 1_000_000)
    )
    try await database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }

    let model = InboxModel()
    try await model.load()
    #expect(model.triageActions.count == 1)

    // Simulates what DO-28's clarify write will do: assigning a parent
    // graduates the action out of Triage as a consequence.
    let clarifiedStatus: ActionStatusCategory = .backlog
    try await database.write { db in
      try ActionRecord.where { $0.id.eq(action.id.rawValue) }.update { $0.status = clarifiedStatus }
        .execute(db)
    }
    try await model.load()

    #expect(model.isEmpty)
  }
}

/// Seeds an ``ActionRecord`` directly against the store, bypassing the
/// (nonexistent) write path this read-only model has — the in-repo preview
/// idiom (`ListFeature.swift`), and the only way to legally produce an
/// arbitrary-status or tombstoned row for these exclusion/ordering tests.
private func seed(
  _ database: any DatabaseWriter,
  title: String,
  status: ActionStatusCategory = .triage,
  createdAt: Date,
  tombstoned: Bool = false
) throws {
  try database.write { db in
    try ActionRecord.upsert {
      ActionRecord(
        Action(title: title, status: status, createdAt: createdAt),
        tombstoned: tombstoned
      )
    }.execute(db)
  }
}
