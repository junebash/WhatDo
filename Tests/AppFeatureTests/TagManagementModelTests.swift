import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Testing

@testable import AppFeature
@testable import DatabaseClient

/// ``TagManagementModel`` tests (DO-20): the tag list projection (name,
/// coefficient, usage count), create's case-insensitive resolve-or-create
/// discipline, rename, per-tag coefficient writes, and delete's actual
/// (DO-113-pending) effect on live memberships. Mirrors
/// ``ContainerDetailModelTests``'s traits and read-back idiom: seed
/// prerequisite entities by writing straight to the store, then read back the
/// MATERIALIZED row (or the model's own reactive projection) to prove the
/// write's effect.
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() }
) struct TagManagementModelTests {
  // MARK: rows (list projection)

  @Test("rows lists every live tag with its coefficient and a zero usage count when untagged")
  func rowsListsLiveTagsWithZeroUsage() async throws {
    let tag = try seedTag(name: "@errands", coefficient: 2.5)
    let model = TagManagementModel()
    try await model.load()

    let row = try #require(model.rows.first { $0.tag.id == tag.id })
    #expect(row.tag.name == "@errands")
    #expect(row.tag.coefficient == 2.5)
    #expect(row.usageCount == 0)
  }

  @Test("rows omits a tombstoned tag") func rowsOmitsTombstonedTag() async throws {
    let live = try seedTag(name: "@errands")
    let dead = try seedTag(name: "@retired", tombstoned: true)
    let model = TagManagementModel()
    try await model.load()

    let ids = Set(model.rows.map(\.tag.id))
    #expect(ids.contains(live.id))
    #expect(!ids.contains(dead.id))
  }

  @Test("rows' usageCount counts distinct actions, collapsing a concurrent double-tag to one")
  func rowsUsageCountCollapsesDuplicateMembershipsForOneAction() async throws {
    let tag = try seedTag(name: "@errands")
    let action = try seedAction(title: "Buy milk")
    let otherAction = try seedAction(title: "Return library book")
    // Two independently-minted membership rows for the SAME (action, tag)
    // pair — the OR-set shape a concurrent offline double-add produces
    // (SharedModels/TagMembership's doc) — plus one row for a different
    // action, so usageCount must read 2 (distinct actions), not 3 (raw rows).
    _ = try seedTagMembership(action: action, tag: tag)
    _ = try seedTagMembership(action: action, tag: tag)
    _ = try seedTagMembership(action: otherAction, tag: tag)
    let model = TagManagementModel()
    try await model.load()

    let row = try #require(model.rows.first { $0.tag.id == tag.id })
    #expect(row.usageCount == 2)
  }

  @Test(
    "rows' usageCount excludes a live TagMembership whose action has since been deleted — deleting an action only tombstones the ActionRecord, never the membership (see file header)"
  ) func rowsUsageCountExcludesDeletedActionsMembership() async throws {
    let tag = try seedTag(name: "@errands")
    let liveAction = try seedAction(title: "Buy milk")
    let deletedAction = try seedAction(title: "Ghost task", tombstoned: true)
    _ = try seedTagMembership(action: liveAction, tag: tag)
    // The deleted action's membership row is itself still live — only the
    // ActionRecord it points at is tombstoned.
    _ = try seedTagMembership(action: deletedAction, tag: tag)
    let model = TagManagementModel()
    try await model.load()

    let row = try #require(model.rows.first { $0.tag.id == tag.id })
    #expect(row.usageCount == 1)
  }

  // MARK: createTag

  @Test("createTag mints exactly one createTag mutation and the row materializes")
  func createTagWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let model = TagManagementModel()

    #expect(model.createTag(named: "@calls") == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .createTag(let tag) = mutations[0].operation else {
      Issue.record("expected a createTag mutation")
      return
    }
    #expect(tag.name == "@calls")

    let row = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(row.name == "@calls")
    #expect(row.coefficient == 0)
  }

  @Test(
    "createTag on a name matching a live tag case-insensitively resolves to it, writing nothing — the resolve-or-create discipline TagPickerButton's inline-create also leans on"
  ) func createTagResolvesExistingTagCaseInsensitively() throws {
    @Dependency(\.databaseClient) var databaseClient
    let existing = try seedTag(name: "@Errands")

    let model = TagManagementModel()
    #expect(model.createTag(named: "@errands") == true)

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(model.errorMessage == nil)
    _ = existing
  }

  @Test("createTag on a blank/whitespace-only name is a no-op") func createTagBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = TagManagementModel()

    #expect(model.createTag(named: "   ") == false)

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("a createTag write failure surfaces errorMessage, returns false")
  func createTagWriteFailureSurfacesError() throws {
    struct SomeError: Error {}

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = TagManagementModel()

      #expect(model.createTag(named: "@calls") == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: rename

  @Test("rename writes exactly one setTagFields([.tagName]) and the row updates")
  func renameWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands")
    let model = TagManagementModel()

    #expect(model.rename(tag.id, to: "@shopping") == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.tagName("@shopping")])

    let row = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(row.name == "@shopping")
  }

  @Test("rename to a blank/whitespace-only name is a no-op") func renameBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let tag = try seedTag(name: "@errands")
    let model = TagManagementModel()

    #expect(model.rename(tag.id, to: "  ") == false)

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("rename to a name matching another live tag is NOT rejected — no invented uniqueness rule")
  func renameToDuplicateNameIsPermitted() async throws {
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands")
    _ = try seedTag(name: "@calls")

    let model = TagManagementModel()
    #expect(model.rename(tag.id, to: "@calls") == true)

    let row = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(row.name == "@calls")
  }

  // MARK: setCoefficient

  @Test("setCoefficient writes exactly one setTagFields([.tagCoefficient]) and the row updates")
  func setCoefficientWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands", coefficient: 0)
    let model = TagManagementModel()

    #expect(model.setCoefficient(tag.id, to: 3.5) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.tagCoefficient(3.5)])

    let row = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(row.coefficient == 3.5)
  }

  @Test("setCoefficient accepts a negative value — no invented lower bound")
  func setCoefficientAcceptsNegative() async throws {
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands")
    let model = TagManagementModel()

    #expect(model.setCoefficient(tag.id, to: -1.5) == true)

    let row = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(row.coefficient == -1.5)
  }

  // MARK: delete

  @Test("delete writes a deleteTag mutation and the tag drops out of rows")
  func deleteWritesAndDropsFromRows() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let tag = try seedTag(name: "@errands")
    let model = TagManagementModel()
    try await model.load()
    #expect(model.rows.contains { $0.tag.id == tag.id })

    #expect(model.delete(tag.id) == true)
    try await model.load()

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .delete = mutations[0].operation else {
      Issue.record("expected a delete mutation")
      return
    }
    #expect(mutations[0].entityKind == .tag)
    #expect(!model.rows.contains { $0.tag.id == tag.id })
  }

  @Test(
    "DO-113: deleting a tag with live memberships tombstones those TagMembership rows ahead of the tag — the ReferenceCascade batch, not a bare delete"
  ) func deleteCascadesLiveMemberships() async throws {
    @Dependency(\.defaultDatabase) var database
    @Dependency(\.databaseClient) var databaseClient
    let tag = try seedTag(name: "@errands")
    let action = try seedAction(title: "Buy milk")
    let membership = try seedTagMembership(action: action, tag: tag)
    let model = TagManagementModel()
    try await model.load()

    #expect(model.delete(tag.id) == true)

    // Both rows are tombstoned: the membership by the cascade's cleanup
    // mutation, the tag by its own delete (minted last, per ReferenceCascade's
    // ordering contract).
    let tagRow = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(tagRow.tombstoned == true)
    let membershipRow = try #require(
      try await database.read { try TagMembershipRecord.find(membership.id.rawValue).fetchOne($0) }
    )
    #expect(membershipRow.tombstoned == true)
    // The outbox carries cleanup-then-delete, in that order.
    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.map(\.entityKind) == [.tagMembership, .tag])
  }

  @Test("a delete write failure surfaces errorMessage, returns false")
  func deleteWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let tag = try seedTag(name: "@errands")

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = TagManagementModel()

      #expect(model.delete(tag.id) == false)
      #expect(model.errorMessage != nil)
    }
  }
}

// MARK: - Seed helpers (direct DB writes, bypassing SyncEngine so
// pendingMutations() reflects only what TagManagementModel itself produces)

// `SharedModels.Tag` is qualified below — bare `Tag` is ambiguous against
// `Testing.Tag` (Swift Testing's own test-tagging type), which this file's
// `import Testing` also brings into scope.
@MainActor private func seedTag(
  name: String,
  coefficient: Double = 0,
  tombstoned: Bool = false
) throws -> SharedModels.Tag {
  @Dependency(\.defaultDatabase) var database
  let tag = SharedModels.Tag(name: name, coefficient: coefficient)
  try database.write { db in
    try TagRecord.upsert { TagRecord(tag, tombstoned: tombstoned) }.execute(db)
  }
  return tag
}

@MainActor private func seedAction(title: String, tombstoned: Bool = false) throws -> Action {
  @Dependency(\.defaultDatabase) var database
  let action = Action(title: title)
  try database.write { db in
    try ActionRecord.upsert { ActionRecord(action, tombstoned: tombstoned) }.execute(db)
  }
  return action
}

@MainActor private func seedTagMembership(
  action: Action,
  tag: SharedModels.Tag
) throws -> TagMembership {
  @Dependency(\.defaultDatabase) var database
  let membership = TagMembership(actionID: action.id, tagID: tag.id)
  try database.write { db in
    try TagMembershipRecord.upsert { TagMembershipRecord(membership) }.execute(db)
  }
  return membership
}
