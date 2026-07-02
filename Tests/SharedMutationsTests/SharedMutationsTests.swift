import Dependencies
import Foundation
import SharedModels
import SharedUtilities
import Testing

@testable import SharedMutations

@Suite("SharedMutations") struct SharedMutationsTests {
  // A whole-second date survives the shared ISO-8601 wire format's millisecond
  // precision, so JSON round-trips stay exactly equal.
  private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  private static func actionID(_ n: Int) -> ID<Action> {
    ID(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func mutationID(_ n: Int) -> ID<Mutation> {
    ID(rawValue: UUID(uuid: (0xAA, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func action(_ n: Int, title: String, createdAt: Date) -> Action {
    Action(id: actionID(n), title: title, createdAt: createdAt)
  }

  private static func projectID(_ n: Int) -> ID<Project> {
    ID(rawValue: UUID(uuid: (0xBB, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func areaID(_ n: Int) -> ID<Area> {
    ID(rawValue: UUID(uuid: (0xCC, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func project(_ n: Int, title: String, createdAt: Date) -> Project {
    Project(id: projectID(n), title: title, createdAt: createdAt)
  }

  private static func area(_ n: Int, title: String, createdAt: Date) -> Area {
    Area(id: areaID(n), title: title, createdAt: createdAt)
  }

  // MARK: Offline creation

  @Test("A mutation is minted offline: no sequence, local author, injected id/clock")
  func createOffline() {
    let mutation = withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      Mutation.create(Action(title: "Buy milk"))
    }

    #expect(mutation.sequence == nil)
    #expect(mutation.author == .local)
    #expect(mutation.timestamp == Self.t0)
    #expect(mutation.entityKind == .action)
    // The mutation id and the created action's id are minted independently.
    #expect(mutation.id.rawValue == UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    #expect(mutation.entityID == UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
  }

  // MARK: Encoding

  @Test("Every op kind round-trips through the shared JSON coders") func encodingRoundTrip() throws
  {
    let mutations: [Mutation] = [
      .create(
        Self.action(1, title: "Ship it", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0),
      .setActionFields(
        Self.actionID(1), [.title("Ship it now"), .status(.toDo), .priority(.high)],
        id: Self.mutationID(2), timestamp: Self.t0, sequence: 7),
      .setActionFields(
        Self.actionID(1),
        [
          .dueDate(Self.t0), .deferDate(nil),
          .parent(
            .area(ID(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9))))),
        ], id: Self.mutationID(3), timestamp: Self.t0),
      .setCoefficient(.high, to: 2.5, id: Self.mutationID(4), timestamp: Self.t0),
      .deleteAction(Self.actionID(1), id: Self.mutationID(5), timestamp: Self.t0, sequence: 42),
    ]

    for mutation in mutations {
      let data = try JSONEncoder.whatDo.encode(mutation)
      let decoded = try JSONDecoder.whatDo.decode(Mutation.self, from: data)
      #expect(decoded == mutation)
    }
  }

  // MARK: Replay basics

  @Test("Replaying create then set-fields materializes the updated action")
  func replayCreateThenSet() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "Draft", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .setActionFields(
        Self.actionID(1), [.title("Final"), .status(.toDo), .priority(.medium)],
        id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]

    let state = WorldState.materialize(log)

    let action = state.actions[Self.actionID(1)]
    #expect(action?.title == "Final")
    #expect(action?.status == .toDo)
    #expect(action?.priority == .medium)
    #expect(state.liveActions.count == 1)
  }

  @Test("Replay is order-independent: shuffled input yields the same state")
  func replayOrderIndependent() {
    let create = Mutation.create(
      Self.action(1, title: "A", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
      sequence: 1)
    let set = Mutation.setActionFields(
      Self.actionID(1), [.title("B")], id: Self.mutationID(2), timestamp: Self.t0, sequence: 2)

    #expect(WorldState.materialize([create, set]) == WorldState.materialize([set, create]))
  }

  // MARK: Per-field LWW

  @Test("Higher server sequence wins per field") func lwwBySequence() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "v0", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
        sequence: 1),
      .setActionFields(
        Self.actionID(1), [.title("winner")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 10),
      .setActionFields(
        Self.actionID(1), [.title("loser")], id: Self.mutationID(2), timestamp: Self.t0, sequence: 5
      ),
    ]

    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "winner")
  }

  @Test("An unsequenced optimistic write beats an already-ordered write on the same field")
  func lwwPendingBeatsSequenced() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "server", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 100),
      // Local optimistic edit, not yet ordered by the server.
      .setActionFields(
        Self.actionID(1), [.title("local pending")], id: Self.mutationID(2),
        timestamp: Self.t0.addingTimeInterval(-1_000), sequence: nil),
    ]

    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "local pending")
  }

  @Test("Among unsequenced writes, the later field timestamp wins") func lwwPendingByTimestamp() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "base", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .setActionFields(
        Self.actionID(1), [.title("earlier")], id: Self.mutationID(2),
        timestamp: Self.t0.addingTimeInterval(10)),
      .setActionFields(
        Self.actionID(1), [.title("later")], id: Self.mutationID(3),
        timestamp: Self.t0.addingTimeInterval(20)),
    ]

    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "later")
  }

  @Test("Distinct fields commute — writing title and priority never clobber each other")
  func distinctFieldsCommute() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "t", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
        sequence: 1),
      .setActionFields(
        Self.actionID(1), [.priority(.high)], id: Self.mutationID(2), timestamp: Self.t0,
        sequence: 3),
      .setActionFields(
        Self.actionID(1), [.title("renamed")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 2),
    ]

    let action = WorldState.materialize(log).actions[Self.actionID(1)]
    #expect(action?.title == "renamed")
    #expect(action?.priority == .high)
  }

  // MARK: Tombstones

  @Test("Delete tombstones the action and blocks later writes and re-creation")
  func tombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "doomed", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .deleteAction(Self.actionID(1), id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      // Later writes and a re-create must not resurrect it.
      .setActionFields(
        Self.actionID(1), [.title("zombie")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 3),
      .create(
        Self.action(1, title: "reborn", createdAt: Self.t0), id: Self.mutationID(4),
        timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)
    #expect(state.actions[Self.actionID(1)] == nil)
    #expect(state.tombstonedActions.contains(Self.actionID(1)))
    #expect(state.liveActions.isEmpty)
  }

  // MARK: Entity-kind routing (JB-270)

  // These pin the routing seams the multi-entity refactor introduced, so a later
  // kind (Project/Area) can be threaded through create → mutate → materialize by
  // adding arms, not rewriting Action logic.

  @Test("Delete routes on entity kind: a coefficient-config delete is a no-op")
  func deleteRoutesOnEntityKind() {
    // A (malformed) delete against the coefficient config must not touch the
    // action projection — the delete path routes on `entityKind`, so a kind
    // with no delete lifecycle simply falls through.
    let bogusDelete = Mutation(
      id: Self.mutationID(9), entityID: CoefficientConfig.entityID, entityKind: .coefficientConfig,
      timestamp: Self.t0, operation: .delete, sequence: 1)
    let create = Mutation.create(
      Self.action(1, title: "alive", createdAt: Self.t0), id: Self.mutationID(1),
      timestamp: Self.t0, sequence: 2)

    let state = WorldState.materialize([bogusDelete, create])

    #expect(state.actions[Self.actionID(1)]?.title == "alive")
    #expect(state.tombstonedActions.isEmpty)
  }

  @Test("A createAction whose envelope kind disagrees is ignored") func createKindMismatch() {
    // The create arm guards on `entityKind == .action`, so a mislabeled envelope
    // never inserts into the action projection.
    let mismatched = Mutation(
      id: Self.mutationID(9), entityID: Self.actionID(1).rawValue, entityKind: .coefficientConfig,
      timestamp: Self.t0,
      operation: .createAction(Self.action(1, title: "nope", createdAt: Self.t0)), sequence: 1)

    let state = WorldState.materialize([mismatched])

    #expect(state.actions.isEmpty)
  }

  @Test("A setFields drops changes whose owning kind disagrees with the envelope")
  func setFieldsKindMismatch() {
    // Regression for the reference/SQL-fold agreement fix: WorldState routes a
    // field write only when its owning kind matches the envelope, exactly as the
    // client and server folds guard. A mislabeled envelope's foreign-kind changes
    // (a project field and a coefficient carried under an `.action` envelope) are
    // dropped, while a correctly-owned change in the same batch still applies.
    let create = Mutation(
      id: Self.mutationID(1), entityID: Self.actionID(1).rawValue, entityKind: .action,
      timestamp: Self.t0,
      operation: .createAction(Self.action(1, title: "original", createdAt: Self.t0)), sequence: 1)
    let mixed = Mutation(
      id: Self.mutationID(2), entityID: Self.actionID(1).rawValue, entityKind: .action,
      timestamp: Self.t0,
      operation: .setFields([.projectTitle("foreign"), .coefficient(.high, 99), .title("renamed")]),
      sequence: 2)

    let state = WorldState.materialize([create, mixed])

    // The action-owned change landed; the foreign project field and coefficient
    // were dropped rather than written to the wrong projection.
    #expect(state.actions[Self.actionID(1)]?.title == "renamed")
    #expect(state.projects.isEmpty)
    #expect(state.coefficients.isEmpty)
  }

  // MARK: Coefficients

  @Test("Per-priority coefficients are independent fields under LWW")
  func coefficientsAreIndependent() {
    let log: [Mutation] = [
      .setCoefficient(.high, to: 1.0, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .setCoefficient(.low, to: 0.2, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      // Overwrite .high; .low must be untouched.
      .setCoefficient(.high, to: 3.0, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
    ]

    let state = WorldState.materialize(log)
    #expect(state.coefficients[.high] == 3.0)
    #expect(state.coefficients[.low] == 0.2)
  }

  @Test("Coefficient field keys are namespaced per priority") func coefficientFieldKeys() {
    #expect(FieldChange.coefficient(.high, 1).fieldKey == "coefficient.high")
    #expect(FieldChange.coefficient(.low, 1).fieldKey == "coefficient.low")
    #expect(FieldChange.title("x").fieldKey == "title")
  }

  // MARK: Pull cursor

  @Test("PullCursor advances only past higher server sequences, ignoring unordered ones")
  func pullCursorAdvance() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      var cursor = PullCursor.initial
      #expect(cursor.lastSequence == nil)

      cursor.advance(past: .create(Self.action(1, title: "a", createdAt: Self.t0), sequence: 5))
      #expect(cursor.lastSequence == 5)

      // A lower sequence and an unordered (nil) mutation leave the cursor put.
      cursor.advance(past: .deleteAction(Self.actionID(1), sequence: 3))
      cursor.advance(past: .setActionFields(Self.actionID(1), [.title("x")], sequence: nil))
      #expect(cursor.lastSequence == 5)

      cursor.advance(past: .deleteAction(Self.actionID(1), sequence: 9))
      #expect(cursor.lastSequence == 9)
    }
  }

  // MARK: End-to-end (the "Done when")

  @Test("Full offline log encodes, decodes, and replays to the expected materialized state")
  func endToEnd() throws {
    // Build a small offline log, some ordered by a server and some still pending.
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "Write PRD", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .create(
        Self.action(2, title: "Ship slice", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(2), timestamp: Self.t0.addingTimeInterval(1), sequence: 2),
      .setActionFields(
        Self.actionID(1), [.status(.done)], id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      .setCoefficient(.high, to: 2.0, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
      // A still-pending optimistic edit (no sequence yet).
      .setActionFields(
        Self.actionID(2), [.priority(.high), .title("Ship the slice")], id: Self.mutationID(5),
        timestamp: Self.t0.addingTimeInterval(2)),
    ]

    // Encode the whole log and decode it back — the sync wire round-trip.
    let data = try JSONEncoder.whatDo.encode(log)
    let decoded = try JSONDecoder.whatDo.decode([Mutation].self, from: data)
    #expect(decoded == log)

    let state = WorldState.materialize(decoded)

    #expect(state.liveActions.map(\.title) == ["Write PRD", "Ship the slice"])
    #expect(state.actions[Self.actionID(1)]?.status == .done)
    #expect(state.actions[Self.actionID(2)]?.priority == .high)
    #expect(state.coefficients[.high] == 2.0)
  }

  // MARK: Projects (JB-273)

  @Test("Project create + set-fields + delete round-trip through materialize")
  func projectRoundTrip() {
    let areaParent = Self.areaID(1)
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Health", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .create(
        Self.project(1, title: "Draft plan", createdAt: Self.t0), id: Self.mutationID(2),
        timestamp: Self.t0, sequence: 2),
      .setProjectFields(
        Self.projectID(1),
        [
          .projectTitle("Final plan"), .projectStatus(.active), .projectParent(.area(areaParent)),
          .projectDueDate(Self.t0), .projectDeferDate(nil), .projectPlannedDate(Self.t0),
        ], id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      // A second, doomed project to prove delete removes exactly one.
      .create(
        Self.project(2, title: "Doomed", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(4), timestamp: Self.t0.addingTimeInterval(1), sequence: 4),
      .deleteProject(Self.projectID(2), id: Self.mutationID(5), timestamp: Self.t0, sequence: 5),
    ]

    let state = WorldState.materialize(log)

    let project = state.projects[Self.projectID(1)]
    #expect(project?.title == "Final plan")
    #expect(project?.status == .active)
    #expect(project?.parent == .area(areaParent))
    #expect(project?.dueDate == Self.t0)
    #expect(project?.plannedDate == Self.t0)
    #expect(state.projects[Self.projectID(2)] == nil)
    #expect(state.tombstonedProjects.contains(Self.projectID(2)))
    #expect(state.liveProjects.map(\.title) == ["Final plan"])
  }

  @Test("Project fields resolve independently under per-field LWW") func projectFieldLWW() {
    let log: [Mutation] = [
      .create(
        Self.project(1, title: "v0", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      // A lower sequence loses the title; a distinct field (status) commutes.
      .setProjectFields(
        Self.projectID(1), [.projectTitle("winner")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 10),
      .setProjectFields(
        Self.projectID(1), [.projectTitle("loser"), .projectStatus(.done)], id: Self.mutationID(2),
        timestamp: Self.t0, sequence: 5),
    ]

    let project = WorldState.materialize(log).projects[Self.projectID(1)]
    #expect(project?.title == "winner")
    #expect(project?.status == .done)
  }

  @Test("A project tombstone is terminal: later writes and re-creation are dropped")
  func projectTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.project(1, title: "doomed", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .deleteProject(Self.projectID(1), id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .setProjectFields(
        Self.projectID(1), [.projectTitle("zombie")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 3),
      .create(
        Self.project(1, title: "reborn", createdAt: Self.t0), id: Self.mutationID(4),
        timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)
    #expect(state.projects[Self.projectID(1)] == nil)
    #expect(state.tombstonedProjects.contains(Self.projectID(1)))
    #expect(state.liveProjects.isEmpty)
  }

  // MARK: Areas (JB-273)

  @Test("Area create + set-fields + delete round-trip through materialize") func areaRoundTrip() {
    let parent = Self.areaID(9)
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Work", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
        sequence: 1),
      .setAreaFields(
        Self.areaID(1), [.areaTitle("Career"), .areaStatus(.onHold), .areaParent(parent)],
        id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(
        Self.area(2, title: "Doomed", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(3), timestamp: Self.t0.addingTimeInterval(1), sequence: 3),
      .deleteArea(Self.areaID(2), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)

    let area = state.areas[Self.areaID(1)]
    #expect(area?.title == "Career")
    #expect(area?.status == .onHold)
    #expect(area?.parent == parent)
    #expect(state.areas[Self.areaID(2)] == nil)
    #expect(state.tombstonedAreas.contains(Self.areaID(2)))
    #expect(state.liveAreas.map(\.title) == ["Career"])
  }

  @Test("Area fields resolve independently under per-field LWW") func areaFieldLWW() {
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "v0", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
        sequence: 1),
      .setAreaFields(
        Self.areaID(1), [.areaTitle("winner")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 10),
      .setAreaFields(
        Self.areaID(1), [.areaTitle("loser"), .areaStatus(.retired)], id: Self.mutationID(2),
        timestamp: Self.t0, sequence: 5),
    ]

    let area = WorldState.materialize(log).areas[Self.areaID(1)]
    #expect(area?.title == "winner")
    #expect(area?.status == .retired)
  }

  @Test("An area tombstone is terminal: later writes and re-creation are dropped")
  func areaTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "doomed", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .deleteArea(Self.areaID(1), id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .setAreaFields(
        Self.areaID(1), [.areaTitle("zombie")], id: Self.mutationID(3), timestamp: Self.t0,
        sequence: 3),
      .create(
        Self.area(1, title: "reborn", createdAt: Self.t0), id: Self.mutationID(4),
        timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)
    #expect(state.areas[Self.areaID(1)] == nil)
    #expect(state.tombstonedAreas.contains(Self.areaID(1)))
    #expect(state.liveAreas.isEmpty)
  }

  // MARK: Project/Area wire round-trip & field keys (JB-273)

  @Test("Project and area ops round-trip through the shared JSON coders")
  func projectAreaEncodingRoundTrip() throws {
    let mutations: [Mutation] = [
      .create(
        Self.project(1, title: "Ship", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0),
      .setProjectFields(
        Self.projectID(1),
        [
          .projectTitle("Ship it"), .projectStatus(.active),
          .projectParent(.project(Self.projectID(2))), .projectDueDate(Self.t0),
          .projectDeferDate(nil), .projectPlannedDate(Self.t0),
        ], id: Self.mutationID(2), timestamp: Self.t0, sequence: 7),
      .deleteProject(Self.projectID(1), id: Self.mutationID(3), timestamp: Self.t0, sequence: 8),
      .create(
        Self.area(1, title: "Life", createdAt: Self.t0), id: Self.mutationID(4), timestamp: Self.t0),
      .setAreaFields(
        Self.areaID(1), [.areaTitle("Life & work"), .areaStatus(.active), .areaParent(nil)],
        id: Self.mutationID(5), timestamp: Self.t0),
      .deleteArea(Self.areaID(1), id: Self.mutationID(6), timestamp: Self.t0, sequence: 9),
    ]

    for mutation in mutations {
      let data = try JSONEncoder.whatDo.encode(mutation)
      let decoded = try JSONDecoder.whatDo.decode(Mutation.self, from: data)
      #expect(decoded == mutation)
    }
  }

  @Test("Shared field names reuse stable keys across kinds; LWW stays per-entity-id")
  func crossKindFieldKeys() {
    // Reusing "title"/"status"/"parent" across kinds is safe because LWW is
    // scoped per entity id and kinds have disjoint ids.
    #expect(FieldChange.projectTitle("x").fieldKey == "title")
    #expect(FieldChange.areaTitle("x").fieldKey == "title")
    #expect(FieldChange.projectStatus(.active).fieldKey == "status")
    #expect(FieldChange.areaStatus(.active).fieldKey == "status")
    #expect(FieldChange.projectParent(nil).fieldKey == "parent")
    #expect(FieldChange.areaParent(nil).fieldKey == "parent")
    #expect(FieldChange.projectDueDate(nil).fieldKey == "dueDate")
  }

  @Test("Create factories derive entity id and kind from the payload")
  func createFactoriesDeriveEnvelope() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      let projectCreate = Mutation.create(Self.project(1, title: "P", createdAt: Self.t0))
      #expect(projectCreate.entityKind == .project)
      #expect(projectCreate.entityID == Self.projectID(1).rawValue)

      let areaCreate = Mutation.create(Self.area(1, title: "A", createdAt: Self.t0))
      #expect(areaCreate.entityKind == .area)
      #expect(areaCreate.entityID == Self.areaID(1).rawValue)
    }
  }

  // MARK: Validation of the new (kind, operation) pairs (JB-273)

  @Test("Well-formed project/area ops pass validation; mismatched pairs are malformed")
  func validationOfNewKinds() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      validationOfNewKindsBody()
    }
  }

  private func validationOfNewKindsBody() {
    // Well-formed against a live target.
    #expect(
      MutationValidation.reject(
        .create(Self.project(1, title: "P", createdAt: Self.t0)), targetStatus: .unknown) == nil)
    #expect(
      MutationValidation.reject(
        .setProjectFields(Self.projectID(1), [.projectTitle("x")]), targetStatus: .live) == nil)
    #expect(
      MutationValidation.reject(
        .create(Self.area(1, title: "A", createdAt: Self.t0)), targetStatus: .unknown) == nil)

    // createProject against an .area envelope is malformed.
    let mismatchedCreate = Mutation(
      id: Self.mutationID(1), entityID: Self.areaID(1).rawValue, entityKind: .area,
      timestamp: Self.t0, operation: .createProject(Self.project(1, title: "P", createdAt: Self.t0))
    )
    #expect(
      MutationValidation.reject(mismatchedCreate, targetStatus: .unknown) == .malformedOperation)

    // A project field written against an .area envelope is malformed.
    let mismatchedFields = Mutation(
      id: Self.mutationID(2), entityID: Self.areaID(1).rawValue, entityKind: .area,
      timestamp: Self.t0, operation: .setFields([.projectTitle("x")]))
    #expect(MutationValidation.reject(mismatchedFields, targetStatus: .live) == .malformedOperation)

    // A set-fields/delete against an unknown/tombstoned project is rejected.
    #expect(
      MutationValidation.reject(
        .setProjectFields(Self.projectID(1), [.projectTitle("x")]), targetStatus: .unknown)
        == .unknownEntity)
    #expect(
      MutationValidation.reject(.deleteArea(Self.areaID(1)), targetStatus: .tombstoned)
        == .tombstonedReference)
  }

  // MARK: Single-parent containment (§8.1/§8.4, JB-276)

  private static func action(_ n: Int, status: ActionStatusCategory, parent: ActionParent?)
    -> Action
  { Action(id: actionID(n), title: "a\(n)", status: status, parent: parent, createdAt: t0) }

  @Test("A Triage action may be parentless; any other category requires a parent on create")
  func containmentOnCreate() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      containmentOnCreateBody()
    }
  }

  private func containmentOnCreateBody() {
    // Triage is the only legal parentless state — capture's default.
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .triage, parent: nil)), targetStatus: .unknown) == nil)
    // A Triage action may still carry a parent (file-into-an-area-now).
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .triage, parent: .area(Self.areaID(1)))),
        targetStatus: .unknown) == nil)
    // A parented non-Triage action is well-formed.
    #expect(
      MutationValidation.reject(
        .create(Self.action(2, status: .toDo, parent: .project(Self.projectID(1)))),
        targetStatus: .unknown) == nil)
    // A parentless non-Triage action is rejected — including the terminal
    // categories, which are still "non-Triage" and so still require a parent.
    #expect(
      MutationValidation.reject(
        .create(Self.action(3, status: .toDo, parent: nil)), targetStatus: .unknown)
        == .missingParent)
    #expect(
      MutationValidation.reject(
        .create(Self.action(4, status: .done, parent: nil)), targetStatus: .unknown)
        == .missingParent)
  }

  @Test("A set-fields batch is judged on its resulting status/parent, not field-by-field")
  func containmentOnSetFields() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      containmentOnSetFieldsBody()
    }
  }

  private func containmentOnSetFieldsBody() {
    let triageOrphan = ActionContainment(status: .triage, parent: nil)
    let parentedToDo = ActionContainment(status: .toDo, parent: .area(Self.areaID(1)))

    // (b) Moving a parentless Triage action to To Do without a parent is refused.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.toDo)]), targetStatus: .live,
        currentAction: triageOrphan) == .missingParent)

    // The same move carrying a parent in the *same batch* is accepted — the rule
    // evaluates the post-application state, not each field alone.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.toDo), .parent(.project(Self.projectID(1)))]),
        targetStatus: .live, currentAction: triageOrphan) == nil)

    // (a) Clearing the parent of a live non-Triage action is refused.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.parent(nil)]), targetStatus: .live,
        currentAction: parentedToDo) == .missingParent)

    // Clearing the parent while *also* returning to Triage in the same batch is
    // fine — Triage may be parentless.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.triage), .parent(nil)]), targetStatus: .live,
        currentAction: parentedToDo) == nil)

    // A write that touches neither status nor parent leaves the invariant intact.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.title("renamed")]), targetStatus: .live,
        currentAction: parentedToDo) == nil)
  }

  @Test("Containment does not constrain projects, areas, or deletes")
  func containmentIgnoresNonActions() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      containmentIgnoresNonActionsBody()
    }
  }

  private func containmentIgnoresNonActionsBody() {
    // Projects and areas may sit at the top level (nil parent is legal).
    #expect(
      MutationValidation.reject(
        .create(Self.project(1, title: "P", createdAt: Self.t0)), targetStatus: .unknown) == nil)
    #expect(
      MutationValidation.reject(
        .create(Self.area(1, title: "A", createdAt: Self.t0)), targetStatus: .unknown) == nil)
    // Deleting a parentless non-Triage action is a tombstone, not a containment
    // change — it is accepted.
    #expect(MutationValidation.reject(.deleteAction(Self.actionID(1)), targetStatus: .live) == nil)
  }

  // MARK: Containment cycle detection (§8.1/§8.10, JB-277)

  @Test("A project or area set as its own parent is rejected as a self-parent cycle")
  func selfParentIsCycle() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      selfParentIsCycleBody()
    }
  }

  private func selfParentIsCycleBody() {
    #expect(
      MutationValidation.reject(
        .setProjectFields(Self.projectID(1), [.projectParent(.project(Self.projectID(1)))]),
        targetStatus: .live) == .cycle)
    #expect(
      MutationValidation.reject(
        .setAreaFields(Self.areaID(1), [.areaParent(Self.areaID(1))]), targetStatus: .live)
        == .cycle)
    // Even with no chain to walk (the default "nothing has a parent" lookup),
    // the trivial self-parent case is still caught — it needs no lookup at all.
    #expect(
      MutationValidation.cycleReason(
        .setProjectFields(Self.projectID(2), [.projectParent(.project(Self.projectID(2)))]),
        containerParent: { _ in nil }) == .cycle)
  }

  @Test("A deep containment chain rejects a reparent that would close the loop")
  func deepChainIsCycle() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      deepChainIsCycleBody()
    }
  }

  private func deepChainIsCycleBody() {
    // A's parent is B, B's parent is C — i.e. the chain A -> B -> C, all
    // projects, per a materialized lookup the pure walk is handed.
    let projectA = Self.projectID(1)
    let projectB = Self.projectID(2)
    let projectC = Self.projectID(3)
    let parents: [ContainerNode: ContainerNode] = [
      .project(projectA): .project(projectB), .project(projectB): .project(projectC),
    ]

    // Reparenting C under A would close the loop A -> B -> C -> A.
    #expect(
      MutationValidation.reject(
        .setProjectFields(projectC, [.projectParent(.project(projectA))]), targetStatus: .live,
        containerParent: { parents[$0] }) == .cycle)

    // Reparenting C under B (its own current grandparent, skipping a level) is
    // likewise a cycle: B -> C -> B.
    #expect(
      MutationValidation.reject(
        .setProjectFields(projectC, [.projectParent(.project(projectB))]), targetStatus: .live,
        containerParent: { parents[$0] }) == .cycle)
  }

  @Test(
    "A mixed project/area chain is walked correctly, and an unrelated reparent onto it is accepted")
  func mixedChainLegalReparentIsAccepted() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      mixedChainLegalReparentIsAcceptedBody()
    }
  }

  private func mixedChainLegalReparentIsAcceptedBody() {
    // A project chains into an area, which chains into a further area — a
    // "mixed" chain the walk must cross kinds to follow: project P1's parent
    // is area Ar1, and Ar1's parent is area Ar2.
    let p1 = Self.projectID(1)
    let ar1 = Self.areaID(1)
    let ar2 = Self.areaID(2)
    let parents: [ContainerNode: ContainerNode] = [
      .project(p1): .area(ar1), .area(ar1): .area(ar2),
    ]

    // An unrelated project reparented onto the tail of that chain is not its
    // own ancestor — the walk must terminate at nil (ar2 is top-level) without
    // ever mistaking crossing from project into area territory for a cycle.
    let unrelated = Self.projectID(2)
    #expect(
      MutationValidation.reject(
        .setProjectFields(unrelated, [.projectParent(.area(ar2))]), targetStatus: .live,
        containerParent: { parents[$0] }) == nil)

    // Re-parenting P1 itself further under Ar2 (skipping past Ar1) is likewise
    // legal — P1 is not its own ancestor either.
    #expect(
      MutationValidation.reject(
        .setProjectFields(p1, [.projectParent(.area(ar2))]), targetStatus: .live,
        containerParent: { parents[$0] }) == nil)
  }

  @Test("A corrupt stored cycle the mutation didn't create doesn't hang the walk")
  func alreadyCorruptStoredCycleTerminates() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      alreadyCorruptStoredCycleTerminatesBody()
    }
  }

  private func alreadyCorruptStoredCycleTerminatesBody() {
    // A pathological stored state where X and Y already point at each other
    // (should never happen, but the walk must still terminate rather than loop
    // forever) — an unrelated mutation walking through it must not hang, and
    // must not be blamed for a cycle it didn't create.
    let x = Self.areaID(8)
    let y = Self.areaID(9)
    let parents: [ContainerNode: ContainerNode] = [.area(x): .area(y), .area(y): .area(x)]

    #expect(
      MutationValidation.reject(
        .setAreaFields(Self.areaID(1), [.areaParent(x)]), targetStatus: .live,
        containerParent: { parents[$0] }) == nil)
  }

  // MARK: Convert Action <-> Project (§8.4, JB-278)

  @Test("Action → project → action round-trips at the same UUID with fields mapped")
  func convertRoundTrip() {
    // The one entity, addressed as either kind by the same raw UUID.
    let sharedID = Self.actionID(1).rawValue
    let asProject = ID<Project>(rawValue: sharedID)

    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Home", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
        sequence: 1),
      .create(
        Self.action(1, title: "Plan move", createdAt: Self.t0), id: Self.mutationID(2),
        timestamp: Self.t0, sequence: 2),
      .setActionFields(
        Self.actionID(1), [.status(.toDo), .parent(.area(Self.areaID(1))), .dueDate(Self.t0)],
        id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      .convertToProject(Self.actionID(1), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]

    let converted = WorldState.materialize(log)
    let project = converted.projects[asProject]
    #expect(project?.title == "Plan move")
    #expect(project?.status == .active)  // toDo → active
    #expect(project?.parent == .area(Self.areaID(1)))
    #expect(project?.dueDate == Self.t0)
    #expect(project?.createdAt == Self.t0)  // the creation anchor survives the kind change
    // The entity *moved* — it did not die, so nothing is tombstoned.
    #expect(converted.actions.isEmpty)
    #expect(converted.tombstonedActions.isEmpty)

    // Later mutations of the new kind apply at the same id; a stale write of
    // the vacated kind finds no live action and is dropped.
    let extended =
      log + [
        .setProjectFields(
          asProject, [.projectTitle("Move house")], id: Self.mutationID(5), timestamp: Self.t0,
          sequence: 5),
        .setActionFields(
          Self.actionID(1), [.title("stale")], id: Self.mutationID(6), timestamp: Self.t0,
          sequence: 6),
        .convertToAction(asProject, id: Self.mutationID(7), timestamp: Self.t0, sequence: 7),
      ]

    let roundTripped = WorldState.materialize(extended)
    let action = roundTripped.actions[Self.actionID(1)]
    #expect(action?.title == "Move house")  // the project-side edit survived the trip back
    #expect(action?.status == .toDo)  // active → toDo
    #expect(action?.parent == .area(Self.areaID(1)))
    #expect(action?.priority == Priority.none)
    #expect(action?.dueDate == Self.t0)
    #expect(action?.createdAt == Self.t0)
    #expect(roundTripped.projects.isEmpty)
    #expect(roundTripped.tombstonedProjects.isEmpty)
  }

  @Test("A converted entity still resolves as a parent endpoint under its original UUID")
  func convertedEntityResolvesAsParent() {
    let asProject = ID<Project>(rawValue: Self.actionID(1).rawValue)
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Home", createdAt: Self.t0), id: Self.mutationID(1), timestamp: Self.t0,
        sequence: 1),
      .create(
        Self.action(1, title: "Plan trip", createdAt: Self.t0), id: Self.mutationID(2),
        timestamp: Self.t0, sequence: 2),
      .setActionFields(
        Self.actionID(1), [.status(.toDo), .parent(.area(Self.areaID(1)))], id: Self.mutationID(3),
        timestamp: Self.t0, sequence: 3),
      .convertToProject(Self.actionID(1), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
      // A second action filed under the *converted* entity, by the same UUID
      // it had while it was still an action.
      .create(
        Self.action(2, title: "Book flights", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(5), timestamp: Self.t0.addingTimeInterval(1), sequence: 5),
      .setActionFields(
        Self.actionID(2), [.status(.toDo), .parent(.project(asProject))], id: Self.mutationID(6),
        timestamp: Self.t0, sequence: 6),
    ]

    let state = WorldState.materialize(log)
    #expect(state.actions[Self.actionID(2)]?.parent == .project(asProject))
    // The endpoint resolves: the parent id names a live project.
    #expect(state.projects[asProject]?.title == "Plan trip")
  }

  @Test("Status maps to the target workflow in both conversion directions")
  func conversionStatusMapping() {
    let forward: [(ActionStatusCategory, ProjectStatusCategory)] = [
      (.triage, .onHold), (.backlog, .onHold), (.toDo, .active), (.done, .done),
      (.cancelled, .cancelled),
    ]
    for (source, expected) in forward {
      let action = Action(
        id: Self.actionID(1), title: "a", status: source, parent: .area(Self.areaID(1)),
        createdAt: Self.t0)
      let project = Project(converting: action)
      #expect(project.status == expected)
      #expect(project.id.rawValue == Self.actionID(1).rawValue)
    }

    let reverse: [(ProjectStatusCategory, ActionStatusCategory)] = [
      (.active, .toDo), (.onHold, .backlog), (.done, .done), (.cancelled, .cancelled),
    ]
    for (source, expected) in reverse {
      let project = Project(
        id: Self.projectID(1), title: "p", status: source, parent: .area(Self.areaID(1)),
        createdAt: Self.t0)
      let action = Action(converting: project)
      #expect(action.status == expected)
      #expect(action.id.rawValue == Self.projectID(1).rawValue)
      #expect(action.priority == Priority.none)  // projects carry no priority to inherit
    }
  }

  @Test("A top-level project converts to a Triage action — §8.4 forbids floating actions")
  func parentlessProjectConvertsToTriage() {
    let project = Project(
      id: Self.projectID(1), title: "Someday", status: .active, createdAt: Self.t0)
    let action = Action(converting: project)
    #expect(action.status == .triage)
    #expect(action.parent == nil)
    #expect(action.title == "Someday")
  }

  @Test("Convert ops validate kind pairing and target existence") func convertValidation() {
    withDependencies {
      $0.uuid = .incrementing
      $0.date = .constant(Self.t0)
    } operation: {
      convertValidationBody()
    }
  }

  private func convertValidationBody() {
    // Well-formed against a live source entity.
    #expect(
      MutationValidation.reject(.convertToProject(Self.actionID(1)), targetStatus: .live) == nil)
    #expect(
      MutationValidation.reject(.convertToAction(Self.projectID(1)), targetStatus: .live) == nil)

    // The envelope must name the *source* kind: a convert-to-project against
    // anything but an action is malformed, and vice versa.
    let projectToProject = Mutation(
      id: Self.mutationID(1), entityID: Self.projectID(1).rawValue, entityKind: .project,
      timestamp: Self.t0, operation: .convertToProject)
    #expect(MutationValidation.reject(projectToProject, targetStatus: .live) == .malformedOperation)
    let actionToAction = Mutation(
      id: Self.mutationID(2), entityID: Self.actionID(1).rawValue, entityKind: .action,
      timestamp: Self.t0, operation: .convertToAction)
    #expect(MutationValidation.reject(actionToAction, targetStatus: .live) == .malformedOperation)

    // A convert needs a live source: unknown and tombstoned targets are
    // refused, so a stale convert of a vacated kind is rejected — never
    // silently misapplied.
    #expect(
      MutationValidation.reject(.convertToProject(Self.actionID(1)), targetStatus: .unknown)
        == .unknownEntity)
    #expect(
      MutationValidation.reject(.convertToAction(Self.projectID(1)), targetStatus: .tombstoned)
        == .tombstonedReference)
  }

  @Test("Convert ops round-trip through the shared JSON coders") func convertEncodingRoundTrip()
    throws
  {
    let mutations: [Mutation] = [
      .convertToProject(Self.actionID(1), id: Self.mutationID(1), timestamp: Self.t0, sequence: 3),
      .convertToAction(Self.projectID(1), id: Self.mutationID(2), timestamp: Self.t0),
    ]

    for mutation in mutations {
      let data = try JSONEncoder.whatDo.encode(mutation)
      let decoded = try JSONDecoder.whatDo.decode(Mutation.self, from: data)
      #expect(decoded == mutation)
    }
  }

  @Test("Converting into a tombstoned destination kind is dropped; the entity keeps its kind")
  func convertIntoTombstonedDestinationIsDropped() {
    // Pathological same-UUID setup: a project once lived (and died) at the
    // UUID an action now occupies. The destination tombstone is terminal, so
    // the convert is dropped and the entity stays an action.
    let doomedProject = ID<Project>(rawValue: Self.actionID(1).rawValue)
    let log: [Mutation] = [
      .create(
        Project(id: doomedProject, title: "old life", createdAt: Self.t0), id: Self.mutationID(1),
        timestamp: Self.t0, sequence: 1),
      .deleteProject(doomedProject, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(
        Self.action(1, title: "still an action", createdAt: Self.t0), id: Self.mutationID(3),
        timestamp: Self.t0, sequence: 3),
      .convertToProject(Self.actionID(1), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)
    #expect(state.actions[Self.actionID(1)]?.title == "still an action")
    #expect(state.projects[doomedProject] == nil)
    #expect(state.tombstonedProjects.contains(doomedProject))
  }
}
