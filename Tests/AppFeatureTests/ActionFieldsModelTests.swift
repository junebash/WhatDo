import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities
import SyncEngine
import Tagged
import Testing
import UrgencyEngine

@testable import AppFeature
@testable import ContainerPickerFeature
@testable import DatabaseClient
@testable import ListFeature

/// ``ActionFieldsModel`` tests (DO-94, extended DO-23): each field write is
/// immediate and independent (no Clarify-style batching), the DO-93
/// inline-create-and-file sub-session, and
/// ``ActionFieldsModel/reset(currentParent:)``. Mirrors ``ClarifyModelTests``'s
/// traits and read-back idiom: seed prerequisite entities by writing straight
/// to the store (so `pendingMutations()` reflects only what
/// ``ActionFieldsModel`` itself produced), then read back the MATERIALIZED row
/// to prove the write's effect.
///
/// DO-23 adds: the three dates, time-available (via ``TimeAvailableBucket``),
/// energy, and tags (add/create-and-add/remove, including the OR-set
/// multi-row untag case — see ``SharedModels/TagMembership``).
@MainActor
@Suite(
  .dependency(\.uuid, .incrementing),
  .dependency(\.date, .constant(Date(timeIntervalSince1970: 1_000_000))),
  .dependencies { try $0.bootstrapDatabase() },
  .timeLimit(.minutes(1))
) struct ActionFieldsModelTests {
  // MARK: setTitle

  @Test("setTitle writes exactly one setActionFields([.title]) and the row updates")
  func setTitleWritesOneFieldChange() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setTitle("Renamed", for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.title("Renamed")])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.title == "Renamed")
  }

  @Test("setTitle on a blank/whitespace-only title is a no-op") func setTitleBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setTitle("   ", for: action.id) == false)

    #expect(try databaseClient.pendingMutations().isEmpty)
    #expect(model.errorMessage == nil)
  }

  @Test("a setTitle write failure surfaces errorMessage, returns false")
  func setTitleWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let action = try seedTriageAction(title: "Needs filing")

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ActionFieldsModel()

      #expect(model.setTitle("Renamed", for: action.id) == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: setStatus

  @Test("setStatus on an already-parented action writes and the row updates")
  func setStatusOnParentedActionWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing", parent: .area(area.id))
    let model = ActionFieldsModel()

    #expect(model.setStatus(.backlog, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.status(.backlog)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .backlog)
  }

  @Test(
    "setStatus on a still-parentless Triage action is rejected by the store — status stays Triage, errorMessage is set"
  ) func setStatusOnParentlessTriageActionIsRejected() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    // The write is attempted (no client-side pre-guard — "features just
    // surface rejections"), and the store's §8.1 parent-required rule rejects
    // it locally and synchronously (MutationValidation.containmentReason).
    #expect(model.setStatus(.backlog, for: action.id) == false)
    #expect(model.errorMessage != nil)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .triage)
  }

  // MARK: setParent

  @Test("setParent to an Area writes exactly one setActionFields([.parent]) and the row updates")
  func setParentToAreaWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setParent(.area(area.id), for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.parent(.area(area.id))])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == .area(area.id))
  }

  @Test("setParent to a Project writes exactly one setActionFields([.parent]) and the row updates")
  func setParentToProjectWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let project = try seedProject(title: "Q3 launch")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setParent(.project(project.id), for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.parent(.project(project.id))])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == .project(project.id))
  }

  @Test("a setParent write failure surfaces errorMessage, returns false")
  func setParentWriteFailureSurfacesError() throws {
    struct SomeError: Error {}
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")

    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      let model = ActionFieldsModel()

      #expect(model.setParent(.area(area.id), for: action.id) == false)
      #expect(model.errorMessage != nil)
    }
  }

  // MARK: Independent ordering (the batching-is-unnecessary proof)

  @Test(
    "setParent then setStatus on a Triage action lands two independent mutations: (status: .backlog, parent: area)"
  ) func setParentThenSetStatusLandsTwoIndependentMutations() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setParent(.area(area.id), for: action.id) == true)
    #expect(model.setStatus(.backlog, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.status == .backlog)
    #expect(row.parent == .area(area.id))
  }

  // MARK: DO-93 inline container creation

  @Test("beginCreateContainer/cancelCreateContainer toggle containerCreate without writing")
  func beginAndCancelCreateContainerToggle() throws {
    @Dependency(\.databaseClient) var databaseClient
    let model = ActionFieldsModel()

    model.beginCreateContainer(.area)
    #expect(model.containerCreate != nil)
    #expect(model.containerCreate?.kind == .area)

    model.cancelCreateContainer()
    #expect(model.containerCreate == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("beginCreateContainer is reentrancy-safe — a second call preserves the in-progress title")
  func beginCreateContainerIsReentrancySafe() throws {
    let model = ActionFieldsModel()

    model.beginCreateContainer(.project)
    model.containerCreate?.title = "Half-typed"
    model.beginCreateContainer(.project)

    #expect(model.containerCreate?.title == "Half-typed")
  }

  @Test(
    "commitCreateContainer(for:), called alone, clears containerCreate, selects the created node, and produces exactly two mutations: create then setActionFields([.parent])"
  ) func commitCreateContainerCreatesSelectsAndFiles() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "Health"

    model.commitCreateContainer(for: action.id)

    #expect(model.containerCreate == nil)
    #expect(model.picker.selection != nil)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)
    guard case .createArea(let area) = mutations[0].operation else {
      Issue.record("expected the first mutation to be createArea")
      return
    }
    guard case .setFields(let changes) = mutations[1].operation else {
      Issue.record("expected the second mutation to be setFields")
      return
    }
    #expect(changes == [.parent(.area(area.id))])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.parent == .area(area.id))
  }

  @Test("commitCreateContainer(for:) on a blank title is a no-op")
  func commitCreateContainerOnBlankTitleIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    model.beginCreateContainer(.area)
    model.containerCreate?.title = "   "

    model.commitCreateContainer(for: action.id)

    #expect(model.containerCreate != nil)
    #expect(model.picker.selection == nil)
    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  // MARK: reset

  @Test(
    "reset(currentParent:) clears containerCreate and errorMessage, and re-seeds picker.selection"
  ) func resetClearsTransientStateAndReseedsPicker() throws {
    struct SomeError: Error {}
    let area = try seedArea(title: "Health")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    model.beginCreateContainer(.project)
    withDependencies {
      $0.syncEngine.write = { _ in throw SomeError() }
    } operation: {
      _ = model.setTitle("x", for: action.id)
    }
    #expect(model.containerCreate != nil)
    #expect(model.errorMessage != nil)

    model.reset(currentParent: .area(area.id))

    #expect(model.containerCreate == nil)
    #expect(model.errorMessage == nil)
    #expect(model.picker.selection == .area(area.id))
  }

  @Test("reset(currentParent: nil) re-seeds picker.selection to nil")
  func resetWithNilParentClearsPickerSelection() throws {
    let area = try seedArea(title: "Health")
    let model = ActionFieldsModel()
    model.picker.selection = .area(area.id)

    model.reset(currentParent: nil)

    #expect(model.picker.selection == nil)
  }

  // MARK: setDueDate / setDeferDate / setPlannedDate (DO-23)

  @Test("setDueDate writes exactly one setActionFields([.dueDate]) and the row updates")
  func setDueDateWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    let due = Date(timeIntervalSince1970: 2_000_000)

    #expect(model.setDueDate(due, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.dueDate(due)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.dueDate == due)
  }

  @Test("setDueDate(nil) clears a previously-set due date") func setDueDateClears() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(
      title: "Needs filing",
      dueDate: Date(timeIntervalSince1970: 2_000_000)
    )
    let model = ActionFieldsModel()

    #expect(model.setDueDate(nil, for: action.id) == true)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.dueDate == nil)
  }

  @Test("setDeferDate writes exactly one setActionFields([.deferDate]) and the row updates")
  func setDeferDateWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    let deferDateValue = Date(timeIntervalSince1970: 2_000_000)

    #expect(model.setDeferDate(deferDateValue, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.deferDate(deferDateValue)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.deferDate == deferDateValue)
  }

  @Test("setDeferDate(nil) clears a previously-set defer date") func setDeferDateClears()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(
      title: "Needs filing",
      deferDate: Date(timeIntervalSince1970: 2_000_000)
    )
    let model = ActionFieldsModel()

    #expect(model.setDeferDate(nil, for: action.id) == true)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.deferDate == nil)
  }

  @Test("setPlannedDate writes exactly one setActionFields([.plannedDate]) and the row updates")
  func setPlannedDateWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    let planned = Date(timeIntervalSince1970: 2_000_000)

    #expect(model.setPlannedDate(planned, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.plannedDate(planned)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.plannedDate == planned)
  }

  @Test("setPlannedDate(nil) clears a previously-set planned date") func setPlannedDateClears()
    async throws
  {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(
      title: "Needs filing",
      plannedDate: Date(timeIntervalSince1970: 2_000_000)
    )
    let model = ActionFieldsModel()

    #expect(model.setPlannedDate(nil, for: action.id) == true)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.plannedDate == nil)
  }

  // MARK: setTimeAvailable (T-TIME, DO-23)

  @Test(
    "setTimeAvailable writes the bucket's canonical seconds as setActionFields([.timeAvailable]) and the row updates"
  ) func setTimeAvailableWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setTimeAvailable(.thirtyMinutes, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.timeAvailable(30 * 60)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.timeAvailable == 30 * 60)
  }

  @Test("setTimeAvailable(nil) clears a previously-set time-available value")
  func setTimeAvailableClears() async throws {
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing", timeAvailable: 30 * 60)
    let model = ActionFieldsModel()

    #expect(model.setTimeAvailable(nil, for: action.id) == true)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.timeAvailable == nil)
  }

  // MARK: setEnergy (DO-23)

  @Test("setEnergy writes exactly one setActionFields([.energy]) and the row updates")
  func setEnergyWrites() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let energyOption = try seedEnergyOption(name: "High", sortIndex: 0)
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.setEnergy(energyOption.id, for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .setFields(let changes) = mutations[0].operation else {
      Issue.record("expected a setFields mutation")
      return
    }
    #expect(changes == [.energy(energyOption.id)])

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.energy == energyOption.id.rawValue)
  }

  @Test("setEnergy(nil) clears a previously-set energy option") func setEnergyClears() async throws
  {
    @Dependency(\.defaultDatabase) var database
    let energyOption = try seedEnergyOption(name: "High", sortIndex: 0)
    let action = try seedTriageAction(title: "Needs filing", energy: energyOption.id)
    let model = ActionFieldsModel()

    #expect(model.setEnergy(nil, for: action.id) == true)

    let row = try #require(
      try await database.read { try ActionRecord.find(action.id.rawValue).fetchOne($0) }
    )
    #expect(row.energy == nil)
  }

  // MARK: Tags — tagIDs / addTag / createAndAddTag / removeTag (DO-23)

  @Test("tagIDs(for:) reflects only the live membership rows naming the action")
  func tagIDsReflectsLiveMemberships() async throws {
    let tag = try seedTag(name: "@errands")
    let otherTag = try seedTag(name: "@calls")
    let action = try seedTriageAction(title: "Needs filing")
    let otherAction = try seedTriageAction(title: "Someone else's")
    _ = try seedTagMembership(action: action, tag: tag)
    _ = try seedTagMembership(action: otherAction, tag: otherTag)
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.tagIDs(for: action.id) == [tag.id])
  }

  @Test("addTag mints exactly one createTagMembership and tagIDs(for:) includes it")
  func addTagWritesMembership() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.addTag(tag, to: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .createTagMembership(let membership) = mutations[0].operation else {
      Issue.record("expected a createTagMembership mutation")
      return
    }
    #expect(membership.actionID == action.id)
    #expect(membership.tagID == tag.id)

    let row = try #require(
      try await database.read { try TagMembershipRecord.find(membership.id.rawValue).fetchOne($0) }
    )
    #expect(!row.tombstoned)
    #expect(row.actionID == action.id.rawValue)
    #expect(row.tagID == tag.id.rawValue)
  }

  @Test(
    "addTag is a no-op — returns true without writing — when the local projection already shows a live membership for the pair"
  ) func addTagAlreadyTaggedIsNoOp() async throws {
    @Dependency(\.databaseClient) var databaseClient
    let tag = try seedTag(name: "@errands")
    let action = try seedTriageAction(title: "Needs filing")
    _ = try seedTagMembership(action: action, tag: tag)
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.addTag(tag, to: action.id) == true)

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test(
    "createAndAddTag(named:) on a brand-new name writes createTag then createTagMembership referencing it"
  ) func createAndAddTagMintsNewTag() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.createAndAddTag(named: "@errands", for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)
    guard case .createTag(let tag) = mutations[0].operation else {
      Issue.record("expected the first mutation to be createTag")
      return
    }
    #expect(tag.name == "@errands")
    guard case .createTagMembership(let membership) = mutations[1].operation else {
      Issue.record("expected the second mutation to be createTagMembership")
      return
    }
    #expect(membership.tagID == tag.id)
    #expect(membership.actionID == action.id)

    let tagRow = try #require(
      try await database.read { try TagRecord.find(tag.id.rawValue).fetchOne($0) }
    )
    #expect(tagRow.name == "@errands")
    #expect(!tagRow.tombstoned)
    let membershipRow = try #require(
      try await database.read { try TagMembershipRecord.find(membership.id.rawValue).fetchOne($0) }
    )
    #expect(!membershipRow.tombstoned)
    #expect(membershipRow.actionID == action.id.rawValue)
    #expect(membershipRow.tagID == tag.id.rawValue)
  }

  @Test(
    "createAndAddTag(named:) resolves an existing tag by case-insensitive name instead of minting a duplicate"
  ) func createAndAddTagResolvesExistingTag() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let existing = try seedTag(name: "@Errands")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.createAndAddTag(named: "@errands", for: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    guard case .createTagMembership(let membership) = mutations[0].operation else {
      Issue.record("expected a single createTagMembership mutation, no createTag")
      return
    }
    #expect(membership.tagID == existing.id)

    let membershipRow = try #require(
      try await database.read { try TagMembershipRecord.find(membership.id.rawValue).fetchOne($0) }
    )
    #expect(!membershipRow.tombstoned)
    #expect(membershipRow.actionID == action.id.rawValue)
    #expect(membershipRow.tagID == existing.id.rawValue)
  }

  @Test("createAndAddTag(named:) on a blank/whitespace-only name is a no-op")
  func createAndAddTagBlankIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.createAndAddTag(named: "   ", for: action.id) == false)

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  @Test("removeTag deletes the one live membership row for the pair")
  func removeTagDeletesSingleRow() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands")
    let action = try seedTriageAction(title: "Needs filing")
    let membership = try seedTagMembership(action: action, tag: tag)
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.removeTag(tag.id, from: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 1)
    #expect(mutations[0].operation == .delete)
    #expect(mutations[0].entityID == membership.id.rawValue)

    let row = try #require(
      try await database.read { try TagMembershipRecord.find(membership.id.rawValue).fetchOne($0) }
    )
    #expect(row.tombstoned)
  }

  @Test(
    "removeTag deletes EVERY live membership row for the pair, not just one — the OR-set discipline that survives two devices independently tagging the same pair"
  ) func removeTagDeletesAllLiveRowsForThePair() async throws {
    @Dependency(\.databaseClient) var databaseClient
    @Dependency(\.defaultDatabase) var database
    let tag = try seedTag(name: "@errands")
    let action = try seedTriageAction(title: "Needs filing")
    let first = try seedTagMembership(action: action, tag: tag)
    let second = try seedTagMembership(action: action, tag: tag)
    #expect(first.id != second.id)
    let model = ActionFieldsModel()
    try await model.load()

    #expect(model.removeTag(tag.id, from: action.id) == true)

    let mutations = try databaseClient.pendingMutations()
    #expect(mutations.count == 2)
    #expect(mutations.allSatisfy { $0.operation == .delete })
    let deletedIDs = Set(mutations.map(\.entityID))
    #expect(deletedIDs == [first.id.rawValue, second.id.rawValue])

    let liveRows = try await database.read { try TagMembershipRecord.live.fetchAll($0) }
    #expect(
      liveRows.filter { $0.actionID == action.id.rawValue && $0.tagID == tag.id.rawValue }.isEmpty
    )
  }

  @Test("removeTag on a pair with no live membership is a vacuous no-op, returns true")
  func removeTagWithNoLiveMembershipIsNoOp() throws {
    @Dependency(\.databaseClient) var databaseClient
    let tag = try seedTag(name: "@errands")
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()

    #expect(model.removeTag(tag.id, from: action.id) == true)

    #expect(try databaseClient.pendingMutations().isEmpty)
  }

  // MARK: Urgency ledger (DO-33)
  //
  // ``ActionFieldsModel/ledger(for:)`` builds its own scorer/context from
  // ``coefficientRecords``/``areaRecords``/``projectRecords`` — logic that
  // duplicates (rather than shares) ``ListFeature/ListModel``'s identically-
  // shaped private properties, since ``ListFeature`` is out of this ticket's
  // reach. The parity test below is what actually proves that duplication
  // hasn't drifted: it seeds the two non-trivial scoring inputs (a
  // user-tuned coefficient AND an inherited area coefficient — either one
  // alone could pass by coincidence against all-default construction) and
  // asserts the ledger's total against ``ListModel/urgency(for:)`` for the
  // very same seeded world.

  @Test("ledger(for:) enumerates every scorer term for the live wiring, not a hardcoded subset")
  func ledgerEnumeratesEveryTerm() async throws {
    let action = try seedTriageAction(title: "Needs filing")
    let model = ActionFieldsModel()
    try await model.load()

    let ledger = model.ledger(for: action)

    #expect(ledger.rows.count == UrgencyScorer.standard().termProviders.count)
    #expect(
      ledger.rows.map(\.term.name) == [
        "priority", "age", "due", "planned", "triage", "inheritance", "tags", "blocking",
      ]
    )
  }

  @Test(
    "ledger total matches ListModel's engage-row urgency for the same seeded world — single source of truth, not two independent scorer copies"
  ) func ledgerTotalMatchesEngageRowUrgency() async throws {
    // Every non-trivial scoring input at once: a user-tuned priority
    // coefficient (exercises `coefficientRecords` wiring), an inherited
    // area coefficient (`areaRecords`/ancestor-map wiring), a weighted tag
    // membership (DO-47's `tagRecords`/`tagMembershipRecords` wiring), and a
    // direct blocks link (DO-46's `actionRecords`/`blocksLinkRecords`
    // wiring). Any subset alone could pass with a subtly wrong copy of the
    // construction logic that happens to agree at the all-defaults case;
    // all together do not.
    try insertCoefficient(.low, value: 10)
    let area = Area(title: "Health", urgencyCoefficient: 3)
    try insert(area)
    let action = Action(
      title: "Boosted low-priority action",
      status: .toDo,
      priority: .low,
      parent: .area(area.id)
    )
    try insert(action)
    let tag = try seedTag(name: "errands", coefficient: 1.5)
    _ = try seedTagMembership(action: action, tag: tag)
    let blocked = Action(title: "Blocked downstream", status: .toDo, parent: .area(area.id))
    try insert(blocked)
    try seedBlocksLink(from: .action(action.id), to: .action(blocked.id))

    let fieldsModel = ActionFieldsModel()
    let listModel = ListFeature.ListModel()
    try await fieldsModel.load()
    try await listModel.load()

    let ledger = fieldsModel.ledger(for: action)
    #expect(ledger.total == listModel.urgency(for: action))
    // All four seeded inputs actually contributed — guards against the
    // parity above passing because BOTH models dropped the same input (e.g.
    // both `context(for:)` implementations independently regressing their
    // `priorityCoefficients`/`areasByID` merge would still agree with each
    // other on a wrong-but-equal total with no row-level check).
    //
    // priority: `.low`'s tuned coefficient (10, seeded above) times
    // `PriorityTerm`'s always-1 magnitude.
    #expect(ledger.rows.first { $0.term.name == "priority" }?.contribution == 10)
    // inheritance: Health's `urgencyCoefficient` (3, seeded above) times
    // `InheritanceTerm`'s always-1 magnitude when a winning ancestor exists.
    #expect(ledger.rows.first { $0.term.name == "inheritance" }?.contribution == 3)
    #expect(ledger.rows.first { $0.term.name == "tags" }?.isZero == false)
    #expect(ledger.rows.first { $0.term.name == "blocking" }?.isZero == false)
  }

  @Test(
    "a synced term-knob (not priority) reaches both models identically — DO-43 follow-up wiring"
  ) func ledgerAndEngageRowAgreeOnSyncedTermKnob() async throws {
    // The DO-43 follow-up's own regression target: ``ledgerTotalMatchesEngageRowUrgency``
    // above only exercises the priority/inheritance/tags/blocking inputs that
    // predate this ticket. This seeds a *non-priority* term knob — the
    // due-date coefficient, via ``DatabaseClient/CoefficientConfigRecord`` —
    // and proves two things a wiring bug could break independently: (a) the
    // tuned value actually reached ``UrgencyEngine/DueDateTerm`` rather than
    // silently falling back to its built-in default, and (b) both
    // ``ActionFieldsModel/ledger(for:)`` and ``ListFeature/ListModel/urgency(for:)``
    // agree on the resulting total for the same seeded world — the same
    // parity discipline, extended to the knobs DO-43 landed but nothing
    // wired until now.
    let tunedDueCoefficient = DueDateTerm.defaultCoefficient + 100
    try insertCoefficientConfig(dueCoefficient: tunedDueCoefficient)
    // 3 days out — inside `DueDateTerm`'s default 14-day horizon, so the
    // term's magnitude (and therefore its contribution) is nonzero and the
    // tuned coefficient's effect is actually observable.
    let dueDate = Date(timeIntervalSince1970: 1_000_000 + 3 * 86_400)
    let action = Action(title: "Has a due date", status: .toDo, dueDate: dueDate)
    try insert(action)

    let fieldsModel = ActionFieldsModel()
    let listModel = ListFeature.ListModel()
    try await fieldsModel.load()
    try await listModel.load()

    let ledger = fieldsModel.ledger(for: action)
    let dueRow = try #require(ledger.rows.first { $0.term.name == "due" })

    // The tuned coefficient actually reached the term — not silently
    // defaulted (which would make this whole test vacuous).
    #expect(dueRow.term.coefficient == tunedDueCoefficient)
    #expect(dueRow.term.coefficient != DueDateTerm.defaultCoefficient)
    #expect(!dueRow.isZero)

    // Parity: both scoring surfaces total the exact same score for the exact
    // same synced knob.
    #expect(ledger.total == listModel.urgency(for: action))
  }

  @Test("a zero-contribution row (no due date) is still present and flagged, dimmed not hidden")
  func ledgerKeepsZeroContributionRowsVisible() async throws {
    let action = try seedTriageAction(title: "No due date set")
    let model = ActionFieldsModel()
    try await model.load()

    let ledger = model.ledger(for: action)

    let due = try #require(ledger.rows.first { $0.term.name == "due" })
    #expect(due.isZero)
    #expect(due.detail == "no due date")
  }
}

// MARK: - TimeAvailableBucket (T-TIME, DO-23)

@Suite struct TimeAvailableBucketTests {
  @Test("every bucket's own seconds value maps back to itself exactly") func exactSecondsRoundTrip()
  {
    for bucket in TimeAvailableBucket.allCases {
      #expect(TimeAvailableBucket(nearestTo: bucket.seconds) == bucket)
    }
  }

  @Test("a seconds value between two buckets snaps to the nearer one")
  func nearestFallbackPicksCloserBucket() {
    // 20 min is 5 min from 15 min and 10 min from 30 min — nearer to 15 min.
    #expect(TimeAvailableBucket(nearestTo: 20 * 60) == .fifteenMinutes)
    // 10 min is 5 min from both 5 min and 15 min — `min` keeps the first
    // encountered on a tie, which is `.fiveMinutes` (allCases declaration
    // order).
    #expect(TimeAvailableBucket(nearestTo: 10 * 60) == .fiveMinutes)
  }

  @Test("any value at or beyond the top bucket maps to fourHoursPlus")
  func largeValueMapsToTopBucket() {
    #expect(TimeAvailableBucket(nearestTo: 8 * 60 * 60) == .fourHoursPlus)
    #expect(TimeAvailableBucket(nearestTo: 100 * 60 * 60) == .fourHoursPlus)
  }
}

// MARK: - Seed helpers (direct DB writes, bypassing SyncEngine so
// pendingMutations() reflects only what ActionFieldsModel itself produces)

@MainActor private func seedTriageAction(
  title: String,
  parent: ActionParent? = nil,
  dueDate: Date? = nil,
  deferDate: Date? = nil,
  plannedDate: Date? = nil,
  timeAvailable: Int? = nil,
  energy: SharedUtilities.EntityID<EnergyOption>? = nil
) throws -> Action {
  @Dependency(\.defaultDatabase) var database
  let action = Action(
    title: title,
    status: .triage,
    parent: parent,
    dueDate: dueDate,
    deferDate: deferDate,
    plannedDate: plannedDate,
    timeAvailable: timeAvailable,
    energy: energy
  )
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
  return action
}

@MainActor private func seedArea(title: String) throws -> Area {
  @Dependency(\.defaultDatabase) var database
  let area = Area(title: title)
  try database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }
  return area
}

@MainActor private func seedProject(title: String) throws -> Project {
  @Dependency(\.defaultDatabase) var database
  let project = Project(title: title)
  try database.write { db in try ProjectRecord.upsert { ProjectRecord(project) }.execute(db) }
  return project
}

// MARK: DO-33 ledger seed helpers
//
// Mirrors ``ListFeatureTests``' own bare `insert(_:)` idiom (write straight
// to the client store, bypassing SyncEngine/mutation validation) rather than
// importing that file's `private` helpers, which Swift's file-scoped
// `private` makes unreachable from here regardless of target — these are
// the DO-33 tests' own copies of the same pattern, not a second design.

/// Write a fully-specified action straight into the client store — unlike
/// ``seedTriageAction(...)``, lets a ledger/parity test control `status`,
/// `priority`, and `parent` together (a Triage-only helper can't build the
/// "Active project, tuned priority, inherited coefficient" world the parity
/// test needs).
@MainActor private func insert(_ action: Action) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try ActionRecord.upsert { ActionRecord(action) }.execute(db) }
}

/// Write an area straight into the client store — the ``insert(_ action:)``
/// analogue for ``Area``, used where the ledger test needs a specific
/// `urgencyCoefficient` that ``seedArea(title:)`` (always `nil`) can't
/// express.
@MainActor private func insert(_ area: Area) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in try AreaRecord.upsert { AreaRecord(area) }.execute(db) }
}

/// Write (or overwrite) the user's coefficient for `priority` straight into
/// the client store — the parity test's "user-tuned coefficient" input,
/// mirroring what ``ListFeature/ListModel/setCoefficient(_:to:)`` would
/// eventually write, without going through ``SyncEngine``.
@MainActor private func insertCoefficient(_ priority: Priority, value: Double) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try CoefficientRecord.upsert { CoefficientRecord(priority: priority, value: value) }.execute(db)
  }
}

/// Write the singleton ``DatabaseClient/CoefficientConfigRecord`` row straight
/// into the client store with a tuned due-date coefficient — the DO-43
/// follow-up parity test's "synced non-priority knob" input, mirroring
/// ``insertCoefficient(_:value:)`` for the term-knob half of the coefficient
/// config, without going through ``SyncEngine``.
@MainActor private func insertCoefficientConfig(dueCoefficient: Double) throws {
  @Dependency(\.defaultDatabase) var database
  try database.write { db in
    try CoefficientConfigRecord.upsert { CoefficientConfigRecord(dueCoefficient: dueCoefficient) }
      .execute(db)
  }
}

// `SharedModels.Tag` is qualified below — bare `Tag` is ambiguous against
// `Testing.Tag` (Swift Testing's own test-tagging type), which this file's
// `import Testing` also brings into scope.
@MainActor private func seedTag(name: String, coefficient: Double = 0) throws -> SharedModels.Tag {
  @Dependency(\.defaultDatabase) var database
  let tag = SharedModels.Tag(name: name, coefficient: coefficient)
  try database.write { db in try TagRecord.upsert { TagRecord(tag) }.execute(db) }
  return tag
}

/// Write a blocks link straight into the client store — the parity test's
/// "blocking contribution" input for ``UrgencyEngine/BlockingTerm``.
@MainActor private func seedBlocksLink(from: BlocksEndpoint, to: BlocksEndpoint) throws {
  @Dependency(\.defaultDatabase) var database
  let link = BlocksLink(from: from, to: to)
  try database.write { db in try BlocksLinkRecord.upsert { BlocksLinkRecord(link) }.execute(db) }
}

@MainActor private func seedEnergyOption(name: String, sortIndex: Int) throws -> EnergyOption {
  @Dependency(\.defaultDatabase) var database
  let option = EnergyOption(name: name, sortIndex: sortIndex)
  try database.write { db in
    try EnergyOptionRecord.upsert { EnergyOptionRecord(option) }.execute(db)
  }
  return option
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
