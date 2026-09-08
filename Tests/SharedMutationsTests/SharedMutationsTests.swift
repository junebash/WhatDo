import Foundation
import SharedModels
import SharedUtilities
import TestSupport
import Testing
import ViewSpec

@testable import SharedMutations

@Suite("SharedMutations") struct SharedMutationsTests {
  // A whole-second date survives the shared ISO-8601 wire format's millisecond
  // precision, so JSON round-trips stay exactly equal.
  private static let t0 = Date(timeIntervalSince1970: 1_700_000_000)

  private static func actionID(_ n: Int) -> EntityID<Action> {
    EntityID(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func mutationID(_ n: Int) -> EntityID<Mutation> {
    EntityID(rawValue: UUID(uuid: (0xAA, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func action(_ n: Int, title: String, createdAt: Date) -> Action {
    Action(id: actionID(n), title: title, createdAt: createdAt)
  }

  private static func projectID(_ n: Int) -> EntityID<Project> {
    EntityID(rawValue: UUID(uuid: (0xBB, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func areaID(_ n: Int) -> EntityID<Area> {
    EntityID(rawValue: UUID(uuid: (0xCC, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func project(_ n: Int, title: String, createdAt: Date) -> Project {
    Project(id: projectID(n), title: title, createdAt: createdAt)
  }

  private static func area(_ n: Int, title: String, createdAt: Date) -> Area {
    Area(id: areaID(n), title: title, createdAt: createdAt)
  }

  private static func tagID(_ n: Int) -> EntityID<SharedModels.Tag> {
    EntityID(rawValue: UUID(uuid: (0xDD, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func tag(
    _ n: Int,
    name: String,
    coefficient: Double = 0,
    createdAt: Date
  ) -> SharedModels.Tag {
    SharedModels.Tag(id: tagID(n), name: name, coefficient: coefficient, createdAt: createdAt)
  }

  private static func membershipID(_ n: Int) -> EntityID<TagMembership> {
    EntityID(rawValue: UUID(uuid: (0xEE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func membership(
    _ n: Int,
    actionID: EntityID<Action>,
    tagID: EntityID<SharedModels.Tag>,
    createdAt: Date
  ) -> TagMembership {
    TagMembership(id: membershipID(n), actionID: actionID, tagID: tagID, createdAt: createdAt)
  }

  private static func energyOptionID(_ n: Int) -> EntityID<EnergyOption> {
    EntityID(rawValue: UUID(uuid: (0xFF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func energyOption(
    _ n: Int,
    name: String,
    sortIndex: Int,
    createdAt: Date
  ) -> EnergyOption {
    EnergyOption(id: energyOptionID(n), name: name, sortIndex: sortIndex, createdAt: createdAt)
  }

  private static func blocksLinkID(_ n: Int) -> EntityID<BlocksLink> {
    EntityID(rawValue: UUID(uuid: (0x11, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func blocksLink(
    _ n: Int,
    from: BlocksEndpoint,
    to: BlocksEndpoint,
    createdAt: Date
  ) -> BlocksLink { BlocksLink(id: blocksLinkID(n), from: from, to: to, createdAt: createdAt) }

  private static func relatesToLinkID(_ n: Int) -> EntityID<RelatesToLink> {
    EntityID(rawValue: UUID(uuid: (0x22, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func relatesToLink(
    _ n: Int,
    from: RelatesToEndpoint,
    to: RelatesToEndpoint,
    createdAt: Date
  ) -> RelatesToLink {
    RelatesToLink(id: relatesToLinkID(n), from: from, to: to, createdAt: createdAt)
  }

  private static func presetID(_ n: Int) -> EntityID<Preset> {
    EntityID(rawValue: UUID(uuid: (0x33, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(n))))
  }

  private static func preset(
    _ n: Int,
    name: String,
    sortIndex: Int = 0,
    isSeeded: Bool = false
  ) -> Preset {
    Preset(id: presetID(n), name: name, view: ViewSpec(), sortIndex: sortIndex, isSeeded: isSeeded)
  }

  // MARK: Offline creation

  @Test("A mutation is minted offline: no sequence, local author, injected id/clock")
  func createOffline() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    let mutation = Context.$current.withValue(context) {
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
        Self.action(1, title: "Ship it", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("Ship it now"), .status(.toDo), .priority(.high)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 7
      ),
      .setActionFields(
        Self.actionID(1),
        [
          .dueDate(Self.t0), .deferDate(nil), .timeAvailable(1_800),
          .parent(
            .area(EntityID(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9))))
          ),
        ],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ), .setCoefficient(.high, to: 2.5, id: Self.mutationID(4), timestamp: Self.t0),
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
        Self.action(1, title: "Draft", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("Final"), .status(.toDo), .priority(.medium)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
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
      Self.action(1, title: "A", createdAt: Self.t0),
      id: Self.mutationID(1),
      timestamp: Self.t0,
      sequence: 1
    )
    let set = Mutation.setActionFields(
      Self.actionID(1),
      [.title("B")],
      id: Self.mutationID(2),
      timestamp: Self.t0,
      sequence: 2
    )

    #expect(WorldState.materialize([create, set]) == WorldState.materialize([set, create]))
  }

  // MARK: Per-field LWW

  @Test("Higher server sequence wins per field") func lwwBySequence() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "v0", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("winner")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 10
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("loser")],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 5
      ),
    ]

    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "winner")
  }

  @Test("An unsequenced optimistic write beats an already-ordered write on the same field")
  func lwwPendingBeatsSequenced() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "server", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 100
      ),
      // Local optimistic edit, not yet ordered by the server.
      .setActionFields(
        Self.actionID(1),
        [.title("local pending")],
        id: Self.mutationID(2),
        timestamp: Self.t0.addingTimeInterval(-1_000),
        sequence: nil
      ),
    ]

    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "local pending")
  }

  @Test("Among unsequenced writes, the later field timestamp wins") func lwwPendingByTimestamp() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "base", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("earlier")],
        id: Self.mutationID(2),
        timestamp: Self.t0.addingTimeInterval(10)
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("later")],
        id: Self.mutationID(3),
        timestamp: Self.t0.addingTimeInterval(20)
      ),
    ]

    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "later")
  }

  @Test("Distinct fields commute — writing title and priority never clobber each other")
  func distinctFieldsCommute() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "t", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setActionFields(
        Self.actionID(1),
        [.priority(.high)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 3
      ),
      .setActionFields(
        Self.actionID(1),
        [.title("renamed")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]

    let action = WorldState.materialize(log).actions[Self.actionID(1)]
    #expect(action?.title == "renamed")
    #expect(action?.priority == .high)
  }

  // MARK: Scalar fields (DO-83)

  @Test("timeAvailable is set, cleared, and folds independently of other fields")
  func timeAvailableFold() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "t", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setActionFields(
        Self.actionID(1),
        [.timeAvailable(1_800)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let action = WorldState.materialize(log).actions[Self.actionID(1)]
    #expect(action?.timeAvailable == 1_800)
    #expect(action?.title == "t")

    let cleared = WorldState.materialize(
      log + [
        .setActionFields(
          Self.actionID(1),
          [.timeAvailable(nil)],
          id: Self.mutationID(3),
          timestamp: Self.t0,
          sequence: 3
        )
      ]
    ).actions[Self.actionID(1)]
    #expect(cleared?.timeAvailable == nil)
  }

  // MARK: Tombstones

  @Test("Delete tombstones the action and blocks later writes and re-creation")
  func tombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.action(1, title: "doomed", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ), .deleteAction(Self.actionID(1), id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      // Later writes and a re-create must not resurrect it.
      .setActionFields(
        Self.actionID(1),
        [.title("zombie")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      .create(
        Self.action(1, title: "reborn", createdAt: Self.t0),
        id: Self.mutationID(4),
        timestamp: Self.t0,
        sequence: 4
      ),
    ]

    let state = WorldState.materialize(log)
    #expect(state.actions[Self.actionID(1)] == nil)
    #expect(state.tombstonedActions.contains(Self.actionID(1)))
    #expect(state.liveActions.isEmpty)
  }

  @Test("Delete before create is terminal: the reference tombstones an id it never held")
  func deleteBeforeCreateIsTerminal() {
    // A `[delete X, create X]` log — X was never created first. The reference
    // tombstones unconditionally, so the tombstone is terminal and the later
    // create is ignored. This is the contract the client and Postgres SQL folds
    // must match (FU-06); locking it here guards against a reference regression.
    let log: [Mutation] = [
      .deleteAction(Self.actionID(1), id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(
        Self.action(1, title: "reborn", createdAt: Self.t0),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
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
      id: Self.mutationID(9),
      entityID: CoefficientConfig.entityID,
      entityKind: .coefficientConfig,
      timestamp: Self.t0,
      operation: .delete,
      sequence: 1
    )
    let create = Mutation.create(
      Self.action(1, title: "alive", createdAt: Self.t0),
      id: Self.mutationID(1),
      timestamp: Self.t0,
      sequence: 2
    )

    let state = WorldState.materialize([bogusDelete, create])

    #expect(state.actions[Self.actionID(1)]?.title == "alive")
    #expect(state.tombstonedActions.isEmpty)
  }

  @Test("A createAction whose envelope kind disagrees is ignored") func createKindMismatch() {
    // The create arm guards on `entityKind == .action`, so a mislabeled envelope
    // never inserts into the action projection.
    let mismatched = Mutation(
      id: Self.mutationID(9),
      entityID: Self.actionID(1).rawValue,
      entityKind: .coefficientConfig,
      timestamp: Self.t0,
      operation: .createAction(Self.action(1, title: "nope", createdAt: Self.t0)),
      sequence: 1
    )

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
      id: Self.mutationID(1),
      entityID: Self.actionID(1).rawValue,
      entityKind: .action,
      timestamp: Self.t0,
      operation: .createAction(Self.action(1, title: "original", createdAt: Self.t0)),
      sequence: 1
    )
    let mixed = Mutation(
      id: Self.mutationID(2),
      entityID: Self.actionID(1).rawValue,
      entityKind: .action,
      timestamp: Self.t0,
      operation: .setFields([.projectTitle("foreign"), .coefficient(.high, 99), .title("renamed")]),
      sequence: 2
    )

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
    #expect(FieldChange.timeAvailable(nil).fieldKey == "timeAvailable")
  }

  // MARK: Coefficient-config term knobs (DO-43)

  @Test("Every DO-43 term knob is an independent field under LWW, alongside priority")
  func coefficientConfigKnobsAreIndependent() {
    // A batch that sets several knobs plus a priority in one `setFields`, then
    // a later batch overwriting only one knob — every other field (including
    // the per-priority dictionary) must survive untouched, exactly like
    // `coefficientsAreIndependent` above.
    let log: [Mutation] = [
      .setCoefficientConfigFields(
        [
          .coefficient(.high, 1.0), .dueCoefficient(0.5), .plannedCoefficient(1.0),
          .plannedBaseBoost(3.0), .plannedGrowthPerDay(0.5), .plannedCap(10.0),
          .triageModifierCoefficient(8.0), .blockingMagnitudeCoefficient(2.0),
        ],
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setCoefficientConfigFields(
        [.plannedCap(12.0)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]

    let state = WorldState.materialize(log)
    let snapshot = state.coefficientConfig
    #expect(snapshot.priorityCoefficients[.high] == 1.0)
    #expect(snapshot.dueCoefficient == 0.5)
    #expect(snapshot.plannedCoefficient == 1.0)
    #expect(snapshot.plannedBaseBoost == 3.0)
    #expect(snapshot.plannedGrowthPerDay == 0.5)
    #expect(snapshot.plannedCap == 12.0)
    #expect(snapshot.triageModifierCoefficient == 8.0)
    #expect(snapshot.blockingMagnitudeCoefficient == 2.0)
  }

  @Test("An unset coefficient-config knob reads back nil, not a resolved default")
  func coefficientConfigKnobDefaultsToNil() {
    let state = WorldState.materialize([])
    let snapshot = state.coefficientConfig
    #expect(snapshot.dueCoefficient == nil)
    #expect(snapshot.plannedCap == nil)
    #expect(snapshot.blockingMagnitudeCoefficient == nil)
    #expect(snapshot.priorityCoefficients.isEmpty)
  }

  @Test(
    "DO-123: a nil coefficient-config write clears a previously-set knob back to unset, not to a resolved value"
  ) func coefficientConfigKnobResetToNilClears() {
    let log: [Mutation] = [
      .setCoefficientConfigFields(
        [.coefficient(.high, 1.0), .dueCoefficient(0.5), .plannedCap(10.0)],
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setCoefficientConfigFields(
        [.coefficient(.high, nil), .dueCoefficient(nil)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]

    let snapshot = WorldState.materialize(log).coefficientConfig
    // Reset knobs read back nil/absent…
    #expect(snapshot.priorityCoefficients[.high] == nil)
    #expect(snapshot.dueCoefficient == nil)
    // …and an untouched sibling field on the same singleton row survives,
    // exactly like `coefficientConfigKnobsAreIndependent()` above.
    #expect(snapshot.plannedCap == 10.0)
  }

  @Test("Coefficient-config term-knob field keys are stable and un-namespaced")
  func coefficientConfigFieldKeys() {
    #expect(FieldChange.dueCoefficient(1).fieldKey == "dueCoefficient")
    #expect(FieldChange.plannedCoefficient(1).fieldKey == "plannedCoefficient")
    #expect(FieldChange.plannedBaseBoost(1).fieldKey == "plannedBaseBoost")
    #expect(FieldChange.plannedGrowthPerDay(1).fieldKey == "plannedGrowthPerDay")
    #expect(FieldChange.plannedCap(1).fieldKey == "plannedCap")
    #expect(FieldChange.triageModifierCoefficient(1).fieldKey == "triageModifierCoefficient")
    #expect(FieldChange.blockingMagnitudeCoefficient(1).fieldKey == "blockingMagnitudeCoefficient")
  }

  @Test("Every coefficient-config field routes to the coefficientConfig kind")
  func coefficientConfigFieldsOwningKind() {
    let changes: [FieldChange] = [
      .coefficient(.none, 0), .dueCoefficient(0), .plannedCoefficient(0), .plannedBaseBoost(0),
      .plannedGrowthPerDay(0), .plannedCap(0), .triageModifierCoefficient(0),
      .blockingMagnitudeCoefficient(0),
    ]
    for change in changes { #expect(change.owningKind == .coefficientConfig, "\(change)") }
  }

  @Test("A setFields batch mixing a coefficient-config field into an action envelope is malformed")
  func coefficientConfigFieldOnWrongEnvelopeIsMalformed() {
    let mutation = Mutation(
      id: Self.mutationID(1),
      entityID: Self.actionID(1).rawValue,
      entityKind: .action,
      timestamp: Self.t0,
      operation: .setFields([.title("ok"), .dueCoefficient(0.5)]),
      sequence: nil
    )
    #expect(MutationValidation.malformedReason(mutation) == .malformedOperation)
  }

  // MARK: Pull cursor

  @Test("PullCursor advances only past higher server sequences, ignoring unordered ones")
  func pullCursorAdvance() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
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
        Self.action(1, title: "Write PRD", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .create(
        Self.action(2, title: "Ship slice", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(2),
        timestamp: Self.t0.addingTimeInterval(1),
        sequence: 2
      ),
      .setActionFields(
        Self.actionID(1),
        [.status(.done)],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ), .setCoefficient(.high, to: 2.0, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
      // A still-pending optimistic edit (no sequence yet).
      .setActionFields(
        Self.actionID(2),
        [.priority(.high), .title("Ship the slice")],
        id: Self.mutationID(5),
        timestamp: Self.t0.addingTimeInterval(2)
      ),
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
        Self.area(1, title: "Health", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .create(
        Self.project(1, title: "Draft plan", createdAt: Self.t0),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
      .setProjectFields(
        Self.projectID(1),
        [
          .projectTitle("Final plan"), .projectStatus(.active), .projectParent(.area(areaParent)),
          .projectDueDate(Self.t0), .projectDeferDate(nil), .projectPlannedDate(Self.t0),
          .projectUrgencyCoefficient(2.5),
        ],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      // A second, doomed project to prove delete removes exactly one.
      .create(
        Self.project(2, title: "Doomed", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(4),
        timestamp: Self.t0.addingTimeInterval(1),
        sequence: 4
      ), .deleteProject(Self.projectID(2), id: Self.mutationID(5), timestamp: Self.t0, sequence: 5),
    ]

    let state = WorldState.materialize(log)

    let project = state.projects[Self.projectID(1)]
    #expect(project?.title == "Final plan")
    #expect(project?.status == .active)
    #expect(project?.parent == .area(areaParent))
    #expect(project?.dueDate == Self.t0)
    #expect(project?.plannedDate == Self.t0)
    #expect(project?.urgencyCoefficient == 2.5)
    #expect(state.projects[Self.projectID(2)] == nil)
    #expect(state.tombstonedProjects.contains(Self.projectID(2)))
    #expect(state.liveProjects.map(\.title) == ["Final plan"])
  }

  // urgencyCoefficient's nil is load-bearing (Project.swift: "no override"
  // vs. an actively-suppressing value), so clearing it back to nil is a
  // distinct transition from never having set it — mirrors
  // ``timeAvailableFold``'s set-then-clear shape, but for the reference
  // fold's Project path, which projectRoundTrip only ever exercises with a
  // non-nil value.
  @Test("Project urgencyCoefficient clears back to nil through materialize")
  func projectUrgencyCoefficientNilClear() {
    let log: [Mutation] = [
      .create(
        Self.project(1, title: "Draft plan", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setProjectFields(
        Self.projectID(1),
        [.projectUrgencyCoefficient(2.5)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let project = WorldState.materialize(log).projects[Self.projectID(1)]
    #expect(project?.urgencyCoefficient == 2.5)

    let cleared = WorldState.materialize(
      log + [
        .setProjectFields(
          Self.projectID(1),
          [.projectUrgencyCoefficient(nil)],
          id: Self.mutationID(3),
          timestamp: Self.t0,
          sequence: 3
        )
      ]
    ).projects[Self.projectID(1)]
    #expect(cleared?.urgencyCoefficient == nil)
  }

  // DO-27: the three review fields fold through the reference materializer, and
  // the two nullable ones (frequency, date) clear back to nil — the same
  // set-then-clear shape as ``projectUrgencyCoefficientNilClear``.
  @Test("Project review fields round-trip and clear through materialize")
  func projectReviewFieldsFold() {
    let log: [Mutation] = [
      .create(
        Self.project(1, title: "Draft plan", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setProjectFields(
        Self.projectID(1),
        [
          .projectReviewChecklist(["Still worth doing?", "Next action clear?"]),
          .projectReviewFrequency(.weekly), .projectReviewDate(Self.t0),
        ],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let project = WorldState.materialize(log).projects[Self.projectID(1)]
    #expect(project?.reviewChecklist == ["Still worth doing?", "Next action clear?"])
    #expect(project?.reviewFrequency == .weekly)
    #expect(project?.reviewDate == Self.t0)

    let cleared = WorldState.materialize(
      log + [
        .setProjectFields(
          Self.projectID(1),
          [.projectReviewFrequency(nil), .projectReviewDate(nil)],
          id: Self.mutationID(3),
          timestamp: Self.t0,
          sequence: 3
        )
      ]
    ).projects[Self.projectID(1)]
    #expect(cleared?.reviewFrequency == nil)
    #expect(cleared?.reviewDate == nil)
    // The checklist is untouched by the clear — per-field LWW.
    #expect(cleared?.reviewChecklist == ["Still worth doing?", "Next action clear?"])
  }

  @Test("Project fields resolve independently under per-field LWW") func projectFieldLWW() {
    let log: [Mutation] = [
      .create(
        Self.project(1, title: "v0", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      // A lower sequence loses the title; a distinct field (status) commutes.
      .setProjectFields(
        Self.projectID(1),
        [.projectTitle("winner")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 10
      ),
      .setProjectFields(
        Self.projectID(1),
        [.projectTitle("loser"), .projectStatus(.done)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 5
      ),
    ]

    let project = WorldState.materialize(log).projects[Self.projectID(1)]
    #expect(project?.title == "winner")
    #expect(project?.status == .done)
  }

  @Test("A project tombstone is terminal: later writes and re-creation are dropped")
  func projectTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.project(1, title: "doomed", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ), .deleteProject(Self.projectID(1), id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .setProjectFields(
        Self.projectID(1),
        [.projectTitle("zombie")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      .create(
        Self.project(1, title: "reborn", createdAt: Self.t0),
        id: Self.mutationID(4),
        timestamp: Self.t0,
        sequence: 4
      ),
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
        Self.area(1, title: "Work", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setAreaFields(
        Self.areaID(1),
        [
          .areaTitle("Career"), .areaStatus(.onHold), .areaParent(parent),
          .areaUrgencyCoefficient(1.75),
        ],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
      .create(
        Self.area(2, title: "Doomed", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(3),
        timestamp: Self.t0.addingTimeInterval(1),
        sequence: 3
      ), .deleteArea(Self.areaID(2), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)

    let area = state.areas[Self.areaID(1)]
    #expect(area?.title == "Career")
    #expect(area?.status == .onHold)
    #expect(area?.parent == parent)
    #expect(area?.urgencyCoefficient == 1.75)
    #expect(state.areas[Self.areaID(2)] == nil)
    #expect(state.tombstonedAreas.contains(Self.areaID(2)))
    #expect(state.liveAreas.map(\.title) == ["Career"])
  }

  // Same nil-clear gap as ``projectUrgencyCoefficientNilClear``, for Area's
  // path through the reference fold.
  @Test("Area urgencyCoefficient clears back to nil through materialize")
  func areaUrgencyCoefficientNilClear() {
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Work", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setAreaFields(
        Self.areaID(1),
        [.areaUrgencyCoefficient(1.75)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let area = WorldState.materialize(log).areas[Self.areaID(1)]
    #expect(area?.urgencyCoefficient == 1.75)

    let cleared = WorldState.materialize(
      log + [
        .setAreaFields(
          Self.areaID(1),
          [.areaUrgencyCoefficient(nil)],
          id: Self.mutationID(3),
          timestamp: Self.t0,
          sequence: 3
        )
      ]
    ).areas[Self.areaID(1)]
    #expect(cleared?.urgencyCoefficient == nil)
  }

  // DO-27: the area analogue of ``projectReviewFieldsFold``.
  @Test("Area review fields round-trip and clear through materialize") func areaReviewFieldsFold() {
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Health", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setAreaFields(
        Self.areaID(1),
        [
          .areaReviewChecklist(["Balanced?"]), .areaReviewFrequency(.monthly),
          .areaReviewDate(Self.t0),
        ],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let area = WorldState.materialize(log).areas[Self.areaID(1)]
    #expect(area?.reviewChecklist == ["Balanced?"])
    #expect(area?.reviewFrequency == .monthly)
    #expect(area?.reviewDate == Self.t0)

    let cleared = WorldState.materialize(
      log + [
        .setAreaFields(
          Self.areaID(1),
          [.areaReviewFrequency(nil), .areaReviewDate(nil)],
          id: Self.mutationID(3),
          timestamp: Self.t0,
          sequence: 3
        )
      ]
    ).areas[Self.areaID(1)]
    #expect(cleared?.reviewFrequency == nil)
    #expect(cleared?.reviewDate == nil)
    #expect(cleared?.reviewChecklist == ["Balanced?"])
  }

  @Test("Area fields resolve independently under per-field LWW") func areaFieldLWW() {
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "v0", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .setAreaFields(
        Self.areaID(1),
        [.areaTitle("winner")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 10
      ),
      .setAreaFields(
        Self.areaID(1),
        [.areaTitle("loser"), .areaStatus(.retired)],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 5
      ),
    ]

    let area = WorldState.materialize(log).areas[Self.areaID(1)]
    #expect(area?.title == "winner")
    #expect(area?.status == .retired)
  }

  @Test("An area tombstone is terminal: later writes and re-creation are dropped")
  func areaTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "doomed", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ), .deleteArea(Self.areaID(1), id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .setAreaFields(
        Self.areaID(1),
        [.areaTitle("zombie")],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      .create(
        Self.area(1, title: "reborn", createdAt: Self.t0),
        id: Self.mutationID(4),
        timestamp: Self.t0,
        sequence: 4
      ),
    ]

    let state = WorldState.materialize(log)
    #expect(state.areas[Self.areaID(1)] == nil)
    #expect(state.tombstonedAreas.contains(Self.areaID(1)))
    #expect(state.liveAreas.isEmpty)
  }

  // MARK: Tags & tag membership (DO-53)

  @Test("Tag create → setFields (name, coefficient) → delete round-trip through WorldState")
  func tagLifecycleRoundTrip() {
    let doomed = Self.tag(2, name: "doomed", createdAt: Self.t0)
    let log: [Mutation] = [
      .create(
        Self.tag(1, name: "keep", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ), .create(doomed, id: Self.mutationID(2), timestamp: Self.t0),
      .setTagFields(
        Self.tagID(1),
        [.tagName("kept"), .tagCoefficient(2.5)],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ), .deleteTag(doomed.id, id: Self.mutationID(4), timestamp: Self.t0),
    ]

    let state = WorldState.materialize(log)
    #expect(state.liveTags.count == 1)
    #expect(state.tags[Self.tagID(1)]?.name == "kept")
    #expect(state.tags[Self.tagID(1)]?.coefficient == 2.5)
    #expect(state.tags[doomed.id] == nil)
    #expect(state.tombstonedTags.contains(doomed.id))
  }

  @Test("A tag tombstone is terminal: later writes and re-creation are dropped")
  func tagTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.tag(1, name: "doomed", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ), .deleteTag(Self.tagID(1), id: Self.mutationID(2), timestamp: Self.t0),
      .setTagFields(
        Self.tagID(1),
        [.tagName("zombie")],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ),
      .create(
        Self.tag(1, name: "reborn", createdAt: Self.t0),
        id: Self.mutationID(4),
        timestamp: Self.t0
      ),
    ]

    let state = WorldState.materialize(log)
    #expect(state.tags[Self.tagID(1)] == nil)
    #expect(state.tombstonedTags.contains(Self.tagID(1)))
  }

  @Test("Delete before create is terminal for a tag, mirroring deleteBeforeCreateIsTerminal()")
  func deleteBeforeCreateTagIsTerminal() {
    // A `[delete X, create X]` log where X's tag was never created first — the
    // fold-level idempotency contract (FU-06) extended to DO-53's Tag kind.
    // See ``deleteBeforeCreateIsTerminal()`` (Action) for the full rationale;
    // this locks the identical contract for every new kind the client and
    // Postgres SQL folds must also match.
    let log: [Mutation] = [
      .deleteTag(Self.tagID(1), id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(
        Self.tag(1, name: "reborn", createdAt: Self.t0),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let state = WorldState.materialize(log)
    #expect(state.tags[Self.tagID(1)] == nil)
    #expect(state.tombstonedTags.contains(Self.tagID(1)))
  }

  @Test("Tagging an action creates a link row; tagIDs(for:) reads it back")
  func tagMembershipCreateIsReadable() {
    let action = Self.actionID(1)
    let tag = Self.tagID(1)
    let log: [Mutation] = [
      .create(
        Self.membership(1, actionID: action, tagID: tag, createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      )
    ]
    let state = WorldState.materialize(log)
    #expect(state.tagIDs(for: action) == [tag])
  }

  @Test("Untagging deletes the membership row; tagIDs(for:) no longer includes it")
  func tagMembershipDeleteRemovesMembership() {
    let action = Self.actionID(1)
    let tag = Self.tagID(1)
    let membership = Self.membership(1, actionID: action, tagID: tag, createdAt: Self.t0)
    let log: [Mutation] = [
      .create(membership, id: Self.mutationID(1), timestamp: Self.t0),
      .deleteTagMembership(membership.id, id: Self.mutationID(2), timestamp: Self.t0),
    ]
    let state = WorldState.materialize(log)
    #expect(state.tagIDs(for: action).isEmpty)
    #expect(state.tombstonedTagMemberships.contains(membership.id))
  }

  @Test(
    "Delete before create is terminal for a tag-membership row, mirroring deleteBeforeCreateIsTerminal()"
  ) func deleteBeforeCreateTagMembershipIsTerminal() {
    // See ``deleteBeforeCreateIsTerminal()`` (Action) for the full rationale;
    // this locks the identical FU-06 contract for DO-53's TagMembership kind.
    let action = Self.actionID(1)
    let tag = Self.tagID(1)
    let membership = Self.membership(1, actionID: action, tagID: tag, createdAt: Self.t0)
    let log: [Mutation] = [
      .deleteTagMembership(membership.id, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(membership, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    let state = WorldState.materialize(log)
    #expect(state.tagMemberships[membership.id] == nil)
    #expect(state.tombstonedTagMemberships.contains(membership.id))
    #expect(state.tagIDs(for: action).isEmpty)
  }

  /// DO-53's headline correctness requirement: "concurrent offline tag/untag
  /// on two devices reconciles without losing memberships." A hand-built
  /// single-membership-id round-trip cannot exercise this — it only proves
  /// convergence if untag always targets exactly the row that survived, which
  /// is precisely the assumption that breaks under concurrency. This test
  /// runs the actual race:
  ///
  /// 1. Device A tags action X with tag T (mints membership M1) and syncs.
  /// 2. Device B, still offline from *before* A's write, independently tags
  ///    the same (X, T) pair (mints its own membership M2) — an OR-set add,
  ///    not an edit of M1, because two devices can't know about each other's
  ///    fresh ids while offline.
  /// 3. The reconciled log now carries both create rows. A read must
  ///    collapse them to a single tagID (dedup on the read side), matching
  ///    ``SharedModels/TagMembership``'s documented discipline.
  /// 4. One device untags X/T. Per that same discipline, untag must delete
  ///    **every** live membership row it knows for the pair — both M1 and
  ///    M2 — not just the one it happened to be showing. Deleting only one
  ///    would leave X still tagged, which is exactly the reconciliation bug
  ///    this ticket calls out.
  /// 5. After both deletes replay (in either order — LWW-independent, since
  ///    delete is unconditional per-row), the pair is fully untagged.
  @Test("Concurrent offline tag/untag across two devices reconciles without losing memberships")
  func concurrentTagUntagReconciles() {
    let action = Self.actionID(1)
    let tag = Self.tagID(1)
    let onDeviceA = Self.membership(1, actionID: action, tagID: tag, createdAt: Self.t0)
    let onDeviceB = Self.membership(
      2,
      actionID: action,
      tagID: tag,
      createdAt: Self.t0.addingTimeInterval(1)
    )

    // Both devices' offline tags reconcile into one log, in arrival order —
    // neither device saw the other's row before minting its own.
    let afterBothTag: [Mutation] = [
      .create(onDeviceA, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(
        onDeviceB,
        id: Self.mutationID(2),
        timestamp: Self.t0.addingTimeInterval(1),
        sequence: 2
      ),
    ]
    let stateAfterBothTag = WorldState.materialize(afterBothTag)
    // Two live rows, but the action reads as tagged exactly once.
    #expect(stateAfterBothTag.tagMemberships.count == 2)
    #expect(stateAfterBothTag.tagIDs(for: action) == [tag])
    // A convergent untag must target every live row this device's projection
    // knows about — this is what the query helper exists for.
    let knownLiveRows = stateAfterBothTag.tagMembershipIDs(actionID: action, tagID: tag)
    #expect(knownLiveRows == [onDeviceA.id, onDeviceB.id])

    // The full log: both creates, then a delete for every known live row —
    // order-independent, since a per-row tombstone doesn't race with anything
    // but a write to that same row.
    let sortedLiveRows = knownLiveRows.sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
    let untagMutations: [Mutation] = zip(sortedLiveRows, [3, 4]).map { rowID, n in
      .deleteTagMembership(rowID, id: Self.mutationID(n), timestamp: Self.t0)
    }
    let fullLog = afterBothTag + untagMutations
    let reconciled = WorldState.materialize(fullLog)
    #expect(reconciled.tagIDs(for: action).isEmpty)
    #expect(reconciled.tombstonedTagMemberships == [onDeviceA.id, onDeviceB.id])

    // Re-tagging afterward mints a fresh id and works normally — neither
    // membership id is "used up" or unrepresentable going forward.
    let retag = Self.membership(3, actionID: action, tagID: tag, createdAt: Self.t0)
    let afterRetag = WorldState.materialize(
      fullLog + [.create(retag, id: Self.mutationID(5), timestamp: Self.t0)]
    )
    #expect(afterRetag.tagIDs(for: action) == [tag])
  }

  @Test("createTag/createTagMembership are malformed against a mismatched entity kind")
  func tagMalformedOperations() {
    #expect(
      MutationValidation.malformedReason(
        Mutation(
          id: Self.mutationID(1),
          entityID: Self.tagID(1).rawValue,
          entityKind: .action,
          author: .local,
          timestamp: Self.t0,
          operation: .createTag(Self.tag(1, name: "x", createdAt: Self.t0))
        )
      ) == .malformedOperation
    )
    #expect(
      MutationValidation.malformedReason(
        Mutation(
          id: Self.mutationID(2),
          entityID: Self.membershipID(1).rawValue,
          entityKind: .tag,
          author: .local,
          timestamp: Self.t0,
          operation: .createTagMembership(
            Self.membership(1, actionID: Self.actionID(1), tagID: Self.tagID(1), createdAt: Self.t0)
          )
        )
      ) == .malformedOperation
    )
  }

  @Test("A setFields/delete against an unknown or tombstoned tag is rejected")
  func tagExistenceReasons() {
    #expect(
      MutationValidation.reject(
        .setTagFields(Self.tagID(1), [.tagName("x")], id: Self.mutationID(1), timestamp: Self.t0),
        targetStatus: .unknown
      ) == .unknownEntity
    )
    #expect(
      MutationValidation.reject(
        .deleteTag(Self.tagID(1), id: Self.mutationID(2), timestamp: Self.t0),
        targetStatus: .tombstoned
      ) == .tombstonedReference
    )
    #expect(
      MutationValidation.reject(
        .create(
          Self.tag(1, name: "x", createdAt: Self.t0),
          id: Self.mutationID(3),
          timestamp: Self.t0
        ),
        targetStatus: .unknown
      ) == nil
    )
  }

  // MARK: Energy options & the action energy reference (DO-52)

  @Test("EnergyOption create → setFields (name, sortIndex) → delete round-trip through WorldState")
  func energyOptionLifecycleRoundTrip() {
    let doomed = Self.energyOption(2, name: "doomed", sortIndex: 1, createdAt: Self.t0)
    let log: [Mutation] = [
      .create(
        Self.energyOption(1, name: "keep", sortIndex: 0, createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ), .create(doomed, id: Self.mutationID(2), timestamp: Self.t0),
      .setEnergyOptionFields(
        Self.energyOptionID(1),
        [.energyOptionName("kept"), .energyOptionSortIndex(5)],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ), .deleteEnergyOption(doomed.id, id: Self.mutationID(4), timestamp: Self.t0),
    ]

    let state = WorldState.materialize(log)
    #expect(state.liveEnergyOptions.count == 1)
    #expect(state.energyOptions[Self.energyOptionID(1)]?.name == "kept")
    #expect(state.energyOptions[Self.energyOptionID(1)]?.sortIndex == 5)
    #expect(state.energyOptions[doomed.id] == nil)
    #expect(state.tombstonedEnergyOptions.contains(doomed.id))
  }

  @Test("An energy-option tombstone is terminal: later writes and re-creation are dropped")
  func energyOptionTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(
        Self.energyOption(1, name: "doomed", sortIndex: 0, createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ), .deleteEnergyOption(Self.energyOptionID(1), id: Self.mutationID(2), timestamp: Self.t0),
      .setEnergyOptionFields(
        Self.energyOptionID(1),
        [.energyOptionName("zombie")],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ),
      .create(
        Self.energyOption(1, name: "reborn", sortIndex: 0, createdAt: Self.t0),
        id: Self.mutationID(4),
        timestamp: Self.t0
      ),
    ]

    let state = WorldState.materialize(log)
    #expect(state.energyOptions[Self.energyOptionID(1)] == nil)
    #expect(state.tombstonedEnergyOptions.contains(Self.energyOptionID(1)))
  }

  @Test(
    "Delete before create is terminal for an energy option, mirroring deleteBeforeCreateIsTerminal()"
  ) func deleteBeforeCreateEnergyOptionIsTerminal() {
    // See ``deleteBeforeCreateIsTerminal()`` (Action) for the full rationale;
    // this locks the identical FU-06 contract for DO-52's EnergyOption kind.
    let log: [Mutation] = [
      .deleteEnergyOption(
        Self.energyOptionID(1),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .create(
        Self.energyOption(1, name: "reborn", sortIndex: 0, createdAt: Self.t0),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let state = WorldState.materialize(log)
    #expect(state.energyOptions[Self.energyOptionID(1)] == nil)
    #expect(state.tombstonedEnergyOptions.contains(Self.energyOptionID(1)))
  }

  @Test(
    "liveEnergyOptions orders by sortIndex, then createdAt, then id — a stable tiebreak for a concurrent equal-index reorder"
  ) func liveEnergyOptionsOrdersWithStableTiebreak() {
    // Two options land at the same sortIndex — the shape an offline reorder
    // race on two devices leaves behind. The order must still be
    // deterministic, broken by createdAt then id, not left to dictionary
    // iteration order.
    let tiedEarlier = Self.energyOption(1, name: "earlier", sortIndex: 1, createdAt: Self.t0)
    let tiedLater = Self.energyOption(
      2,
      name: "later",
      sortIndex: 1,
      createdAt: Self.t0.addingTimeInterval(1)
    )
    let first = Self.energyOption(3, name: "first", sortIndex: 0, createdAt: Self.t0)
    let log: [Mutation] = [
      .create(tiedLater, id: Self.mutationID(1), timestamp: Self.t0),
      .create(first, id: Self.mutationID(2), timestamp: Self.t0),
      .create(tiedEarlier, id: Self.mutationID(3), timestamp: Self.t0),
    ]
    let state = WorldState.materialize(log)
    #expect(state.liveEnergyOptions.map(\.name) == ["first", "earlier", "later"])
  }

  @Test("Setting and clearing an action's energy reference folds independently of other fields")
  func actionEnergyFieldFoldsIndependently() {
    let action = Self.action(1, title: "Draft", createdAt: Self.t0)
    let log: [Mutation] = [
      .create(action, id: Self.mutationID(1), timestamp: Self.t0),
      .setActionFields(
        action.id,
        [.energy(Self.energyOptionID(1)), .title("Draft v2")],
        id: Self.mutationID(2),
        timestamp: Self.t0
      ),
    ]
    let afterSet = WorldState.materialize(log)
    #expect(afterSet.actions[action.id]?.energy == Self.energyOptionID(1))
    #expect(afterSet.actions[action.id]?.title == "Draft v2")

    let afterClear = WorldState.materialize(
      log + [
        .setActionFields(action.id, [.energy(nil)], id: Self.mutationID(3), timestamp: Self.t0)
      ]
    )
    #expect(afterClear.actions[action.id]?.energy == nil)
  }

  @Test("createEnergyOption is malformed against a mismatched entity kind")
  func energyOptionMalformedOperation() {
    #expect(
      MutationValidation.malformedReason(
        Mutation(
          id: Self.mutationID(1),
          entityID: Self.energyOptionID(1).rawValue,
          entityKind: .tag,
          author: .local,
          timestamp: Self.t0,
          operation: .createEnergyOption(
            Self.energyOption(1, name: "x", sortIndex: 0, createdAt: Self.t0)
          )
        )
      ) == .malformedOperation
    )
  }

  @Test("A setFields/delete against an unknown or tombstoned energy option is rejected")
  func energyOptionExistenceReasons() {
    #expect(
      MutationValidation.reject(
        .setEnergyOptionFields(
          Self.energyOptionID(1),
          [.energyOptionName("x")],
          id: Self.mutationID(1),
          timestamp: Self.t0
        ),
        targetStatus: .unknown
      ) == .unknownEntity
    )
    #expect(
      MutationValidation.reject(
        .deleteEnergyOption(Self.energyOptionID(1), id: Self.mutationID(2), timestamp: Self.t0),
        targetStatus: .tombstoned
      ) == .tombstonedReference
    )
  }

  // MARK: Presets (DO-35)

  @Test("Preset create → setFields (name, view, sortIndex) → delete round-trip through WorldState")
  func presetLifecycleRoundTrip() {
    let doomed = Self.preset(2, name: "doomed", sortIndex: 1)
    let newView = ViewSpec(includeInbox: false)
    let log: [Mutation] = [
      .create(
        Self.preset(1, name: "Today", sortIndex: 0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ), .create(doomed, id: Self.mutationID(2), timestamp: Self.t0),
      .setPresetFields(
        Self.presetID(1),
        [.presetName("Today!"), .presetView(newView), .presetSortIndex(5)],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ), .deletePreset(doomed.id, id: Self.mutationID(4), timestamp: Self.t0),
    ]

    let state = WorldState.materialize(log)
    #expect(state.livePresets.count == 1)
    #expect(state.presets[Self.presetID(1)]?.name == "Today!")
    #expect(state.presets[Self.presetID(1)]?.view == newView)
    #expect(state.presets[Self.presetID(1)]?.sortIndex == 5)
    #expect(state.presets[doomed.id] == nil)
    #expect(state.tombstonedPresets.contains(doomed.id))
  }

  @Test("A preset tombstone is terminal: later writes and re-creation are dropped")
  func presetTombstoneIsTerminal() {
    let log: [Mutation] = [
      .create(Self.preset(1, name: "doomed"), id: Self.mutationID(1), timestamp: Self.t0),
      .deletePreset(Self.presetID(1), id: Self.mutationID(2), timestamp: Self.t0),
      .setPresetFields(
        Self.presetID(1),
        [.presetName("zombie")],
        id: Self.mutationID(3),
        timestamp: Self.t0
      ), .create(Self.preset(1, name: "reborn"), id: Self.mutationID(4), timestamp: Self.t0),
    ]

    let state = WorldState.materialize(log)
    #expect(state.presets[Self.presetID(1)] == nil)
    #expect(state.tombstonedPresets.contains(Self.presetID(1)))
  }

  @Test("Delete before create is terminal for a preset, mirroring deleteBeforeCreateIsTerminal()")
  func deleteBeforeCreatePresetIsTerminal() {
    let log: [Mutation] = [
      .deletePreset(Self.presetID(1), id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(
        Self.preset(1, name: "reborn"),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
    ]
    let state = WorldState.materialize(log)
    #expect(state.presets[Self.presetID(1)] == nil)
    #expect(state.tombstonedPresets.contains(Self.presetID(1)))
  }

  @Test("livePresets orders by sortIndex, then id — a stable tiebreak with no createdAt leg")
  func livePresetsOrdersWithStableTiebreak() {
    // Two presets at the same sortIndex — the shape a concurrent offline
    // reorder can leave — must still produce a stable, deterministic order
    // (id, since Preset carries no createdAt to break the tie with).
    let a = Self.preset(1, name: "A", sortIndex: 0)
    let b = Self.preset(2, name: "B", sortIndex: 0)
    let log: [Mutation] = [
      .create(b, id: Self.mutationID(1), timestamp: Self.t0),
      .create(a, id: Self.mutationID(2), timestamp: Self.t0),
    ]
    let state = WorldState.materialize(log)
    let ordered = state.livePresets.map(\.id)
    #expect(ordered == [a, b].map(\.id).sorted { $0.rawValue.uuidString < $1.rawValue.uuidString })
  }

  @Test("createPreset is malformed against a mismatched entity kind")
  func presetMalformedOperation() {
    #expect(
      MutationValidation.malformedReason(
        Mutation(
          id: Self.mutationID(1),
          entityID: Self.presetID(1).rawValue,
          entityKind: .tag,
          author: .local,
          timestamp: Self.t0,
          operation: .createPreset(Self.preset(1, name: "x"))
        )
      ) == .malformedOperation
    )
  }

  @Test("A setFields/delete against an unknown or tombstoned preset is rejected")
  func presetExistenceReasons() {
    #expect(
      MutationValidation.reject(
        .setPresetFields(
          Self.presetID(1),
          [.presetName("x")],
          id: Self.mutationID(1),
          timestamp: Self.t0
        ),
        targetStatus: .unknown
      ) == .unknownEntity
    )
    #expect(
      MutationValidation.reject(
        .deletePreset(Self.presetID(1), id: Self.mutationID(2), timestamp: Self.t0),
        targetStatus: .tombstoned
      ) == .tombstonedReference
    )
  }

  @Test("Preset ops round-trip through the shared JSON coders, including the embedded ViewSpec")
  func presetEncodingRoundTrip() throws {
    let mutations: [Mutation] = [
      .create(
        Self.preset(1, name: "Today", sortIndex: 0, isSeeded: true),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ),
      .setPresetFields(
        Self.presetID(1),
        [
          .presetName("Today!"),
          .presetView(
            ViewSpec(
              filter: ViewFilter(match: .any, conditions: [.due(.isOnOrBefore(.today))]),
              sort: .urgencyDescending,
              includeInbox: true,
              limit: .top(12)
            )
          ), .presetSortIndex(3),
        ],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 5
      ), .deletePreset(Self.presetID(1), id: Self.mutationID(3), timestamp: Self.t0, sequence: 6),
    ]

    for mutation in mutations {
      let data = try JSONEncoder.whatDo.encode(mutation)
      let decoded = try JSONDecoder.whatDo.decode(Mutation.self, from: data)
      #expect(decoded == mutation)
    }
  }

  @Test("Nothing at the mutation-validation layer refuses deleting a seeded preset")
  func seededPresetDeleteIsNotRefusedHere() {
    // DO-99 §3.5 calls Today "not deletable" — but that is a UI-layer policy
    // this sweep deliberately leaves unenforced at this layer (see
    // ``EntityKind/preset``'s doc); `isSeeded` isn't even threaded through
    // `MutationValidation.reject`, so a delete of a seeded preset is accepted
    // exactly like any other live preset's.
    #expect(
      MutationValidation.reject(
        .deletePreset(Preset.todayID, id: Self.mutationID(1), timestamp: Self.t0),
        targetStatus: .live
      ) == nil
    )
  }

  // MARK: First-create-wins for keyed kinds (DO-114 offline-seed clobber)

  @Test(
    """
    DO-114: a duplicate default create for an already-live keyed id folds as a no-op — \
    a later rename is never clobbered, in any order
    """
  ) func createOnLiveKeyedIdIsNoOp() {
    // The offline-seed clobber scenario. An account's seeded Today is renamed;
    // an offline device that seeded its own default Today before ever syncing
    // pushes a second `create(Today-default)` at the *same* well-known id. That
    // duplicate must fold away, leaving the rename intact — and it must do so
    // regardless of where the duplicate lands in the total order.
    let renamed = Self.preset(1, name: "My Today", sortIndex: 0, isSeeded: true)
    let shippedDefault = Self.preset(1, name: "Today", sortIndex: 0, isSeeded: true)

    let create = Mutation.create(
      shippedDefault,
      id: Self.mutationID(1),
      timestamp: Self.t0,
      sequence: 1
    )
    let rename = Mutation.setPresetFields(
      Self.presetID(1),
      [.presetName("My Today")],
      id: Self.mutationID(2),
      timestamp: Self.t0,
      sequence: 2
    )
    let duplicateDefaultCreate = Mutation.create(
      shippedDefault,
      id: Self.mutationID(3),
      timestamp: Self.t0,
      sequence: 3
    )

    // Duplicate arrives last: the rename survives (the old unconditional upsert
    // would have clobbered it back to "Today" here).
    #expect(
      WorldState.materialize([create, rename, duplicateDefaultCreate]).presets[Self.presetID(1)]
        == renamed
    )

    // Order-independence: whatever order the log is folded in — even with the
    // duplicate create sequenced *between* the original create and the rename —
    // the result is identical, because first-create-wins and later-setFields-wins.
    let interleaved = Mutation.create(
      shippedDefault,
      id: Self.mutationID(3),
      timestamp: Self.t0,
      sequence: 2
    )
    let renameAfter = Mutation.setPresetFields(
      Self.presetID(1),
      [.presetName("My Today")],
      id: Self.mutationID(2),
      timestamp: Self.t0,
      sequence: 3
    )
    #expect(
      WorldState.materialize([create, interleaved, renameAfter]).presets[Self.presetID(1)]
        == renamed
    )
  }

  @Test("DO-114: first-create-wins extends to every keyed kind, e.g. an action")
  func createOnLiveActionIdIsNoOp() {
    // The rule is uniform across the id-keyed, non-OR-set kinds — not special-
    // cased to the two seeded kinds — so a stray duplicate create at a live
    // action id (only reachable via a client bug or a well-known id) likewise
    // keeps the live row rather than overwriting it.
    let original = Self.action(1, title: "original", createdAt: Self.t0)
    let duplicate = Self.action(1, title: "overwrite attempt", createdAt: Self.t0)
    let log: [Mutation] = [
      .create(original, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(duplicate, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    #expect(WorldState.materialize(log).actions[Self.actionID(1)]?.title == "original")
  }

  // MARK: Relationship links: blocks & relates-to (DO-51)

  @Test("BlocksLink create → delete round-trips through WorldState; no setFields exists for it")
  func blocksLinkLifecycleRoundTrip() {
    let blocker = Self.projectID(1)
    let blocked = Self.actionID(1)
    let link = Self.blocksLink(1, from: .project(blocker), to: .action(blocked), createdAt: Self.t0)
    let log: [Mutation] = [
      .create(link, id: Self.mutationID(1), timestamp: Self.t0),
      .deleteBlocksLink(link.id, id: Self.mutationID(2), timestamp: Self.t0),
    ]
    let state = WorldState.materialize([log[0]])
    #expect(state.liveBlocksLinks == [link])
    #expect(state.liveBlocksLinks.blocking(from: .project(blocker)) == [.action(blocked)])
    #expect(state.liveBlocksLinks.blockedBy(.action(blocked)) == [.project(blocker)])

    let afterDelete = WorldState.materialize(log)
    #expect(afterDelete.liveBlocksLinks.isEmpty)
    #expect(afterDelete.tombstonedBlocksLinks.contains(link.id))
  }

  @Test("A blocks-link tombstone is terminal: later re-creation is dropped")
  func blocksLinkTombstoneIsTerminal() {
    let link = Self.blocksLink(
      1,
      from: .project(Self.projectID(1)),
      to: .action(Self.actionID(1)),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .create(link, id: Self.mutationID(1), timestamp: Self.t0),
      .deleteBlocksLink(link.id, id: Self.mutationID(2), timestamp: Self.t0),
      .create(link, id: Self.mutationID(3), timestamp: Self.t0),
    ]
    let state = WorldState.materialize(log)
    #expect(state.liveBlocksLinks.isEmpty)
    #expect(state.tombstonedBlocksLinks.contains(link.id))
  }

  @Test(
    "Delete before create is terminal for a blocks link, mirroring deleteBeforeCreateIsTerminal()"
  ) func deleteBeforeCreateBlocksLinkIsTerminal() {
    // See ``deleteBeforeCreateIsTerminal()`` (Action) for the full rationale;
    // this locks the identical FU-06 contract for DO-51's BlocksLink kind.
    let link = Self.blocksLink(
      1,
      from: .project(Self.projectID(1)),
      to: .action(Self.actionID(1)),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .deleteBlocksLink(link.id, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(link, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    let state = WorldState.materialize(log)
    #expect(state.blocksLinks[link.id] == nil)
    #expect(state.tombstonedBlocksLinks.contains(link.id))
  }

  @Test(
    "BlocksLink covers every legal endpoint combination: project-project, project-action, action-project, action-action"
  ) func blocksLinkEveryLegalEndpointCombination() {
    let p1 = Self.projectID(1)
    let p2 = Self.projectID(2)
    let a1 = Self.actionID(1)
    let a2 = Self.actionID(2)
    let combinations: [(BlocksEndpoint, BlocksEndpoint)] = [
      (.project(p1), .project(p2)), (.project(p1), .action(a1)), (.action(a1), .project(p1)),
      (.action(a1), .action(a2)),
    ]
    for (index, combination) in combinations.enumerated() {
      let link = Self.blocksLink(index, from: combination.0, to: combination.1, createdAt: Self.t0)
      let state = WorldState.materialize([
        .create(link, id: Self.mutationID(index), timestamp: Self.t0)
      ])
      #expect(state.blocksLinks[link.id]?.from == combination.0)
      #expect(state.blocksLinks[link.id]?.to == combination.1)
    }
  }

  @Test("RelatesToLink create → delete round-trips through WorldState")
  func relatesToLinkLifecycleRoundTrip() {
    let area = Self.areaID(1)
    let project = Self.projectID(1)
    let link = Self.relatesToLink(1, from: .area(area), to: .project(project), createdAt: Self.t0)
    let log: [Mutation] = [
      .create(link, id: Self.mutationID(1), timestamp: Self.t0),
      .deleteRelatesToLink(link.id, id: Self.mutationID(2), timestamp: Self.t0),
    ]
    let state = WorldState.materialize([log[0]])
    #expect(state.liveRelatesToLinks == [link])

    let afterDelete = WorldState.materialize(log)
    #expect(afterDelete.liveRelatesToLinks.isEmpty)
    #expect(afterDelete.tombstonedRelatesToLinks.contains(link.id))
  }

  @Test(
    "Delete before create is terminal for a relates-to link, mirroring deleteBeforeCreateIsTerminal()"
  ) func deleteBeforeCreateRelatesToLinkIsTerminal() {
    // See ``deleteBeforeCreateIsTerminal()`` (Action) for the full rationale;
    // this locks the identical FU-06 contract for DO-51's RelatesToLink kind.
    let link = Self.relatesToLink(
      1,
      from: .area(Self.areaID(1)),
      to: .project(Self.projectID(1)),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .deleteRelatesToLink(link.id, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(link, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    let state = WorldState.materialize(log)
    #expect(state.relatesToLinks[link.id] == nil)
    #expect(state.tombstonedRelatesToLinks.contains(link.id))
  }

  @Test("createBlocksLink/createRelatesToLink are malformed against a mismatched entity kind")
  func linkMalformedOperations() {
    let blocksLink = Self.blocksLink(
      1,
      from: .project(Self.projectID(1)),
      to: .action(Self.actionID(1)),
      createdAt: Self.t0
    )
    #expect(
      MutationValidation.malformedReason(
        Mutation(
          id: Self.mutationID(1),
          entityID: blocksLink.id.rawValue,
          entityKind: .relatesToLink,
          author: .local,
          timestamp: Self.t0,
          operation: .createBlocksLink(blocksLink)
        )
      ) == .malformedOperation
    )

    let relatesToLink = Self.relatesToLink(
      1,
      from: .area(Self.areaID(1)),
      to: .project(Self.projectID(1)),
      createdAt: Self.t0
    )
    #expect(
      MutationValidation.malformedReason(
        Mutation(
          id: Self.mutationID(2),
          entityID: relatesToLink.id.rawValue,
          entityKind: .blocksLink,
          author: .local,
          timestamp: Self.t0,
          operation: .createRelatesToLink(relatesToLink)
        )
      ) == .malformedOperation
    )
  }

  @Test(
    "A delete against an unknown link is rejected; a delete against an already-tombstoned link is an idempotent no-op"
  ) func linkExistenceReasons() {
    // Unlike action/project/area/tag/energyOption (where a write to a
    // tombstoned entity is always terminal), a *second* delete of the same
    // link row is accepted as a no-op rather than rejected — the OR-set
    // "unlink from two devices" case documented on
    // ``MutationValidation/existenceReason(_:targetStatus:)``.
    #expect(
      MutationValidation.reject(
        .deleteBlocksLink(Self.blocksLinkID(1), id: Self.mutationID(1), timestamp: Self.t0),
        targetStatus: .tombstoned
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .deleteRelatesToLink(Self.relatesToLinkID(1), id: Self.mutationID(2), timestamp: Self.t0),
        targetStatus: .tombstoned
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .deleteBlocksLink(Self.blocksLinkID(2), id: Self.mutationID(3), timestamp: Self.t0),
        targetStatus: .unknown
      ) == .unknownEntity
    )
    #expect(
      MutationValidation.reject(
        .deleteRelatesToLink(Self.relatesToLinkID(2), id: Self.mutationID(4), timestamp: Self.t0),
        targetStatus: .unknown
      ) == .unknownEntity
    )
  }

  @Test(
    "A delete against an unknown tag-membership row is rejected; against an already-tombstoned row it's an idempotent no-op"
  ) func tagMembershipExistenceReasons() {
    #expect(
      MutationValidation.reject(
        .deleteTagMembership(Self.membershipID(1), id: Self.mutationID(1), timestamp: Self.t0),
        targetStatus: .tombstoned
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .deleteTagMembership(Self.membershipID(2), id: Self.mutationID(2), timestamp: Self.t0),
        targetStatus: .unknown
      ) == .unknownEntity
    )
  }

  /// The regression case ``MutationValidation/existenceReason(_:targetStatus:)``'s
  /// OR-set carve-out exists for: two devices each independently delete the
  /// *same* shared tag-membership row (the common case — no earlier
  /// concurrent double-tag). The first delete tombstones it; the second
  /// device's delete of the identical id must be accepted as a no-op, not
  /// rejected — a hard reject here would roll back that device's already-
  /// successful optimistic untag and surface a spurious "references a deleted
  /// item" error (`SyncEngine`'s `rejectionMessage`), even though the tag was
  /// in fact removed and the next pull converges to the same untagged state.
  /// Mirrors ``materializesConcurrentTagMembership()`` in
  /// ServerDatabaseTests.swift, but for the same-row (not distinct-row) case
  /// that test's own doc comment says is unexercised.
  @Test("Deleting the same tag-membership row twice (two devices, one shared row) is idempotent")
  func sameRowDoubleDeleteIsIdempotent() {
    let action = Self.actionID(1)
    let tag = Self.tagID(1)
    let shared = Self.membership(1, actionID: action, tagID: tag, createdAt: Self.t0)
    let log: [Mutation] = [
      .create(shared, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      // Device A's delete lands and tombstones the row.
      .deleteTagMembership(shared.id, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    let afterFirstDelete = WorldState.materialize(log)
    #expect(afterFirstDelete.tombstonedTagMemberships.contains(shared.id))

    // Device B's independent delete of the identical row, evaluated against
    // that already-tombstoned state, must be accepted rather than rejected.
    let secondDelete = Mutation.deleteTagMembership(
      shared.id,
      id: Self.mutationID(3),
      timestamp: Self.t0
    )
    #expect(MutationValidation.reject(secondDelete, targetStatus: .tombstoned) == nil)

    // Replaying it changes nothing: the row stays tombstoned, once.
    let reconciled = WorldState.materialize(
      log + [
        .deleteTagMembership(shared.id, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3)
      ]
    )
    #expect(reconciled.tagIDs(for: action).isEmpty)
    #expect(reconciled.tombstonedTagMemberships == [shared.id])
  }

  /// The blocksLink/relatesToLink analogue of ``sameRowDoubleDeleteIsIdempotent()``:
  /// unlinking the same relationship from two devices deletes the identical
  /// row id twice, and the second delete must be a no-op, not a rejection.
  @Test("Deleting the same blocks-link/relates-to-link row twice is idempotent")
  func sameLinkRowDoubleDeleteIsIdempotent() {
    let link = Self.blocksLink(
      1,
      from: .project(Self.projectID(1)),
      to: .action(Self.actionID(1)),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .create(link, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .deleteBlocksLink(link.id, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    #expect(WorldState.materialize(log).tombstonedBlocksLinks.contains(link.id))
    let secondDelete = Mutation.deleteBlocksLink(
      link.id,
      id: Self.mutationID(3),
      timestamp: Self.t0
    )
    #expect(MutationValidation.reject(secondDelete, targetStatus: .tombstoned) == nil)

    let relatesLink = Self.relatesToLink(
      1,
      from: .area(Self.areaID(1)),
      to: .project(Self.projectID(1)),
      createdAt: Self.t0
    )
    let relatesLog: [Mutation] = [
      .create(relatesLink, id: Self.mutationID(4), timestamp: Self.t0, sequence: 1),
      .deleteRelatesToLink(relatesLink.id, id: Self.mutationID(5), timestamp: Self.t0, sequence: 2),
    ]
    #expect(WorldState.materialize(relatesLog).tombstonedRelatesToLinks.contains(relatesLink.id))
    let secondRelatesDelete = Mutation.deleteRelatesToLink(
      relatesLink.id,
      id: Self.mutationID(6),
      timestamp: Self.t0
    )
    #expect(MutationValidation.reject(secondRelatesDelete, targetStatus: .tombstoned) == nil)
  }

  // MARK: Dangling references on delete — DO-113's decision, pinned two ways

  // DO-113 decided: `WorldState.applyDelete` (WorldState.swift) stays
  // tombstone-by-id-only *by design* — it never reaches into rows elsewhere
  // that *reference* the deleted id — and the tests directly below still pin
  // exactly that for a **bare** delete folded alone. That is not a stale
  // characterization waiting on a future fix; it's the permanent shape of the
  // fold under DO-113's chosen design (a mint-time cascade, not a fold
  // change — see `WorldState.applyDelete`'s doc comment and
  // `ReferenceCascade`'s). The *real* behavioral pin — "does the system as a
  // whole leave a dangling reference" — lives in the
  // `ReferenceCascade`/`referenceIntegrityReason` tests further below, which
  // assert the cascade-minted batch (or a rejected create) is what actually
  // holds the no-dangling-reference invariant.

  @Test(
    "A bare tag delete (no cascade batch) still leaves its memberships in place, and tagIDs(for:) keeps resolving the dead tag — WorldState.applyDelete stays tombstone-by-id-only by design (DO-113)"
  ) func danglingTagMembershipAfterBareTagDeleteIsByDesign() {
    let action = Self.actionID(1)
    let tag = Self.tag(1, name: "doomed", createdAt: Self.t0)
    let membership = Self.membership(1, actionID: action, tagID: tag.id, createdAt: Self.t0)
    let log: [Mutation] = [
      .create(tag, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(membership, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .deleteTag(tag.id, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
    ]
    let state = WorldState.materialize(log)
    // The tag is gone...
    #expect(state.tags[tag.id] == nil)
    #expect(state.tombstonedTags.contains(tag.id))
    // ...but the membership row survives untouched, and the read side still
    // resolves the action as tagged with the now-dead tag id — because this
    // log never minted the ReferenceCascade cleanup, only the bare delete.
    #expect(state.tagMemberships[membership.id] != nil)
    #expect(state.tagIDs(for: action) == [tag.id])
  }

  @Test(
    "A bare energy-option delete (no cascade batch) still leaves an action's energy reference pointing at it — by design (DO-113)"
  ) func danglingEnergyReferenceAfterBareEnergyOptionDeleteIsByDesign() {
    let option = Self.energyOption(1, name: "doomed", sortIndex: 0, createdAt: Self.t0)
    let action = Self.action(1, title: "task", createdAt: Self.t0)
    let log: [Mutation] = [
      .create(option, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(action, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .setActionFields(
        action.id,
        [.energy(option.id)],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ), .deleteEnergyOption(option.id, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]
    let state = WorldState.materialize(log)
    #expect(state.energyOptions[option.id] == nil)
    #expect(state.tombstonedEnergyOptions.contains(option.id))
    // The action's energy field still names the now-dead option.
    #expect(state.actions[action.id]?.energy == option.id)
  }

  @Test(
    "A bare project delete (no cascade batch) still leaves the blocks-link endpoint resolvable — by design (DO-113)"
  ) func danglingBlocksLinkEndpointAfterBareEntityDeleteIsByDesign() {
    let blocker = Self.project(1, title: "blocker project", createdAt: Self.t0)
    let blocked = Self.action(1, title: "blocked action", createdAt: Self.t0)
    let link = Self.blocksLink(
      1,
      from: .project(blocker.id),
      to: .action(blocked.id),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .create(blocker, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(blocked, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(link, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      // Delete the *blocker project* out from under the still-live link.
      .deleteProject(blocker.id, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]
    let state = WorldState.materialize(log)
    #expect(state.projects[blocker.id] == nil)
    #expect(state.tombstonedProjects.contains(blocker.id))
    // The link row is untouched: it's still "live" and the adjacency queries
    // still resolve it, even though one endpoint no longer exists.
    #expect(state.liveBlocksLinks == [link])
    #expect(state.liveBlocksLinks.blocking(from: .project(blocker.id)) == [.action(blocked.id)])
    #expect(state.liveBlocksLinks.blockedBy(.action(blocked.id)) == [.project(blocker.id)])
  }

  @Test(
    "A bare area delete (no cascade batch) still leaves the relates-to-link endpoint resolvable — by design (DO-113)"
  ) func danglingRelatesToLinkEndpointAfterBareEntityDeleteIsByDesign() {
    let area = Self.area(1, title: "health", createdAt: Self.t0)
    let project = Self.project(1, title: "marathon training", createdAt: Self.t0)
    let link = Self.relatesToLink(
      1,
      from: .area(area.id),
      to: .project(project.id),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .create(area, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(project, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(link, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      .deleteArea(area.id, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]
    let state = WorldState.materialize(log)
    #expect(state.areas[area.id] == nil)
    #expect(state.tombstonedAreas.contains(area.id))
    #expect(state.liveRelatesToLinks == [link])
  }

  // MARK: ReferenceCascade — the delete-side half of DO-113's decision

  @Test(
    "ReferenceCascade.mutations(deletingTag:) cleans up the live membership, leaving no dangling reference"
  ) func referenceCascadeCleansUpTagMembershipOnTagDelete() {
    let action = Self.actionID(1)
    let tag = Self.tag(1, name: "doomed", createdAt: Self.t0)
    let membership = Self.membership(1, actionID: action, tagID: tag.id, createdAt: Self.t0)
    let log: [Mutation] = [
      .create(tag, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(membership, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
    ]
    let state = WorldState.materialize(log)
    var context = Context.current
    context.uuid = incrementingUUID()
    let cascade = Context.$current.withValue(context) {
      ReferenceCascade.mutations(deletingTag: tag.id, in: state, timestamp: Self.t0)
    }
    // The membership's own tombstone precedes the tag's.
    #expect(cascade.count == 2)
    #expect(cascade.first?.entityKind == .tagMembership)
    #expect(cascade.last?.entityKind == .tag)

    let final = WorldState.materialize(log + cascade)
    #expect(final.tags[tag.id] == nil)
    #expect(final.tombstonedTagMemberships.contains(membership.id))
    #expect(final.tagIDs(for: action).isEmpty)
  }

  @Test(
    "ReferenceCascade.mutations(deletingEnergyOption:) clears every referencing action's energy field"
  ) func referenceCascadeClearsEnergyOnOptionDelete() {
    let option = Self.energyOption(1, name: "doomed", sortIndex: 0, createdAt: Self.t0)
    let action = Self.action(1, title: "task", createdAt: Self.t0)
    let log: [Mutation] = [
      .create(option, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(action, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .setActionFields(
        action.id,
        [.energy(option.id)],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
    ]
    let state = WorldState.materialize(log)
    var context = Context.current
    context.uuid = incrementingUUID()
    let cascade = Context.$current.withValue(context) {
      ReferenceCascade.mutations(deletingEnergyOption: option.id, in: state, timestamp: Self.t0)
    }
    #expect(cascade.count == 2)

    let final = WorldState.materialize(log + cascade)
    #expect(final.energyOptions[option.id] == nil)
    #expect(final.actions[action.id]?.energy == nil)
  }

  @Test(
    "ReferenceCascade.mutations(deletingAction:) tombstones its memberships and blocks/relates links"
  ) func referenceCascadeCleansUpLinksOnActionDelete() {
    let action = Self.action(1, title: "leaf", createdAt: Self.t0)
    let tag = Self.tag(1, name: "context", createdAt: Self.t0)
    let membership = Self.membership(1, actionID: action.id, tagID: tag.id, createdAt: Self.t0)
    let blockingProject = Self.project(1, title: "blocker", createdAt: Self.t0)
    let blocksLink = Self.blocksLink(
      1,
      from: .project(blockingProject.id),
      to: .action(action.id),
      createdAt: Self.t0
    )
    let relatedArea = Self.area(1, title: "related", createdAt: Self.t0)
    let relatesLink = Self.relatesToLink(
      1,
      from: .action(action.id),
      to: .area(relatedArea.id),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .create(action, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(tag, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(membership, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      .create(blockingProject, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
      .create(blocksLink, id: Self.mutationID(5), timestamp: Self.t0, sequence: 5),
      .create(relatedArea, id: Self.mutationID(6), timestamp: Self.t0, sequence: 6),
      .create(relatesLink, id: Self.mutationID(7), timestamp: Self.t0, sequence: 7),
    ]
    let state = WorldState.materialize(log)
    var context = Context.current
    context.uuid = incrementingUUID()
    let cascade = Context.$current.withValue(context) {
      ReferenceCascade.mutations(deletingAction: action.id, in: state, timestamp: Self.t0)
    }
    // membership + blocksLink + relatesLink cleanup, then the action's own delete.
    #expect(cascade.count == 4)
    #expect(cascade.last?.entityKind == .action)

    let final = WorldState.materialize(log + cascade)
    #expect(final.actions[action.id] == nil)
    #expect(final.tombstonedTagMemberships.contains(membership.id))
    #expect(final.liveBlocksLinks.isEmpty)
    #expect(final.liveRelatesToLinks.isEmpty)
  }

  @Test(
    "CascadeDelete.mutations(deleting:) splices ReferenceCascade cleanup in for the target project and every descendant"
  ) func cascadeDeleteSplicesInReferenceCleanup() {
    let project = Self.project(1, title: "container", createdAt: Self.t0)
    let child = Action(
      id: Self.actionID(1),
      title: "child",
      status: .toDo,
      parent: .project(project.id),
      createdAt: Self.t0
    )
    let tag = Self.tag(1, name: "context", createdAt: Self.t0)
    let membership = Self.membership(1, actionID: child.id, tagID: tag.id, createdAt: Self.t0)
    let outsideAction = Self.action(2, title: "outside", createdAt: Self.t0)
    let blocksLink = Self.blocksLink(
      1,
      from: .project(project.id),
      to: .action(outsideAction.id),
      createdAt: Self.t0
    )
    let log: [Mutation] = [
      .create(project, id: Self.mutationID(1), timestamp: Self.t0, sequence: 1),
      .create(child, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(tag, id: Self.mutationID(3), timestamp: Self.t0, sequence: 3),
      .create(membership, id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
      .create(outsideAction, id: Self.mutationID(5), timestamp: Self.t0, sequence: 5),
      .create(blocksLink, id: Self.mutationID(6), timestamp: Self.t0, sequence: 6),
    ]
    let state = WorldState.materialize(log)
    var context = Context.current
    context.uuid = incrementingUUID()
    let cascade = Context.$current.withValue(context) {
      CascadeDelete.mutations(deleting: .project(project.id), in: state, timestamp: Self.t0)
    }

    let final = WorldState.materialize(log + cascade)
    #expect(final.projects[project.id] == nil)
    #expect(final.actions[child.id] == nil)
    // The child's tag membership and the project's own blocks link are both
    // cleaned up as part of the same cascade — no dangling reference survives
    // a container delete either.
    #expect(final.tombstonedTagMemberships.contains(membership.id))
    #expect(final.liveBlocksLinks.isEmpty)
  }

  // MARK: referenceIntegrityReason — the create-side half of DO-113's decision

  @Test("Creating a tag membership against a tombstoned tag is rejected (DO-113/DO-18)")
  func createTagMembershipAgainstTombstonedTagIsRejected() {
    let membership = Self.membership(
      1,
      actionID: Self.actionID(1),
      tagID: Self.tagID(1),
      createdAt: Self.t0
    )
    let mutation = Mutation.create(membership, id: Self.mutationID(1), timestamp: Self.t0)
    let reason = MutationValidation.reject(
      mutation,
      targetStatus: .unknown,
      referencedStatus: { kind, id in
        kind == .tag && id == Self.tagID(1).rawValue ? .tombstoned : .live
      }
    )
    #expect(reason == .tombstonedReference)
  }

  @Test("Creating a blocks link against a tombstoned endpoint is rejected (DO-113/DO-18)")
  func createBlocksLinkAgainstTombstonedEndpointIsRejected() {
    let link = Self.blocksLink(
      1,
      from: .project(Self.projectID(1)),
      to: .action(Self.actionID(1)),
      createdAt: Self.t0
    )
    let mutation = Mutation.create(link, id: Self.mutationID(1), timestamp: Self.t0)
    let reason = MutationValidation.reject(
      mutation,
      targetStatus: .unknown,
      referencedStatus: { kind, id in
        kind == .project && id == Self.projectID(1).rawValue ? .tombstoned : .live
      }
    )
    #expect(reason == .tombstonedReference)
  }

  @Test("Creating a relates-to link against a tombstoned endpoint is rejected (DO-113/DO-18)")
  func createRelatesToLinkAgainstTombstonedEndpointIsRejected() {
    let link = Self.relatesToLink(
      1,
      from: .area(Self.areaID(1)),
      to: .project(Self.projectID(1)),
      createdAt: Self.t0
    )
    let mutation = Mutation.create(link, id: Self.mutationID(1), timestamp: Self.t0)
    let reason = MutationValidation.reject(
      mutation,
      targetStatus: .unknown,
      referencedStatus: { kind, id in
        kind == .area && id == Self.areaID(1).rawValue ? .tombstoned : .live
      }
    )
    #expect(reason == .tombstonedReference)
  }

  @Test("Writing an action's energy field to a tombstoned option is rejected (DO-113/DO-18)")
  func setEnergyFieldAgainstTombstonedOptionIsRejected() {
    let mutation = Mutation.setActionFields(
      Self.actionID(1),
      [.energy(Self.energyOptionID(1))],
      id: Self.mutationID(1),
      timestamp: Self.t0
    )
    let reason = MutationValidation.reject(
      mutation,
      targetStatus: .live,
      referencedStatus: { kind, id in
        kind == .energyOption && id == Self.energyOptionID(1).rawValue ? .tombstoned : .live
      }
    )
    #expect(reason == .tombstonedReference)
  }

  @Test(
    "referenceIntegrityReason is permissive by default and only rejects an absent reference when rejectAbsentReference is true"
  ) func referenceIntegrityReasonDefaultsPermissive() {
    let membership = Self.membership(
      1,
      actionID: Self.actionID(1),
      tagID: Self.tagID(1),
      createdAt: Self.t0
    )
    let mutation = Mutation.create(membership, id: Self.mutationID(1), timestamp: Self.t0)
    // Default closure ("everything referenced is live") and default
    // rejectAbsentReference (false): accepted either way.
    #expect(MutationValidation.referenceIntegrityReason(mutation) == nil)
    #expect(
      MutationValidation.referenceIntegrityReason(mutation, referencedStatus: { _, _ in .unknown })
        == nil
    )
    // Only the server's authoritative posture (rejectAbsentReference: true)
    // refuses a reference the store has never seen.
    #expect(
      MutationValidation.referenceIntegrityReason(
        mutation,
        referencedStatus: { _, _ in .unknown },
        rejectAbsentReference: true
      ) == .tombstonedReference
    )
  }

  // MARK: Project/Area wire round-trip & field keys (JB-273)

  @Test("Project and area ops round-trip through the shared JSON coders")
  func projectAreaEncodingRoundTrip() throws {
    let mutations: [Mutation] = [
      .create(
        Self.project(1, title: "Ship", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0
      ),
      .setProjectFields(
        Self.projectID(1),
        [
          .projectTitle("Ship it"), .projectStatus(.active),
          .projectParent(.project(Self.projectID(2))), .projectDueDate(Self.t0),
          .projectDeferDate(nil), .projectPlannedDate(Self.t0), .projectUrgencyCoefficient(2.5),
        ],
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 7
      ), .deleteProject(Self.projectID(1), id: Self.mutationID(3), timestamp: Self.t0, sequence: 8),
      .create(
        Self.area(1, title: "Life", createdAt: Self.t0),
        id: Self.mutationID(4),
        timestamp: Self.t0
      ),
      .setAreaFields(
        Self.areaID(1),
        [
          .areaTitle("Life & work"), .areaStatus(.active), .areaParent(nil),
          .areaUrgencyCoefficient(nil),
        ],
        id: Self.mutationID(5),
        timestamp: Self.t0
      ), .deleteArea(Self.areaID(1), id: Self.mutationID(6), timestamp: Self.t0, sequence: 9),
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
    #expect(FieldChange.projectUrgencyCoefficient(nil).fieldKey == "urgencyCoefficient")
    #expect(FieldChange.areaUrgencyCoefficient(nil).fieldKey == "urgencyCoefficient")
  }

  @Test("Create factories derive entity id and kind from the payload")
  func createFactoriesDeriveEnvelope() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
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
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { validationOfNewKindsBody() }
  }

  private func validationOfNewKindsBody() {
    // Well-formed against a live target.
    #expect(
      MutationValidation.reject(
        .create(Self.project(1, title: "P", createdAt: Self.t0)),
        targetStatus: .unknown
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .setProjectFields(Self.projectID(1), [.projectTitle("x")]),
        targetStatus: .live
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .create(Self.area(1, title: "A", createdAt: Self.t0)),
        targetStatus: .unknown
      ) == nil
    )

    // createProject against an .area envelope is malformed.
    let mismatchedCreate = Mutation(
      id: Self.mutationID(1),
      entityID: Self.areaID(1).rawValue,
      entityKind: .area,
      timestamp: Self.t0,
      operation: .createProject(Self.project(1, title: "P", createdAt: Self.t0))
    )
    #expect(
      MutationValidation.reject(mismatchedCreate, targetStatus: .unknown) == .malformedOperation
    )

    // A project field written against an .area envelope is malformed.
    let mismatchedFields = Mutation(
      id: Self.mutationID(2),
      entityID: Self.areaID(1).rawValue,
      entityKind: .area,
      timestamp: Self.t0,
      operation: .setFields([.projectTitle("x")])
    )
    #expect(MutationValidation.reject(mismatchedFields, targetStatus: .live) == .malformedOperation)

    // A set-fields/delete against an unknown/tombstoned project is rejected.
    #expect(
      MutationValidation.reject(
        .setProjectFields(Self.projectID(1), [.projectTitle("x")]),
        targetStatus: .unknown
      ) == .unknownEntity
    )
    #expect(
      MutationValidation.reject(.deleteArea(Self.areaID(1)), targetStatus: .tombstoned)
        == .tombstonedReference
    )
  }

  // MARK: Single-parent containment (§8.1/§8.4, JB-276)

  private static func action(
    _ n: Int,
    status: ActionStatusCategory,
    parent: ActionParent?
  ) -> Action {
    Action(id: actionID(n), title: "a\(n)", status: status, parent: parent, createdAt: t0)
  }

  @Test(
    "A Triage or terminal action may be parentless; a live non-Triage category requires a parent on create"
  ) func containmentOnCreate() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { containmentOnCreateBody() }
  }

  private func containmentOnCreateBody() {
    // Triage is the only legal parentless state — capture's default.
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .triage, parent: nil)),
        targetStatus: .unknown
      ) == nil
    )
    // A Triage action may still carry a parent (file-into-an-area-now).
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .triage, parent: .area(Self.areaID(1)))),
        targetStatus: .unknown
      ) == nil
    )
    // A parented non-Triage action is well-formed.
    #expect(
      MutationValidation.reject(
        .create(Self.action(2, status: .toDo, parent: .project(Self.projectID(1)))),
        targetStatus: .unknown
      ) == nil
    )
    // A parentless *live* non-Triage action is rejected — the parent-required
    // invariant holds while the action is in engage.
    #expect(
      MutationValidation.reject(
        .create(Self.action(3, status: .toDo, parent: nil)),
        targetStatus: .unknown
      ) == .missingParent
    )
    // But a terminal (Done/Cancelled) action may be parentless — it has left
    // engage, so the invariant does not apply (FU-01, §8.4).
    #expect(
      MutationValidation.reject(
        .create(Self.action(4, status: .done, parent: nil)),
        targetStatus: .unknown
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .create(Self.action(5, status: .cancelled, parent: nil)),
        targetStatus: .unknown
      ) == nil
    )
  }

  @Test("A set-fields batch is judged on its resulting status/parent, not field-by-field")
  func containmentOnSetFields() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { containmentOnSetFieldsBody() }
  }

  private func containmentOnSetFieldsBody() {
    let triageOrphan = ActionContainment(status: .triage, parent: nil)
    let parentedToDo = ActionContainment(status: .toDo, parent: .area(Self.areaID(1)))

    // (b) Moving a parentless Triage action to To Do without a parent is refused.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.toDo)]),
        targetStatus: .live,
        currentAction: triageOrphan
      ) == .missingParent
    )

    // The same move carrying a parent in the *same batch* is accepted — the rule
    // evaluates the post-application state, not each field alone.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.toDo), .parent(.project(Self.projectID(1)))]),
        targetStatus: .live,
        currentAction: triageOrphan
      ) == nil
    )

    // (a) Clearing the parent of a live non-Triage action is refused.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.parent(nil)]),
        targetStatus: .live,
        currentAction: parentedToDo
      ) == .missingParent
    )

    // Clearing the parent while *also* returning to Triage in the same batch is
    // fine — Triage may be parentless.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.triage), .parent(nil)]),
        targetStatus: .live,
        currentAction: parentedToDo
      ) == nil
    )

    // A write that touches neither status nor parent leaves the invariant intact.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.title("renamed")]),
        targetStatus: .live,
        currentAction: parentedToDo
      ) == nil
    )
  }

  @Test("Containment does not constrain projects, areas, or deletes")
  func containmentIgnoresNonActions() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { containmentIgnoresNonActionsBody() }
  }

  private func containmentIgnoresNonActionsBody() {
    // Projects and areas may sit at the top level (nil parent is legal).
    #expect(
      MutationValidation.reject(
        .create(Self.project(1, title: "P", createdAt: Self.t0)),
        targetStatus: .unknown
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        .create(Self.area(1, title: "A", createdAt: Self.t0)),
        targetStatus: .unknown
      ) == nil
    )
    // Deleting a parentless non-Triage action is a tombstone, not a containment
    // change — it is accepted.
    #expect(MutationValidation.reject(.deleteAction(Self.actionID(1)), targetStatus: .live) == nil)
  }

  // MARK: Containment — tombstoned parent (§8.10, FU-02)

  @Test("A non-Triage action referencing a tombstoned parent is rejected; a Triage one is not")
  func containmentRejectsTombstonedParent() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { containmentRejectsTombstonedParentBody() }
  }

  private func containmentRejectsTombstonedParentBody() {
    // Only projectID(2) is tombstoned; every other container is live.
    let tombstoned = ContainerNode.project(Self.projectID(2))
    let status: (ContainerNode) -> EntityStatus = { $0 == tombstoned ? .tombstoned : .live }

    // (a) A createAction with a non-Triage status under a tombstoned parent is
    // refused — no action may reference a deleted subtree.
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .toDo, parent: .project(Self.projectID(2)))),
        targetStatus: .unknown,
        parentStatus: status
      ) == .tombstonedReference
    )

    // (c) The same create under a *live* parent is accepted.
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .toDo, parent: .project(Self.projectID(1)))),
        targetStatus: .unknown,
        parentStatus: status
      ) == nil
    )

    // (b) A setFields promoting Triage→To Do while carrying over a tombstoned
    // parent is rejected — the resulting non-Triage state references a dead
    // container.
    let triageUnderTombstoned = ActionContainment(
      status: .triage,
      parent: .project(Self.projectID(2))
    )
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.status(.toDo)]),
        targetStatus: .live,
        currentAction: triageUnderTombstoned,
        parentStatus: status
      ) == .tombstonedReference
    )

    // (b) A setFields that reparents a live To Do action onto a tombstoned
    // parent is likewise rejected.
    let toDoUnderLive = ActionContainment(status: .toDo, parent: .project(Self.projectID(1)))
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.parent(.project(Self.projectID(2)))]),
        targetStatus: .live,
        currentAction: toDoUnderLive,
        parentStatus: status
      ) == .tombstonedReference
    )

    // (c) Reparenting onto a live parent (here an area) is accepted.
    #expect(
      MutationValidation.reject(
        .setActionFields(Self.actionID(1), [.parent(.area(Self.areaID(1)))]),
        targetStatus: .live,
        currentAction: toDoUnderLive,
        parentStatus: status
      ) == nil
    )

    // (e) A *Triage* action under a tombstoned parent still passes containment —
    // Triage's parent is optional, so a stale reference must not be over-rejected.
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .triage, parent: .project(Self.projectID(2)))),
        targetStatus: .unknown,
        parentStatus: status
      ) == nil
    )

    // (d) With no parent-status threaded, the default permissive `.live` closure
    // accepts a non-Triage action under any parent — proving source and behavior
    // compatibility with every pre-FU-02 caller/test.
    #expect(
      MutationValidation.reject(
        .create(Self.action(1, status: .toDo, parent: .project(Self.projectID(2)))),
        targetStatus: .unknown
      ) == nil
    )
    #expect(
      MutationValidation.containmentReason(
        .create(Self.action(1, status: .toDo, parent: .project(Self.projectID(2)))),
        currentAction: nil
      ) == nil
    )

    // The prefetch helper a database-backed fold uses points at exactly the
    // resulting parent node for a non-Triage result, and at nothing for a
    // Triage or parentless one — so it queries precisely what the rule consults.
    #expect(
      MutationValidation.referencedActionParent(
        .create(Self.action(1, status: .toDo, parent: .project(Self.projectID(2)))),
        currentAction: nil
      ) == .project(Self.projectID(2))
    )
    #expect(
      MutationValidation.referencedActionParent(
        .create(Self.action(1, status: .triage, parent: .project(Self.projectID(2)))),
        currentAction: nil
      ) == nil
    )
    #expect(
      MutationValidation.referencedActionParent(
        .setActionFields(Self.actionID(1), [.status(.toDo)]),
        currentAction: triageUnderTombstoned
      ) == .project(Self.projectID(2))
    )
  }

  @Test("An absent (.unknown) parent is refused only under server validation, tolerated otherwise")
  func containmentRejectsAbsentParentOnlyWhenServerAuthoritative() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      // projectID(9) was never created — the folder reports it `.unknown`.
      let absent: (ContainerNode) -> EntityStatus = { _ in .unknown }
      let create = Mutation.create(
        Self.action(1, status: .toDo, parent: .project(Self.projectID(9)))
      )

      // Server (rejectAbsentParent: true): a non-Triage action under a parent the
      // server has never seen is a dangling reference — refused, so it can never
      // be sequenced (FU-02).
      #expect(
        MutationValidation.reject(
          create,
          targetStatus: .unknown,
          parentStatus: absent,
          rejectAbsentParent: true
        ) == .tombstonedReference
      )

      // Client (default): the same absent parent is tolerated — it may simply not
      // have synced to this device yet, and its children must not be over-rejected.
      #expect(
        MutationValidation.reject(create, targetStatus: .unknown, parentStatus: absent) == nil
      )
      #expect(
        MutationValidation.containmentReason(create, currentAction: nil, parentStatus: absent)
          == nil
      )

      // A *Triage* capture under an absent parent stays accepted under server
      // validation too — Triage is exempt from the live-parent rule.
      #expect(
        MutationValidation.reject(
          .create(Self.action(1, status: .triage, parent: .project(Self.projectID(9)))),
          targetStatus: .unknown,
          parentStatus: absent,
          rejectAbsentParent: true
        ) == nil
      )
    }
  }

  @Test("A terminal (Done/Cancelled) transition is exempt from the parent-required rule (FU-01)")
  func containmentExemptsTerminalFromParentRule() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      let triageParentless = ActionContainment(status: .triage, parent: nil)

      // Completing or cancelling a bare parentless Triage capture is accepted —
      // a terminal action has left engage, so it needs no container (FU-01).
      #expect(
        MutationValidation.reject(
          .setActionFields(Self.actionID(1), [.status(.done)]),
          targetStatus: .live,
          currentAction: triageParentless
        ) == nil
      )
      #expect(
        MutationValidation.reject(
          .setActionFields(Self.actionID(1), [.status(.cancelled)]),
          targetStatus: .live,
          currentAction: triageParentless
        ) == nil
      )

      // Even carrying a tombstoned/absent parent, completing is allowed — the
      // action is leaving the system, so a stale parent edge is harmless.
      let toDoUnderTombstoned = ActionContainment(
        status: .toDo,
        parent: .project(Self.projectID(2))
      )
      #expect(
        MutationValidation.reject(
          .setActionFields(Self.actionID(1), [.status(.done)]),
          targetStatus: .live,
          currentAction: toDoUnderTombstoned,
          parentStatus: { _ in .tombstoned },
          rejectAbsentParent: true
        ) == nil
      )

      // Regression: promoting the same capture to a *non-terminal* non-Triage
      // status with no parent is still rejected — the invariant holds for live
      // actions.
      #expect(
        MutationValidation.reject(
          .setActionFields(Self.actionID(1), [.status(.toDo)]),
          targetStatus: .live,
          currentAction: triageParentless
        ) == .missingParent
      )
    }
  }

  // MARK: Containment cycle detection (§8.1/§8.10, JB-277)

  @Test("A project or area set as its own parent is rejected as a self-parent cycle")
  func selfParentIsCycle() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { selfParentIsCycleBody() }
  }

  private func selfParentIsCycleBody() {
    #expect(
      MutationValidation.reject(
        .setProjectFields(Self.projectID(1), [.projectParent(.project(Self.projectID(1)))]),
        targetStatus: .live
      ) == .cycle
    )
    #expect(
      MutationValidation.reject(
        .setAreaFields(Self.areaID(1), [.areaParent(Self.areaID(1))]),
        targetStatus: .live
      ) == .cycle
    )
    // Even with no chain to walk (the default "nothing has a parent" lookup),
    // the trivial self-parent case is still caught — it needs no lookup at all.
    #expect(
      MutationValidation.cycleReason(
        .setProjectFields(Self.projectID(2), [.projectParent(.project(Self.projectID(2)))]),
        containerParent: { _ in nil }
      ) == .cycle
    )
  }

  @Test("A deep containment chain rejects a reparent that would close the loop")
  func deepChainIsCycle() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { deepChainIsCycleBody() }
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
        .setProjectFields(projectC, [.projectParent(.project(projectA))]),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == .cycle
    )

    // Reparenting C under B (its own current grandparent, skipping a level) is
    // likewise a cycle: B -> C -> B.
    #expect(
      MutationValidation.reject(
        .setProjectFields(projectC, [.projectParent(.project(projectB))]),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == .cycle
    )
  }

  @Test(
    "A mixed project/area chain is walked correctly, and an unrelated reparent onto it is accepted"
  ) func mixedChainLegalReparentIsAccepted() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { mixedChainLegalReparentIsAcceptedBody() }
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
        .setProjectFields(unrelated, [.projectParent(.area(ar2))]),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == nil
    )

    // Re-parenting P1 itself further under Ar2 (skipping past Ar1) is likewise
    // legal — P1 is not its own ancestor either.
    #expect(
      MutationValidation.reject(
        .setProjectFields(p1, [.projectParent(.area(ar2))]),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == nil
    )
  }

  @Test("A corrupt stored cycle the mutation didn't create doesn't hang the walk")
  func alreadyCorruptStoredCycleTerminates() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { alreadyCorruptStoredCycleTerminatesBody() }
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
        .setAreaFields(Self.areaID(1), [.areaParent(x)]),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == nil
    )
  }

  @Test("A batch that writes the same field twice is rejected as malformed (FU-11)")
  func duplicateFieldWriteInBatchIsMalformed() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { duplicateFieldWriteInBatchIsMalformedBody() }
  }

  private func duplicateFieldWriteInBatchIsMalformedBody() {
    // A repeated fieldKey within one batch has no defined winner — the cycle
    // walk read the first write while the folds applied the last (FU-11) —
    // so such a batch is refused outright, in whichever order the conflicting
    // writes arrive, and regardless of whether either one would be a cycle.
    // Chain: A's parent is B, so parenting B under A would close a loop.
    let projectA = Self.projectID(1)
    let projectB = Self.projectID(2)
    let safe = Self.projectID(3)
    let parents: [ContainerNode: ContainerNode] = [.project(projectA): .project(projectB)]

    #expect(
      MutationValidation.reject(
        .setProjectFields(
          projectB,
          [.projectParent(.project(safe)), .projectParent(.project(projectA))]
        ),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == .malformedOperation
    )
    #expect(
      MutationValidation.reject(
        .setProjectFields(
          projectB,
          [.projectParent(.project(projectA)), .projectParent(.project(safe))]
        ),
        targetStatus: .live,
        containerParent: { parents[$0] }
      ) == .malformedOperation
    )

    // Same rule for areas, and for a non-containment field.
    let areaX = Self.areaID(1)
    let areaY = Self.areaID(2)
    #expect(
      MutationValidation.reject(
        .setAreaFields(areaY, [.areaParent(areaX), .areaParent(nil)]),
        targetStatus: .live
      ) == .malformedOperation
    )
    #expect(
      MutationValidation.reject(
        .setProjectFields(projectA, [.projectTitle("a"), .projectTitle("b")]),
        targetStatus: .live
      ) == .malformedOperation
    )

    // Distinct fields in one batch stay legal — including two *different*
    // per-priority coefficient keys, which deliberately do not conflict.
    #expect(
      MutationValidation.reject(
        .setProjectFields(projectA, [.projectTitle("a"), .projectDueDate(Self.t0)]),
        targetStatus: .live
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        Mutation(
          id: Self.mutationID(8),
          entityID: CoefficientConfig.entityID,
          entityKind: .coefficientConfig,
          timestamp: Self.t0,
          operation: .setFields([.coefficient(.high, 2), .coefficient(.low, 0.5)]),
          sequence: nil
        ),
        targetStatus: .live
      ) == nil
    )
    #expect(
      MutationValidation.reject(
        Mutation(
          id: Self.mutationID(9),
          entityID: CoefficientConfig.entityID,
          entityKind: .coefficientConfig,
          timestamp: Self.t0,
          operation: .setFields([.coefficient(.high, 2), .coefficient(.high, 3)]),
          sequence: nil
        ),
        targetStatus: .live
      ) == .malformedOperation
    )
  }

  // MARK: Combined containment + blocks cycle detection (DO-87, DO-50)

  /// The containment-parent map the combined cycle walk climbs, keyed by raw id.
  private static func parentByID(_ pairs: [(UUID, ContainerNode)]) -> (UUID) -> ContainerNode? {
    let map = Dictionary(uniqueKeysWithValues: pairs)
    return { map[$0] }
  }

  /// Run `body` under a deterministic id/clock so the `Mutation` builders are
  /// deterministic. The cycle pass ignores both fields.
  private func withClock(_ body: () -> Void) {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { body() }
  }

  @Test("A self-block (A blocks A) is a permanent deadlock, rejected with no lookup at all")
  func selfBlockIsCycle() {
    withClock {
      let a = Self.actionID(1)
      let link = Self.blocksLink(1, from: .action(a), to: .action(a), createdAt: Self.t0)
      #expect(MutationValidation.blocksCycleReason(.create(link)) == .cycle)
    }
  }

  @Test("A cycle through two blocks edges (A→B, B→A) is rejected")
  func twoBlocksEdgeCycleIsRejected() {
    withClock {
      let a = Self.actionID(1)
      let b = Self.actionID(2)
      let existing = Self.blocksLink(1, from: .action(a), to: .action(b), createdAt: Self.t0)
      let closing = Self.blocksLink(2, from: .action(b), to: .action(a), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(closing), liveBlocksLinks: [existing])
          == .cycle
      )
      // The reverse order is symmetric: opening the pair with the *other* edge
      // is fine on its own (no cycle yet).
      #expect(MutationValidation.blocksCycleReason(.create(existing)) == nil)
    }
  }

  @Test("Blocking your own ancestor project is a deadlock (block rolls down containment)")
  func blockOwnAncestorIsCycle() {
    withClock {
      // Action A is filed under project P; A now blocks P. P is unavailable
      // until A completes, but A — under the blocked P — is itself blocked.
      let p = Self.projectID(1)
      let a = Self.actionID(1)
      let parent = Self.parentByID([(a.rawValue, .project(p))])
      let link = Self.blocksLink(1, from: .action(a), to: .project(p), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(link), containmentParent: parent) == .cycle
      )
    }
  }

  @Test("Blocking your own descendant is the mirror deadlock, also rejected")
  func blockOwnDescendantIsCycle() {
    withClock {
      // Project P blocks action A that lives under P: A is blocked until P
      // completes, but P can't complete until its child A does.
      let p = Self.projectID(1)
      let a = Self.actionID(1)
      let parent = Self.parentByID([(a.rawValue, .project(p))])
      let link = Self.blocksLink(1, from: .project(p), to: .action(a), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(link), containmentParent: parent) == .cycle
      )
    }
  }

  @Test("A cross-edge cycle — containment A⊃B plus blocks B→A — is rejected (DO-87 canonical)")
  func crossEdgeContainmentPlusBlocksIsRejected() {
    withClock {
      // Project B is filed under project A (A contains B); B now blocks A. The
      // deadlock spans one containment edge and one blocks edge — the genuinely
      // new graph shape DO-87 exists for.
      let a = Self.projectID(1)
      let b = Self.projectID(2)
      let parent = Self.parentByID([(b.rawValue, .project(a))])
      let link = Self.blocksLink(1, from: .project(b), to: .project(a), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(link), containmentParent: parent) == .cycle
      )
    }
  }

  @Test("A containment→blocks→containment cycle is rejected (completion rolls up)")
  func containmentBlocksContainmentCycleIsRejected() {
    withClock {
      // Project P contains action D. Existing: P blocks X. Closing: X blocks D.
      // D waits on X (block); X waits on P's completion, which waits on its
      // child D (roll-up) — so D transitively waits on itself. Catching this
      // needs the blocker's subtree (P ⊇ D), not just the blocked side.
      let p = Self.projectID(1)
      let d = Self.actionID(1)
      let x = Self.actionID(2)
      let parent = Self.parentByID([(d.rawValue, .project(p))])
      let existing = Self.blocksLink(1, from: .project(p), to: .action(x), createdAt: Self.t0)
      let closing = Self.blocksLink(2, from: .action(x), to: .action(d), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(
          .create(closing),
          liveBlocksLinks: [existing],
          containmentParent: parent
        ) == .cycle
      )
    }
  }

  @Test("A blocked-by chain that closes into a descendant is rejected")
  func blockedByChainIntoDescendantIsRejected() {
    withClock {
      // Action C is filed under project A. Chain of blocks: A→B, B→C. C is
      // blocked by B, B by A; A can't complete until its descendant C does — a
      // loop A ⇒ C ⇒ B ⇒ A that only exists because C is inside A.
      let a = Self.projectID(1)
      let b = Self.actionID(2)
      let c = Self.actionID(3)
      let parent = Self.parentByID([(c.rawValue, .project(a))])
      let existing = Self.blocksLink(1, from: .project(a), to: .action(b), createdAt: Self.t0)
      let closing = Self.blocksLink(2, from: .action(b), to: .action(c), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(
          .create(closing),
          liveBlocksLinks: [existing],
          containmentParent: parent
        ) == .cycle
      )
    }
  }

  @Test("A re-parent that closes a cycle only through an existing blocks edge is rejected (DO-50)")
  func reparentThroughBlocksEdgeIsRejected() {
    withClock {
      // X blocks project P. Re-filing X *under* P closes the loop: P waits on X,
      // and X — now inside P — is blocked whenever P is. The cycle exists solely
      // because of the pre-existing blocks edge; no containment loop is present.
      let p = Self.projectID(1)
      let x = Self.actionID(1)
      let existing = Self.blocksLink(1, from: .action(x), to: .project(p), createdAt: Self.t0)
      let reparentUnderP = Mutation.setActionFields(x, [.status(.toDo), .parent(.project(p))])
      #expect(
        MutationValidation.blocksCycleReason(reparentUnderP, liveBlocksLinks: [existing]) == .cycle
      )

      // Re-parenting X somewhere unrelated instead leaves the graph acyclic.
      let elsewhere = Self.areaID(9)
      let reparentElsewhere = Mutation.setActionFields(
        x,
        [.status(.toDo), .parent(.area(elsewhere))]
      )
      #expect(
        MutationValidation.blocksCycleReason(reparentElsewhere, liveBlocksLinks: [existing]) == nil
      )
    }
  }

  @Test("Near-cycles that are not deadlocks are accepted (diamonds, shared blockers)")
  func nearCyclesAreAccepted() {
    withClock {
      let a = Self.actionID(1)
      let b = Self.actionID(2)
      let c = Self.actionID(3)
      let d = Self.actionID(4)

      // Diamond: A→B, A→C, B→D, then C→D. Two paths converge on D but nothing
      // loops back — a DAG, not a deadlock.
      let diamond = [
        Self.blocksLink(1, from: .action(a), to: .action(b), createdAt: Self.t0),
        Self.blocksLink(2, from: .action(a), to: .action(c), createdAt: Self.t0),
        Self.blocksLink(3, from: .action(b), to: .action(d), createdAt: Self.t0),
      ]
      let closeDiamond = Self.blocksLink(4, from: .action(c), to: .action(d), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(closeDiamond), liveBlocksLinks: diamond) == nil
      )

      // Shared blocker: A blocks both B and C. A fan-out is never a cycle.
      let shared = [Self.blocksLink(5, from: .action(a), to: .action(b), createdAt: Self.t0)]
      let alsoBlocked = Self.blocksLink(6, from: .action(a), to: .action(c), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(alsoBlocked), liveBlocksLinks: shared) == nil
      )

      // A brand-new, unrelated blocks edge between two top-level actions.
      let unrelated = Self.blocksLink(7, from: .action(b), to: .action(c), createdAt: Self.t0)
      #expect(MutationValidation.blocksCycleReason(.create(unrelated)) == nil)
    }
  }

  @Test("A corrupt stored blocks cycle the mutation doesn't touch isn't blamed on it")
  func unrelatedStoredBlocksCycleIsNotBlamed() {
    withClock {
      // A pre-existing 2-cycle among X and Y (should never arise, but must not
      // mislead the walk). A fresh, unrelated blocks edge between P and Q is
      // accepted — it is not itself on any cycle, and the search visits only
      // what the new link can reach.
      let x = Self.actionID(1)
      let y = Self.actionID(2)
      let stored = [
        Self.blocksLink(1, from: .action(x), to: .action(y), createdAt: Self.t0),
        Self.blocksLink(2, from: .action(y), to: .action(x), createdAt: Self.t0),
      ]
      let p = Self.actionID(3)
      let q = Self.actionID(4)
      let unrelated = Self.blocksLink(3, from: .action(p), to: .action(q), createdAt: Self.t0)
      #expect(
        MutationValidation.blocksCycleReason(.create(unrelated), liveBlocksLinks: stored) == nil
      )
    }
  }

  @Test("A non-triggering mutation never consults the blocks graph")
  func nonTriggerMutationIsIgnored() {
    withClock {
      // A plain title edit and an area re-parent can't close a blocks cycle —
      // the pass returns nil without touching the (here, cyclic) links.
      let x = Self.actionID(1)
      let y = Self.actionID(2)
      let cyclic = [
        Self.blocksLink(1, from: .action(x), to: .action(y), createdAt: Self.t0),
        Self.blocksLink(2, from: .action(y), to: .action(x), createdAt: Self.t0),
      ]
      #expect(
        MutationValidation.blocksCycleReason(
          .setActionFields(x, [.title("renamed")]),
          liveBlocksLinks: cyclic
        ) == nil
      )
      #expect(
        MutationValidation.blocksCycleReason(
          .setAreaFields(Self.areaID(1), [.areaParent(Self.areaID(2))]),
          liveBlocksLinks: cyclic
        ) == nil
      )
      #expect(
        MutationValidation.mayCloseBlocksCycle(.setActionFields(x, [.title("renamed")])) == false
      )
      #expect(
        MutationValidation.mayCloseBlocksCycle(
          .setActionFields(x, [.parent(.project(Self.projectID(1)))])
        ) == true
      )
    }
  }

  // MARK: Convert Action <-> Project (§8.4, JB-278)

  @Test("Action → project → action round-trips at the same UUID with fields mapped")
  func convertRoundTrip() {
    // The one entity, addressed as either kind by the same raw UUID.
    let sharedID = Self.actionID(1).rawValue
    let asProject = EntityID<Project>(rawValue: sharedID)

    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Home", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .create(
        Self.action(1, title: "Plan move", createdAt: Self.t0),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
      .setActionFields(
        Self.actionID(1),
        [.status(.toDo), .parent(.area(Self.areaID(1))), .dueDate(Self.t0)],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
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
          asProject,
          [.projectTitle("Move house")],
          id: Self.mutationID(5),
          timestamp: Self.t0,
          sequence: 5
        ),
        .setActionFields(
          Self.actionID(1),
          [.title("stale")],
          id: Self.mutationID(6),
          timestamp: Self.t0,
          sequence: 6
        ), .convertToAction(asProject, id: Self.mutationID(7), timestamp: Self.t0, sequence: 7),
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
    let asProject = EntityID<Project>(rawValue: Self.actionID(1).rawValue)
    let log: [Mutation] = [
      .create(
        Self.area(1, title: "Home", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ),
      .create(
        Self.action(1, title: "Plan trip", createdAt: Self.t0),
        id: Self.mutationID(2),
        timestamp: Self.t0,
        sequence: 2
      ),
      .setActionFields(
        Self.actionID(1),
        [.status(.toDo), .parent(.area(Self.areaID(1)))],
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      .convertToProject(Self.actionID(1), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
      // A second action filed under the *converted* entity, by the same UUID
      // it had while it was still an action.
      .create(
        Self.action(2, title: "Book flights", createdAt: Self.t0.addingTimeInterval(1)),
        id: Self.mutationID(5),
        timestamp: Self.t0.addingTimeInterval(1),
        sequence: 5
      ),
      .setActionFields(
        Self.actionID(2),
        [.status(.toDo), .parent(.project(asProject))],
        id: Self.mutationID(6),
        timestamp: Self.t0,
        sequence: 6
      ),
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
        id: Self.actionID(1),
        title: "a",
        status: source,
        parent: .area(Self.areaID(1)),
        createdAt: Self.t0
      )
      let project = Project(converting: action)
      #expect(project.status == expected)
      #expect(project.id.rawValue == Self.actionID(1).rawValue)
    }

    let reverse: [(ProjectStatusCategory, ActionStatusCategory)] = [
      (.active, .toDo), (.onHold, .backlog), (.done, .done), (.cancelled, .cancelled),
    ]
    for (source, expected) in reverse {
      let project = Project(
        id: Self.projectID(1),
        title: "p",
        status: source,
        parent: .area(Self.areaID(1)),
        createdAt: Self.t0
      )
      let action = Action(converting: project)
      #expect(action.status == expected)
      #expect(action.id.rawValue == Self.projectID(1).rawValue)
      #expect(action.priority == Priority.none)  // projects carry no priority to inherit
    }
  }

  @Test("A top-level project converts to a Triage action — §8.4 forbids floating actions")
  func parentlessProjectConvertsToTriage() {
    let project = Project(
      id: Self.projectID(1),
      title: "Someday",
      status: .active,
      createdAt: Self.t0
    )
    let action = Action(converting: project)
    #expect(action.status == .triage)
    #expect(action.parent == nil)
    #expect(action.title == "Someday")
  }

  @Test("Convert ops validate kind pairing and target existence") func convertValidation() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { convertValidationBody() }
  }

  private func convertValidationBody() {
    // Well-formed against a live source entity.
    #expect(
      MutationValidation.reject(.convertToProject(Self.actionID(1)), targetStatus: .live) == nil
    )
    #expect(
      MutationValidation.reject(.convertToAction(Self.projectID(1)), targetStatus: .live) == nil
    )

    // The envelope must name the *source* kind: a convert-to-project against
    // anything but an action is malformed, and vice versa.
    let projectToProject = Mutation(
      id: Self.mutationID(1),
      entityID: Self.projectID(1).rawValue,
      entityKind: .project,
      timestamp: Self.t0,
      operation: .convertToProject
    )
    #expect(MutationValidation.reject(projectToProject, targetStatus: .live) == .malformedOperation)
    let actionToAction = Mutation(
      id: Self.mutationID(2),
      entityID: Self.actionID(1).rawValue,
      entityKind: .action,
      timestamp: Self.t0,
      operation: .convertToAction
    )
    #expect(MutationValidation.reject(actionToAction, targetStatus: .live) == .malformedOperation)

    // A convert needs a live source: unknown and tombstoned targets are
    // refused, so a stale convert of a vacated kind is rejected — never
    // silently misapplied.
    #expect(
      MutationValidation.reject(.convertToProject(Self.actionID(1)), targetStatus: .unknown)
        == .unknownEntity
    )
    #expect(
      MutationValidation.reject(.convertToAction(Self.projectID(1)), targetStatus: .tombstoned)
        == .tombstonedReference
    )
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
    let doomedProject = EntityID<Project>(rawValue: Self.actionID(1).rawValue)
    let log: [Mutation] = [
      .create(
        Project(id: doomedProject, title: "old life", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ), .deleteProject(doomedProject, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(
        Self.action(1, title: "still an action", createdAt: Self.t0),
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      .convertToProject(Self.actionID(1), id: Self.mutationID(4), timestamp: Self.t0, sequence: 4),
    ]

    let state = WorldState.materialize(log)
    #expect(state.actions[Self.actionID(1)]?.title == "still an action")
    #expect(state.projects[doomedProject] == nil)
    #expect(state.tombstonedProjects.contains(doomedProject))
  }

  // MARK: FU-03 — convert cycle + orphan hardening

  @Test("A convertToProject that re-materializes an inherited parent cycle is rejected")
  func convertToProjectClosesInheritedCycle() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) { convertToProjectClosesInheritedCycleBody() }
  }

  private func convertToProjectClosesInheritedCycleBody() {
    // The one entity A, addressed as either kind by the same raw UUID, plus a
    // separate project B.
    let sharedID = Self.actionID(1).rawValue
    let aAsAction = EntityID<Action>(rawValue: sharedID)
    let aAsProject = EntityID<Project>(rawValue: sharedID)
    let b = Self.projectID(2)

    // The full task sequence: create project A; convert A to an action; create
    // project B filed under A's (now dangling) project id; file A under B; then
    // try to convert A back to a project. B -> A already, and A would inherit
    // -> B, closing the loop. (The convertToAction step is placed *before* B
    // exists so it isn't refused for orphaning B — see the orphan test below.)
    let log: [Mutation] = [
      .create(
        Project(id: aAsProject, title: "A", createdAt: Self.t0),
        id: Self.mutationID(1),
        timestamp: Self.t0,
        sequence: 1
      ), .convertToAction(aAsProject, id: Self.mutationID(2), timestamp: Self.t0, sequence: 2),
      .create(
        Project(id: b, title: "B", parent: .project(aAsProject), createdAt: Self.t0),
        id: Self.mutationID(3),
        timestamp: Self.t0,
        sequence: 3
      ),
      .setActionFields(
        aAsAction,
        [.status(.toDo), .parent(.project(b))],
        id: Self.mutationID(4),
        timestamp: Self.t0,
        sequence: 4
      ),
    ]
    let state = WorldState.materialize(log)
    let currentAction = state.actions[aAsAction].map {
      ActionContainment(status: $0.status, parent: $0.parent)
    }
    #expect(currentAction?.parent == .project(b))

    let convert = Mutation.convertToProject(
      aAsAction,
      id: Self.mutationID(5),
      timestamp: Self.t0,
      sequence: 5
    )
    #expect(
      MutationValidation.reject(
        convert,
        targetStatus: .live,
        currentAction: currentAction,
        containerParent: { node in
          switch node {
          case .project(let id): return state.projects[id]?.parent.map(ContainerNode.init)
          case .area(let id): return state.areas[id]?.parent.map(ContainerNode.area)
          }
        }
      ) == .cycle
    )
  }

  @Test("cycleReason walks a convertToProject's inherited parent edge")
  func cycleReasonInspectsConvertInheritedParent() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      let sharedID = Self.actionID(1).rawValue
      let aAsAction = EntityID<Action>(rawValue: sharedID)
      let aAsProject = EntityID<Project>(rawValue: sharedID)
      let b = Self.projectID(2)
      let inheritedParent = ActionContainment(status: .toDo, parent: .project(b))

      // With B -> A stored, converting A (inheriting -> B) closes A -> B -> A.
      let cyclic: [ContainerNode: ContainerNode] = [.project(b): .project(aAsProject)]
      #expect(
        MutationValidation.cycleReason(
          .convertToProject(aAsAction),
          currentAction: inheritedParent,
          containerParent: { cyclic[$0] }
        ) == .cycle
      )

      // With B top-level, the inherited chain is acyclic — no cycle.
      #expect(
        MutationValidation.cycleReason(
          .convertToProject(aAsAction),
          currentAction: inheritedParent,
          containerParent: { _ in nil }
        ) == nil
      )

      // A convertToProject of a top-level (parentless) action inherits no edge
      // to walk, so it is never a cycle.
      #expect(
        MutationValidation.cycleReason(
          .convertToProject(aAsAction),
          currentAction: ActionContainment(status: .triage, parent: nil),
          containerParent: { _ in nil }
        ) == nil
      )
    }
  }

  @Test("A convertToAction that would orphan live children is rejected")
  func convertToActionOrphansChildren() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      let p = Self.projectID(1)

      // reject: with a child under P, the convert is refused; childless, it passes.
      #expect(
        MutationValidation.reject(
          .convertToAction(p),
          targetStatus: .live,
          hasLiveChildren: { $0 == .project(p) }
        ) == .wouldOrphanChildren
      )
      #expect(
        MutationValidation.reject(
          .convertToAction(p),
          targetStatus: .live,
          hasLiveChildren: { _ in false }
        ) == nil
      )

      // orphanReason directly.
      #expect(
        MutationValidation.orphanReason(.convertToAction(p), hasLiveChildren: { $0 == .project(p) })
          == .wouldOrphanChildren
      )
      #expect(
        MutationValidation.orphanReason(.convertToAction(p), hasLiveChildren: { _ in false }) == nil
      )

      // A convertToProject (its result is a leaf) never triggers the orphan pass.
      #expect(
        MutationValidation.orphanReason(
          .convertToProject(Self.actionID(1)),
          hasLiveChildren: { _ in true }
        ) == nil
      )
    }
  }

  @Test("The Gap 1/Gap 2 convert sequences reject against a materialized reference fold")
  func convertGapsRejectAgainstReferenceFold() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      // Gap 2: create project P, create project C under P — convertToAction P
      // would orphan C.
      let p = Self.projectID(1)
      let c = Self.projectID(2)
      let gap2Log: [Mutation] = [
        .create(
          Project(id: p, title: "P", createdAt: Self.t0),
          id: Self.mutationID(1),
          timestamp: Self.t0,
          sequence: 1
        ),
        .create(
          Project(id: c, title: "C", parent: .project(p), createdAt: Self.t0),
          id: Self.mutationID(2),
          timestamp: Self.t0,
          sequence: 2
        ),
      ]
      let state = WorldState.materialize(gap2Log)
      #expect(
        MutationValidation.reject(
          .convertToAction(p),
          targetStatus: .live,
          hasLiveChildren: { node in
            if case .project(let id) = node {
              return state.actions.values.contains { $0.parent == .project(id) }
                || state.projects.values.contains { $0.parent == .project(id) }
            }
            return false
          }
        ) == .wouldOrphanChildren
      )
    }
  }

  // MARK: FU-08 — kind occupancy at a shared id

  @Test(
    "relevantForeignKinds names the destination kind for a convert and the other two kinds for a create"
  ) func relevantForeignKindsPerOp() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      #expect(
        MutationValidation.relevantForeignKinds(.convertToProject(Self.actionID(1))) == [.project]
      )
      #expect(
        MutationValidation.relevantForeignKinds(.convertToAction(Self.projectID(1))) == [.action]
      )
      #expect(
        MutationValidation.relevantForeignKinds(
          .create(Self.action(1, title: "A", createdAt: Self.t0))
        ) == [.project, .area]
      )
      #expect(
        MutationValidation.relevantForeignKinds(
          .create(Self.project(1, title: "P", createdAt: Self.t0))
        ) == [.action, .area]
      )
      #expect(
        MutationValidation.relevantForeignKinds(
          .create(Self.area(1, title: "Ar", createdAt: Self.t0))
        ) == [.action, .project]
      )
      #expect(MutationValidation.relevantForeignKinds(.deleteAction(Self.actionID(1))) == [])
      #expect(
        MutationValidation.relevantForeignKinds(.setActionFields(Self.actionID(1), [.title("x")]))
          == []
      )
    }
  }

  @Test(
    "A convert into a live destination kind is rejected with kindConflict, not silently sequenced"
  ) func convertIntoLiveDestinationIsKindConflict() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      #expect(
        MutationValidation.reject(
          .convertToProject(Self.actionID(1)),
          targetStatus: .live,
          foreignStatus: { $0 == .project ? .live : .unknown }
        ) == .kindConflict
      )
      #expect(
        MutationValidation.reject(
          .convertToAction(Self.projectID(1)),
          targetStatus: .live,
          foreignStatus: { $0 == .action ? .live : .unknown }
        ) == .kindConflict
      )
    }
  }

  @Test("A convert into a tombstoned destination kind is rejected with tombstonedReference")
  func convertIntoTombstonedDestinationIsRejectedAtValidation() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      #expect(
        MutationValidation.reject(
          .convertToProject(Self.actionID(1)),
          targetStatus: .live,
          foreignStatus: { $0 == .project ? .tombstoned : .unknown }
        ) == .tombstonedReference
      )
      #expect(
        MutationValidation.reject(
          .convertToAction(Self.projectID(1)),
          targetStatus: .live,
          foreignStatus: { $0 == .action ? .tombstoned : .unknown }
        ) == .tombstonedReference
      )
    }
  }

  @Test("A convert into an unknown destination kind is unaffected")
  func convertIntoUnknownDestinationIsUnaffected() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      #expect(
        MutationValidation.reject(
          .convertToProject(Self.actionID(1)),
          targetStatus: .live,
          foreignStatus: { _ in .unknown }
        ) == nil
      )
    }
  }

  @Test("A create at an id a foreign kind already holds live is rejected with kindConflict")
  func createAtLiveForeignKindIsKindConflict() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      let createProject = Mutation.create(Self.project(1, title: "P", createdAt: Self.t0))
      #expect(
        MutationValidation.reject(
          createProject,
          targetStatus: .unknown,
          foreignStatus: { $0 == .action ? .live : .unknown }
        ) == .kindConflict
      )

      let createAction = Mutation.create(Self.action(1, title: "A", createdAt: Self.t0))
      #expect(
        MutationValidation.reject(
          createAction,
          targetStatus: .unknown,
          foreignStatus: { $0 == .project ? .live : .unknown }
        ) == .kindConflict
      )

      let createArea = Mutation.create(Self.area(1, title: "Ar", createdAt: Self.t0))
      #expect(
        MutationValidation.reject(
          createArea,
          targetStatus: .unknown,
          foreignStatus: { $0 == .project ? .live : .unknown }
        ) == .kindConflict
      )
    }
  }

  @Test("A create at an id only a tombstoned or unknown foreign kind holds is unaffected")
  func createAtTombstonedOrUnknownForeignKindIsUnaffected() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      let createProject = Mutation.create(Self.project(1, title: "P", createdAt: Self.t0))
      #expect(
        MutationValidation.reject(
          createProject,
          targetStatus: .unknown,
          foreignStatus: { $0 == .action ? .tombstoned : .unknown }
        ) == nil
      )
      #expect(
        MutationValidation.reject(
          createProject,
          targetStatus: .unknown,
          foreignStatus: { _ in .unknown }
        ) == nil
      )
    }
  }

  @Test("Omitting foreignStatus preserves today's permissive (pre-FU-08) behavior")
  func foreignStatusDefaultsToPermissive() {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Self.t0 }
    Context.$current.withValue(context) {
      // A convert into a destination that would in fact be occupied still
      // passes when the caller hasn't threaded a real cross-kind lookup
      // through — matching every existing call site's expectation.
      #expect(
        MutationValidation.reject(.convertToProject(Self.actionID(1)), targetStatus: .live) == nil
      )
      let createProject = Mutation.create(Self.project(1, title: "P", createdAt: Self.t0))
      #expect(MutationValidation.reject(createProject, targetStatus: .unknown) == nil)
    }
  }

  // MARK: DO-28 ActionParent(_:ContainerNode) — the inverse of ContainerNode(_:ActionParent)

  @Test("ActionParent(_:ContainerNode) maps each case through unchanged")
  func actionParentFromContainerNodeMapsCasewise() {
    #expect(ActionParent(ContainerNode.project(Self.projectID(1))) == .project(Self.projectID(1)))
    #expect(ActionParent(ContainerNode.area(Self.areaID(1))) == .area(Self.areaID(1)))
  }

  @Test("ContainerNode(_:) and ActionParent(_:) round-trip for both container kinds")
  func containerNodeActionParentRoundTrips() {
    let project = ContainerNode.project(Self.projectID(2))
    let area = ContainerNode.area(Self.areaID(2))

    #expect(ContainerNode(ActionParent(project)) == project)
    #expect(ContainerNode(ActionParent(area)) == area)
  }

  // MARK: - WorldState.liveDescendants (DO-39/DO-19 shared walk)

  @Test(
    "liveDescendants(of:) walks a project's actions and sub-projects, recursively, regardless of their own status"
  ) func liveDescendantsWalksProjectSubtree() {
    // P1 -> [action A1 (toDo), sub-project P2 (cancelled) -> [action A2 (toDo)]]
    let a1 = Self.action(1, title: "A1", createdAt: Self.t0)
    var a1Filed = a1
    a1Filed.status = .toDo
    a1Filed.parent = .project(Self.projectID(1))

    var p2 = Self.project(2, title: "P2", createdAt: Self.t0)
    p2.status = .cancelled
    p2.parent = .project(Self.projectID(1))

    var a2 = Self.action(2, title: "A2", createdAt: Self.t0)
    a2.status = .toDo
    a2.parent = .project(Self.projectID(2))

    var state = WorldState()
    state.actions = [a1Filed.id: a1Filed, a2.id: a2]
    state.projects = [
      Self.projectID(1): Self.project(1, title: "P1", createdAt: Self.t0), p2.id: p2,
    ]

    let descendants = state.liveDescendants(of: .project(Self.projectID(1)))
    #expect(descendants.count == 3)
    #expect(descendants.contains(.action(a1Filed.id, .toDo)))
    #expect(descendants.contains(.project(p2.id, .cancelled)))
    #expect(descendants.contains(.action(a2.id, .toDo)))
  }

  @Test(
    "liveDescendants(of:) walks an area's direct actions/projects and nested sub-areas, recursively"
  ) func liveDescendantsWalksAreaSubtree() {
    // Area1 -> [action A1 (direct), project P1 -> [action A2], sub-area Area2 -> [action A3]]
    var a1 = Self.action(1, title: "A1", createdAt: Self.t0)
    a1.status = .toDo
    a1.parent = .area(Self.areaID(1))

    var p1 = Self.project(1, title: "P1", createdAt: Self.t0)
    p1.status = .active
    p1.parent = .area(Self.areaID(1))

    var a2 = Self.action(2, title: "A2", createdAt: Self.t0)
    a2.status = .backlog
    a2.parent = .project(Self.projectID(1))

    var area2 = Self.area(2, title: "Area2", createdAt: Self.t0)
    area2.status = .active
    area2.parent = Self.areaID(1)

    var a3 = Self.action(3, title: "A3", createdAt: Self.t0)
    a3.status = .triage
    a3.parent = .area(Self.areaID(2))

    var state = WorldState()
    state.actions = [a1.id: a1, a2.id: a2, a3.id: a3]
    state.projects = [p1.id: p1]
    state.areas = [
      Self.areaID(1): Self.area(1, title: "Area1", createdAt: Self.t0), area2.id: area2,
    ]

    let descendants = state.liveDescendants(of: .area(Self.areaID(1)))
    #expect(descendants.count == 5)
    #expect(descendants.contains(.action(a1.id, .toDo)))
    #expect(descendants.contains(.project(p1.id, .active)))
    #expect(descendants.contains(.action(a2.id, .backlog)))
    #expect(descendants.contains(.area(area2.id, .active)))
    #expect(descendants.contains(.action(a3.id, .triage)))
  }

  @Test("liveDescendants(of:) terminates on a corrupt stored containment cycle rather than looping")
  func liveDescendantsGuardsAgainstCorruptCycle() {
    // A stored cycle should never arise (the cycle pass prevents it), but the
    // walk must not hang if one somehow does: the `visited` guard stops the
    // walk the second time it would revisit a node (here, re-entering P1),
    // so P2's own entry (found while descending from P1) still legitimately
    // appears once before the guard trips.
    var p1 = Self.project(1, title: "P1", createdAt: Self.t0)
    p1.parent = .project(Self.projectID(2))
    var p2 = Self.project(2, title: "P2", createdAt: Self.t0)
    p2.parent = .project(Self.projectID(1))

    var state = WorldState()
    state.projects = [p1.id: p1, p2.id: p2]

    let descendants = state.liveDescendants(of: .project(Self.projectID(1)))
    #expect(descendants == [.project(p2.id, p2.status), .project(p1.id, p1.status)])
  }

  // MARK: - Terminal-requires-descendants-resolved (PRD §8.4, DO-39)

  @Test(
    "terminalTransitionNode(_:) names the node only for a setFields write that enters a terminal category"
  ) func terminalTransitionNodeNamesOnlyTerminalEntries() {
    let toDone = Mutation.setProjectFields(
      Self.projectID(1),
      [.projectStatus(.done)],
      id: Self.mutationID(1),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(toDone) == .project(Self.projectID(1)))

    let toCancelled = Mutation.setProjectFields(
      Self.projectID(1),
      [.projectStatus(.cancelled)],
      id: Self.mutationID(2),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(toCancelled) == .project(Self.projectID(1)))

    let toActive = Mutation.setProjectFields(
      Self.projectID(1),
      [.projectStatus(.active)],
      id: Self.mutationID(3),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(toActive) == nil)

    let toRetired = Mutation.setAreaFields(
      Self.areaID(1),
      [.areaStatus(.retired)],
      id: Self.mutationID(4),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(toRetired) == .area(Self.areaID(1)))

    let toOnHold = Mutation.setAreaFields(
      Self.areaID(1),
      [.areaStatus(.onHold)],
      id: Self.mutationID(5),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(toOnHold) == nil)

    // An action is a leaf — never a node this check applies to, even
    // completing/cancelling it.
    let actionDone = Mutation.setActionFields(
      Self.actionID(1),
      [.status(.done)],
      id: Self.mutationID(6),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(actionDone) == nil)

    // A create carries no descendants to resolve (nothing could reference an
    // id that didn't exist before this mutation).
    let create = Mutation.create(
      Self.project(1, title: "P", createdAt: Self.t0),
      id: Self.mutationID(7),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(create) == nil)

    // A title write on the same batch's kind doesn't trigger it either.
    let titleOnly = Mutation.setProjectFields(
      Self.projectID(1),
      [.projectTitle("Renamed")],
      id: Self.mutationID(8),
      timestamp: Self.t0
    )
    #expect(MutationValidation.terminalTransitionNode(titleOnly) == nil)
  }

  @Test(
    "terminalDescendantsReason rejects a project's terminal transition while a non-terminal descendant lives, and accepts once resolved"
  ) func terminalDescendantsReasonGatesProjectTransition() {
    let toDone = Mutation.setProjectFields(
      Self.projectID(1),
      [.projectStatus(.done)],
      id: Self.mutationID(1),
      timestamp: Self.t0
    )

    #expect(
      MutationValidation.terminalDescendantsReason(toDone, hasNonTerminalDescendant: { _ in true })
        == .terminalRequiresResolvedDescendants
    )
    #expect(
      MutationValidation.terminalDescendantsReason(toDone, hasNonTerminalDescendant: { _ in false })
        == nil
    )
    // Permissive default when the caller hasn't threaded a real descendant walk.
    #expect(MutationValidation.terminalDescendantsReason(toDone) == nil)
  }

  @Test("terminalDescendantsReason rejects an area's Retire while a non-terminal descendant lives")
  func terminalDescendantsReasonGatesAreaTransition() {
    let toRetired = Mutation.setAreaFields(
      Self.areaID(1),
      [.areaStatus(.retired)],
      id: Self.mutationID(1),
      timestamp: Self.t0
    )
    #expect(
      MutationValidation.terminalDescendantsReason(
        toRetired,
        hasNonTerminalDescendant: { $0 == .area(Self.areaID(1)) }
      ) == .terminalRequiresResolvedDescendants
    )
  }

  @Test("reject(_:) wires the terminal-descendants pass in") func rejectAppliesTerminalDescendants()
  {
    let toDone = Mutation.setProjectFields(
      Self.projectID(1),
      [.projectStatus(.done)],
      id: Self.mutationID(1),
      timestamp: Self.t0
    )
    #expect(
      MutationValidation.reject(
        toDone,
        targetStatus: .live,
        hasNonTerminalDescendant: { _ in true }
      ) == .terminalRequiresResolvedDescendants
    )
    #expect(
      MutationValidation.reject(
        toDone,
        targetStatus: .live,
        hasNonTerminalDescendant: { _ in false }
      ) == nil
    )
  }

  // MARK: - CascadeDelete (PRD §8.10, DO-19)

  @Test(
    "CascadeDelete.mutations mints one delete per live descendant, regardless of its own status, plus the target last"
  ) func cascadeDeleteMintsPerChildTombstones() {
    var a1 = Self.action(1, title: "A1", createdAt: Self.t0)
    a1.status = .toDo
    a1.parent = .project(Self.projectID(1))

    var p2 = Self.project(2, title: "P2", createdAt: Self.t0)
    p2.status = .done  // already terminal — still cascades.
    p2.parent = .project(Self.projectID(1))

    var state = WorldState()
    state.actions = [a1.id: a1]
    state.projects = [
      Self.projectID(1): Self.project(1, title: "P1", createdAt: Self.t0), p2.id: p2,
    ]

    var context = Context.current
    context.uuid = incrementingUUID()
    let mutations = Context.$current.withValue(context) {
      CascadeDelete.mutations(deleting: .project(Self.projectID(1)), in: state, timestamp: Self.t0)
    }

    #expect(mutations.count == 3)
    #expect(mutations.allSatisfy { if case .delete = $0.operation { true } else { false } })
    // Descendants first, target last.
    let targetedIDs = mutations.map(\.entityID)
    #expect(Set(targetedIDs[0..<2]) == [a1.id.rawValue, p2.id.rawValue])
    #expect(targetedIDs.last == Self.projectID(1).rawValue)
  }

  @Test("CascadeDelete.mutations on a childless container mints exactly its own delete")
  func cascadeDeleteChildlessIsJustTheTarget() {
    let state = WorldState(areas: [Self.areaID(1): Self.area(1, title: "A", createdAt: Self.t0)])
    var context = Context.current
    context.uuid = incrementingUUID()
    let mutations = Context.$current.withValue(context) {
      CascadeDelete.mutations(deleting: .area(Self.areaID(1)), in: state, timestamp: Self.t0)
    }
    #expect(mutations.count == 1)
    #expect(mutations[0].entityID == Self.areaID(1).rawValue)
    #expect(mutations[0].entityKind == .area)
  }

  // MARK: - CascadeResolution ("Cancel remaining N", PRD §8.4, DO-39)

  @Test(
    "CascadeResolution.resolveRemainingMutations cancels every live non-terminal descendant and leaves already-terminal ones alone"
  ) func cascadeResolutionCancelsOnlyNonTerminalDescendants() {
    var a1 = Self.action(1, title: "A1", createdAt: Self.t0)
    a1.status = .toDo
    a1.parent = .project(Self.projectID(1))

    var a2 = Self.action(2, title: "A2 already done", createdAt: Self.t0)
    a2.status = .done
    a2.parent = .project(Self.projectID(1))

    var p2 = Self.project(2, title: "P2", createdAt: Self.t0)
    p2.status = .active
    p2.parent = .project(Self.projectID(1))

    var state = WorldState()
    state.actions = [a1.id: a1, a2.id: a2]
    state.projects = [
      Self.projectID(1): Self.project(1, title: "P1", createdAt: Self.t0), p2.id: p2,
    ]

    var context = Context.current
    context.uuid = incrementingUUID()
    let mutations = Context.$current.withValue(context) {
      CascadeResolution.resolveRemainingMutations(
        for: .project(Self.projectID(1)),
        in: state,
        timestamp: Self.t0
      )
    }

    #expect(mutations.count == 2)
    let byEntity = Dictionary(uniqueKeysWithValues: mutations.map { ($0.entityID, $0.operation) })
    #expect(byEntity[a1.id.rawValue] == .setFields([.status(.cancelled)]))
    #expect(byEntity[p2.id.rawValue] == .setFields([.projectStatus(.cancelled)]))
    #expect(byEntity[a2.id.rawValue] == nil)
  }

  @Test("CascadeResolution.resolveRemainingMutations retires (not cancels) a non-terminal sub-area")
  func cascadeResolutionRetiresSubAreas() {
    var area2 = Self.area(2, title: "Area2", createdAt: Self.t0)
    area2.status = .active
    area2.parent = Self.areaID(1)

    var state = WorldState()
    state.areas = [
      Self.areaID(1): Self.area(1, title: "Area1", createdAt: Self.t0), area2.id: area2,
    ]

    var context = Context.current
    context.uuid = incrementingUUID()
    let mutations = Context.$current.withValue(context) {
      CascadeResolution.resolveRemainingMutations(
        for: .area(Self.areaID(1)),
        in: state,
        timestamp: Self.t0
      )
    }
    #expect(mutations.count == 1)
    #expect(mutations[0].operation == .setFields([.areaStatus(.retired)]))
  }

  @Test("Notes decode from old snapshots, round-trip, update, and clear")
  func notesCompatibilityAndFold() throws {
    let action = Action(
      id: Self.actionID(1),
      title: "Action",
      notes: "action notes",
      createdAt: Self.t0
    )
    let project = Project(
      id: Self.projectID(1),
      title: "Project",
      notes: "project notes",
      createdAt: Self.t0
    )
    let area = Area(id: Self.areaID(1), title: "Area", notes: "area notes", createdAt: Self.t0)

    func removingNotes<T: Encodable>(_ value: T) throws -> Data {
      var object = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder.whatDo.encode(value)) as? [String: Any]
      )
      object.removeValue(forKey: "notes")
      return try JSONSerialization.data(withJSONObject: object)
    }
    #expect(try JSONDecoder.whatDo.decode(Action.self, from: removingNotes(action)).notes == nil)
    #expect(try JSONDecoder.whatDo.decode(Project.self, from: removingNotes(project)).notes == nil)
    #expect(try JSONDecoder.whatDo.decode(Area.self, from: removingNotes(area)).notes == nil)

    let mutations = [
      Mutation.create(action), .setActionFields(action.id, [.notes("updated")]),
      .setActionFields(action.id, [.notes(nil)]), Mutation.create(project),
      .setProjectFields(project.id, [.projectNotes(nil)]), Mutation.create(area),
      .setAreaFields(area.id, [.areaNotes("updated area")]),
    ]
    var decoded = try JSONDecoder.whatDo.decode(
      [Mutation].self,
      from: JSONEncoder.whatDo.encode(mutations)
    )
    for index in decoded.indices { decoded[index].sequence = index + 1 }
    let state = WorldState.materialize(decoded)
    #expect(state.actions[action.id]?.notes == nil)
    #expect(state.projects[project.id]?.notes == nil)
    #expect(state.areas[area.id]?.notes == "updated area")
    #expect(FieldChange.notes(nil).fieldKey == "notes")
    #expect(FieldChange.projectNotes(nil).fieldKey == "notes")
    #expect(FieldChange.areaNotes(nil).fieldKey == "notes")
  }

}
