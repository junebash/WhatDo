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
}
