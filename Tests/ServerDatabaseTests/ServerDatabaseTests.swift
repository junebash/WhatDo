import Foundation
import Logging
import SharedModels
import SharedMutations
import SharedUtilities
import TestSupport
import Testing
import ViewSpec

@testable import ServerDatabase

@Suite("ServerDatabase") struct ServerDatabaseTests {
  // MARK: Configuration parsing

  @Test("Parses a full postgres:// URL into a client configuration") func parsesURL() throws {
    let config = try PostgresDatabase.configuration(
      from: "postgres://user:secret@db.example.com:6543/whatdo"
    )
    #expect(config.host == "db.example.com")
    #expect(config.port == 6543)
  }

  @Test("Rejects a URL without a host") func rejectsBadURL() {
    #expect(throws: PostgresDatabaseError.self) {
      _ = try PostgresDatabase.configuration(from: "not-a-url")
    }
  }

  // MARK: In-memory store — append & ordering

  @Test("append assigns a monotonic server sequence") func appendAssignsSequence() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let first = try await store.append(.create(Self.action(title: "one")))
      let second = try await store.append(.create(Self.action(title: "two")))
      #expect(first.sequence == 1)
      #expect(second.sequence == 2)
    }
  }

  @Test("re-appending the same mutation id is idempotent") func appendIsIdempotent() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let mutation = Mutation.create(Self.action(title: "one"))
      let first = try await store.append(mutation)
      let again = try await store.append(mutation)
      #expect(first == again)
      let all = try await store.mutations(since: .initial)
      #expect(all.count == 1)
    }
  }

  @Test("mutations(since:) returns only entries after the cursor, in order") func readsSinceCursor()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      _ = try await store.append(.create(Self.action(title: "one")))
      let second = try await store.append(.create(Self.action(title: "two")))
      let third = try await store.append(.create(Self.action(title: "three")))

      let tail = try await store.mutations(since: PullCursor(lastSequence: second.sequence))
      #expect(tail.map(\.sequence) == [third.sequence])
    }
  }

  @Test(
    "mutations(since:) with an explicit zero cursor matches the initial/nil-cursor page, mirroring Postgres's ?? 0 sentinel"
  ) func readsSinceZeroCursorMatchesInitial() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      _ = try await store.append(.create(Self.action(title: "one")))
      _ = try await store.append(.create(Self.action(title: "two")))

      let sinceInitial = try await store.mutations(since: .initial)
      let sinceZero = try await store.mutations(since: PullCursor(lastSequence: 0))
      #expect(sinceZero == sinceInitial)
      #expect(sinceZero.count == 2)
    }
  }

  // MARK: In-memory store — materialization

  @Test("materialized state reflects create, set-fields, and tombstone") func materializes()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.action(title: "keep")
      let doomed = Self.action(title: "kill")

      _ = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(.setActionFields(live.id, [.title("kept"), .priority(.high)]))
      _ = try await store.append(.deleteAction(doomed.id))

      let actions = try await store.materializedActions()
      #expect(actions.count == 1)
      #expect(actions.first?.title == "kept")
      #expect(actions.first?.priority == .high)

      let fetched = try await store.materializedAction(id: live.id)
      #expect(fetched?.title == "kept")
      #expect(try await store.materializedAction(id: doomed.id) == nil)
    }
  }

  /// The scalar analogue of ``materializes()`` for DO-83: `timeAvailable` push,
  /// order, and materialize through the in-memory store exactly like every
  /// other action field.
  @Test("materialized state reflects a timeAvailable set-fields write")
  func materializesTimeAvailable() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "estimate me")
      _ = try await store.append(.create(action))
      _ = try await store.append(.setActionFields(action.id, [.timeAvailable(1_800)]))

      #expect(try await store.materializedAction(id: action.id)?.timeAvailable == 1_800)

      // Clearing back to nil is a distinct, load-bearing transition (not
      // just "unset") — confirm the in-memory store's fold applies it too.
      _ = try await store.append(.setActionFields(action.id, [.timeAvailable(nil)]))
      #expect(try await store.materializedAction(id: action.id)?.timeAvailable == nil)
    }
  }

  /// The scalar analogue of ``materializesTimeAvailable()`` for DO-85:
  /// `urgencyCoefficient` push, order, and materialize on both Project and
  /// Area through the in-memory store.
  @Test("materialized state reflects an urgencyCoefficient write on a project and an area")
  func materializesUrgencyCoefficient() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "specific-node project")
      let area = Self.area(title: "specific-node area")
      _ = try await store.append(.create(project))
      _ = try await store.append(.create(area))
      _ = try await store.append(.setProjectFields(project.id, [.projectUrgencyCoefficient(2.5)]))
      _ = try await store.append(.setAreaFields(area.id, [.areaUrgencyCoefficient(1.75)]))

      #expect(try await store.materializedProject(id: project.id)?.urgencyCoefficient == 2.5)
      #expect(try await store.materializedArea(id: area.id)?.urgencyCoefficient == 1.75)

      // urgencyCoefficient's nil is load-bearing ("no override" vs. an
      // actively-suppressing value), so clearing it back to nil is a real
      // transition worth folding through the in-memory store, not just
      // setting it once.
      _ = try await store.append(.setProjectFields(project.id, [.projectUrgencyCoefficient(nil)]))
      _ = try await store.append(.setAreaFields(area.id, [.areaUrgencyCoefficient(nil)]))

      #expect(try await store.materializedProject(id: project.id)?.urgencyCoefficient == nil)
      #expect(try await store.materializedArea(id: area.id)?.urgencyCoefficient == nil)
    }
  }

  /// DO-27: the review fields push, order, and materialize on both Project and
  /// Area through the in-memory store (which reuses ``WorldState/apply(_:)``),
  /// including clearing the two nullable fields back to nil.
  @Test("materialized state reflects review-field writes on a project and an area")
  func materializesReviewFields() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let due = Date(timeIntervalSince1970: 5_000)
      let project = Self.project(title: "reviewable project")
      let area = Self.area(title: "reviewable area")
      _ = try await store.append(.create(project))
      _ = try await store.append(.create(area))
      _ = try await store.append(
        .setProjectFields(
          project.id,
          [
            .projectReviewChecklist(["Still worth doing?"]), .projectReviewFrequency(.weekly),
            .projectReviewDate(due),
          ]
        )
      )
      _ = try await store.append(
        .setAreaFields(
          area.id,
          [
            .areaReviewChecklist(["Balanced?"]), .areaReviewFrequency(.monthly),
            .areaReviewDate(due),
          ]
        )
      )

      #expect(
        try await store.materializedProject(id: project.id)?.reviewChecklist == [
          "Still worth doing?"
        ]
      )
      #expect(try await store.materializedProject(id: project.id)?.reviewFrequency == .weekly)
      #expect(try await store.materializedProject(id: project.id)?.reviewDate == due)
      #expect(try await store.materializedArea(id: area.id)?.reviewFrequency == .monthly)
      #expect(try await store.materializedArea(id: area.id)?.reviewDate == due)

      _ = try await store.append(
        .setProjectFields(project.id, [.projectReviewFrequency(nil), .projectReviewDate(nil)])
      )
      _ = try await store.append(
        .setAreaFields(area.id, [.areaReviewFrequency(nil), .areaReviewDate(nil)])
      )

      #expect(try await store.materializedProject(id: project.id)?.reviewFrequency == nil)
      #expect(try await store.materializedProject(id: project.id)?.reviewDate == nil)
      #expect(try await store.materializedArea(id: area.id)?.reviewFrequency == nil)
      #expect(try await store.materializedArea(id: area.id)?.reviewDate == nil)
      // Checklists untouched by the clear — per-field LWW.
      #expect(
        try await store.materializedProject(id: project.id)?.reviewChecklist == [
          "Still worth doing?"
        ]
      )
      #expect(try await store.materializedArea(id: area.id)?.reviewChecklist == ["Balanced?"])
    }
  }

  // MARK: In-memory store — project/area push → order → materialize → pull (JB-274)

  /// The project analogue of ``materializes()``: push a create, a field write,
  /// and a tombstone through the ordered log, then confirm the materialized
  /// projection and a pull of the tail agree.
  @Test("project mutations push, order, materialize, and pull round-trip")
  func materializesProjects() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.project(title: "keep")
      let doomed = Self.project(title: "kill")

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(
        .setProjectFields(live.id, [.projectTitle("kept"), .projectStatus(.active)])
      )
      _ = try await store.append(.deleteProject(doomed.id))

      let projects = try await store.materializedProjects()
      #expect(projects.count == 1)
      #expect(projects.first?.title == "kept")
      #expect(projects.first?.status == .active)

      let fetched = try await store.materializedProject(id: live.id)
      #expect(fetched?.title == "kept")
      #expect(try await store.materializedProject(id: doomed.id) == nil)

      // Pull: the ordered tail replays into the same projection the running
      // fold already produced.
      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      #expect(try await store.materializedProjects() == WorldState.materialize(tail).liveProjects)
    }
  }

  /// The area analogue of ``materializes()``, mirroring
  /// ``materializesProjects()``.
  @Test("area mutations push, order, materialize, and pull round-trip") func materializesAreas()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.area(title: "keep")
      let doomed = Self.area(title: "kill")

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(
        .setAreaFields(live.id, [.areaTitle("kept"), .areaStatus(.onHold)])
      )
      _ = try await store.append(.deleteArea(doomed.id))

      let areas = try await store.materializedAreas()
      #expect(areas.count == 1)
      #expect(areas.first?.title == "kept")
      #expect(areas.first?.status == .onHold)

      let fetched = try await store.materializedArea(id: live.id)
      #expect(fetched?.title == "kept")
      #expect(try await store.materializedArea(id: doomed.id) == nil)

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      #expect(try await store.materializedAreas() == WorldState.materialize(tail).liveAreas)
    }
  }

  // MARK: In-memory store — tags & tag membership (DO-53)

  /// No `materializedTags()`/`materializedTag(id:)` protocol accessors exist
  /// (nothing in the production sync loop reads them yet — see
  /// ``ServerDatabase/MutationStore``'s doc comment), so this reads back
  /// materialized tag state the same way the pull side of the wire proves it:
  /// pull the ordered tail and fold it through the reference
  /// ``SharedMutations/WorldState``.
  @Test("tag mutations push, order, materialize, and pull round-trip") func materializesTags()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.tag(name: "keep")
      let doomed = Self.tag(name: "kill")

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(.setTagFields(live.id, [.tagName("kept"), .tagCoefficient(2)]))
      _ = try await store.append(.deleteTag(doomed.id))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.liveTags.count == 1)
      #expect(state.tags[live.id]?.name == "kept")
      #expect(state.tags[live.id]?.coefficient == 2)
      #expect(state.tags[doomed.id] == nil)
    }
  }

  /// The server-side half of DO-53's headline requirement, mirroring
  /// ``SharedMutationsTests/concurrentTagUntagReconciles()`` but through the
  /// actual append/order/pull path instead of a hand-built log: two
  /// independently-minted membership rows for the same (action, tag) pair
  /// (what a real cross-device push leaves behind — see
  /// ``SharedModels/TagMembership``) both order and materialize, and deleting
  /// each by its own id fully untags the pair.
  @Test("concurrent tag/untag across two independently-minted membership rows reconciles")
  func materializesConcurrentTagMembership() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "renew passport")
      let tag = Self.tag(name: "@errands")
      _ = try await store.append(.create(action))
      _ = try await store.append(.create(tag))

      let deviceA = Self.membership(actionID: action.id, tagID: tag.id)
      let deviceB = Self.membership(actionID: action.id, tagID: tag.id)
      let created = try await store.append(.create(deviceA))
      _ = try await store.append(.create(deviceB))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let afterBothTag = WorldState.materialize(tail)
      #expect(afterBothTag.tagMemberships.count == 2)
      #expect(afterBothTag.tagIDs(for: action.id) == [tag.id])

      _ = try await store.append(.deleteTagMembership(deviceA.id))
      _ = try await store.append(.deleteTagMembership(deviceB.id))
      let fullTail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let reconciled = WorldState.materialize(fullTail)
      #expect(reconciled.tagIDs(for: action.id).isEmpty)
    }
  }

  /// The exact scenario ``materializesConcurrentTagMembership()``'s own doc
  /// comment says is unexercised: **one** shared membership row, deleted by
  /// two devices independently. A hard reject on the second delete would roll
  /// back that device's already-successful optimistic untag and surface a
  /// spurious "references an item that's no longer available" error — the
  /// OR-set idempotent no-op
  /// carve-out on ``MutationValidation/existenceReason(_:targetStatus:)``
  /// exists to prevent exactly that.
  @Test(
    "Deleting the same tag-membership row from two devices is an idempotent no-op, not a reject"
  ) func deletingSameTagMembershipRowTwiceIsIdempotent() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "renew passport")
      let tag = Self.tag(name: "@errands")
      _ = try await store.append(.create(action))
      _ = try await store.append(.create(tag))

      let shared = Self.membership(actionID: action.id, tagID: tag.id)
      _ = try await store.append(.create(shared))

      // Device A's delete tombstones the row.
      _ = try await store.append(.deleteTagMembership(shared.id))

      // Device B's independent delete of the identical row must not throw —
      // it's accepted as a no-op, not rejected as a tombstoned reference.
      let secondDelete = try await store.append(.deleteTagMembership(shared.id))
      #expect(secondDelete.sequence != nil)

      let tail = try await store.mutations(since: .initial)
      #expect(WorldState.materialize(tail).tagIDs(for: action.id).isEmpty)
    }
  }

  // MARK: In-memory store — energy options (DO-52)

  @Test("energy-option mutations push, order, materialize, and pull round-trip")
  func materializesEnergyOptions() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.energyOption(name: "High", sortIndex: 0)
      let doomed = Self.energyOption(name: "Deprecated", sortIndex: 1)

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(
        .setEnergyOptionFields(live.id, [.energyOptionName("Peak"), .energyOptionSortIndex(2)])
      )
      _ = try await store.append(.deleteEnergyOption(doomed.id))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.liveEnergyOptions.count == 1)
      #expect(state.energyOptions[live.id]?.name == "Peak")
      #expect(state.energyOptions[live.id]?.sortIndex == 2)
      #expect(state.energyOptions[doomed.id] == nil)
    }
  }

  // MARK: In-memory store — coefficient-config term knobs (DO-43)

  // Unlike every other entity in this suite, the coefficient config has no
  // create/delete lifecycle — its first `setFields` write brings a field into
  // existence — so this round-trip skips straight to `setCoefficientConfigFields`.
  // Postgres never materializes it into a table (no existence check needs
  // one, no GET reads it — see `PostgresMutationStore.apply`'s `.coefficientConfig`
  // no-op), so the only server-side contract to pin is that the log accepts,
  // orders, and pulls it back byte-for-byte like any other mutation.
  @Test("coefficient-config term-knob mutations push, order, and pull round-trip")
  func materializesCoefficientConfigKnobs() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()

      let created = try await store.append(
        .setCoefficientConfigFields([.dueCoefficient(0.5), .plannedCap(10.0)])
      )
      _ = try await store.append(.setCoefficientConfigFields([.plannedCap(12.0)]))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.coefficientConfig.dueCoefficient == 0.5)
      #expect(state.coefficientConfig.plannedCap == 12.0)
    }
  }

  /// DO-123: a Settings "Reset" mints a `nil` payload for a coefficient-config
  /// field (see ``SharedMutations/FieldChange/coefficient(_:_:)``'s doc) —
  /// this pins that `nil` survives push → order → pull the same way a
  /// non-nil value does, in-memory. ``coefficientConfigNilFieldRoundTripsPostgres()``
  /// below is the same shape against real Postgres's `payload::jsonb` column.
  @Test("a nil coefficient-config field survives push, order, and pull round-trip")
  func coefficientConfigNilFieldRoundTrips() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()

      let created = try await store.append(
        .setCoefficientConfigFields([.coefficient(.high, 1.5), .dueCoefficient(0.5)])
      )
      _ = try await store.append(
        .setCoefficientConfigFields([.coefficient(.high, nil), .dueCoefficient(nil)])
      )

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.coefficientConfig.priorityCoefficients[.high] == nil)
      #expect(state.coefficientConfig.dueCoefficient == nil)
    }
  }

  // MARK: In-memory store — presets (DO-35)

  /// No `materializedPresets()`/`materializedPreset(id:)` protocol accessors
  /// exist, mirroring tags/energy options (see this suite's tag round-trip
  /// doc comment) — reads back through the pulled tail folded into
  /// ``SharedMutations/WorldState``.
  @Test("preset mutations push, order, materialize, and pull round-trip") func materializesPresets()
    async throws
  {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let live = Self.preset(name: "Today", sortIndex: 0, isSeeded: true)
      let doomed = Self.preset(name: "Deprecated", sortIndex: 1)

      let created = try await store.append(.create(live))
      _ = try await store.append(.create(doomed))
      _ = try await store.append(
        .setPresetFields(live.id, [.presetName("Today!"), .presetSortIndex(2)])
      )
      _ = try await store.append(.deletePreset(doomed.id))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.livePresets.count == 1)
      #expect(state.presets[live.id]?.name == "Today!")
      #expect(state.presets[live.id]?.sortIndex == 2)
      #expect(state.presets[live.id]?.isSeeded == true)
      #expect(state.presets[doomed.id] == nil)
    }
  }

  @Test("appendBatch rejects a setFields against an unknown preset, without sinking the batch")
  func presetSetFieldsAgainstUnknownIsRejected() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let phantomID = EntityID<Preset>.generate()

      let result = try await store.appendBatch([
        .create(Self.preset(name: "real")), .setPresetFields(phantomID, [.presetName("ghost")]),
      ])
      #expect(result.accepted.count == 1)
      #expect(result.rejected.count == 1)
      #expect(result.rejected.first?.reason == .unknownEntity)
    }
  }

  @Test(
    """
    DO-114: a duplicate default create for a live preset id is accepted (not rejected) and \
    folds as a no-op, so an offline seeder never clobbers a server-side rename
    """
  ) func inMemoryCreateOnLivePresetIsNoOp() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let shippedDefault = Self.preset(name: "Today", isSeeded: true)

      // The account already has a seeded Today, since renamed by the user.
      let created = try await store.append(.create(shippedDefault))
      _ = try await store.append(.setPresetFields(shippedDefault.id, [.presetName("My Today")]))

      // An offline device that seeded its own default Today before ever syncing
      // now pushes a *second* create at the same well-known id. It must be
      // accepted and sequenced (a reject would roll back that device's
      // optimistic seed and surface a spurious error — see MutationValidation's
      // `.live` create arm), yet fold as a no-op against the live row.
      let duplicateDefault = Mutation.create(shippedDefault)
      let accepted = try await store.append(duplicateDefault)
      #expect(accepted.sequence != nil)

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.presets[shippedDefault.id]?.name == "My Today")
    }
  }

  // MARK: In-memory store — relationship links (DO-51)

  @Test("blocks-link mutations push, order, materialize, and pull round-trip; delete is terminal")
  func materializesBlocksLinks() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "blocker")
      let action = Self.action(title: "blocked")
      _ = try await store.append(.create(project))
      _ = try await store.append(.create(action))

      let link = Self.blocksLink(from: .project(project.id), to: .action(action.id))
      let created = try await store.append(.create(link))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      let state = WorldState.materialize(tail)
      #expect(state.liveBlocksLinks == [link])
      #expect(state.liveBlocksLinks.blocking(from: .project(project.id)) == [.action(action.id)])

      _ = try await store.append(.deleteBlocksLink(link.id))
      let afterDelete = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      #expect(WorldState.materialize(afterDelete).liveBlocksLinks.isEmpty)
    }
  }

  @Test("relates-to-link mutations push, order, materialize, and pull round-trip")
  func materializesRelatesToLinks() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let area = Self.area(title: "Health")
      let project = Self.project(title: "Marathon training")
      _ = try await store.append(.create(area))
      _ = try await store.append(.create(project))

      let link = Self.relatesToLink(from: .area(area.id), to: .project(project.id))
      let created = try await store.append(.create(link))

      let tail = try await store.mutations(
        since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
      )
      #expect(WorldState.materialize(tail).liveRelatesToLinks == [link])
    }
  }

  // MARK: Combined containment + blocks cycle at server reconcile (DO-87/DO-50)

  @Test("append rejects a blocks edge that closes a combined containment+blocks cycle")
  func appendRejectsBlocksCycle() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      // Project P contains action A; a separate top-level action B.
      let project = Self.project(title: "P")
      let a = Action(id: .generate(), title: "A", status: .toDo, parent: .project(project.id))
      let b = Self.action(title: "B")
      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(a, id: Self.mutationID(2)))
      _ = try await store.append(.create(b, id: Self.mutationID(3)))

      // Benign: P blocks the unrelated top-level B — accepted.
      let benign = Self.blocksLink(from: .project(project.id), to: .action(b.id))
      _ = try await store.append(.create(benign, id: Self.mutationID(4)))

      // Deadlock: A blocks the very project P it lives under — rejected at
      // reconcile with `.cycle`, never ordered into the log.
      let deadlock = Self.blocksLink(from: .action(a.id), to: .project(project.id))
      await #expect(throws: MutationStoreError.rejected(.cycle)) {
        _ = try await store.append(.create(deadlock, id: Self.mutationID(5)))
      }

      // Only the benign link survives.
      let tail = try await store.mutations(since: PullCursor(lastSequence: nil))
      #expect(WorldState.materialize(tail).liveBlocksLinks == [benign])
    }
  }

  @Test("append rejects a re-parent that closes a cycle only through an existing blocks edge")
  func appendRejectsReparentThroughBlocks() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      // Action X blocks project P; both top-level. No cycle yet.
      let project = Self.project(title: "P")
      let x = Self.action(title: "X")
      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(x, id: Self.mutationID(2)))
      _ = try await store.append(
        .create(
          Self.blocksLink(from: .action(x.id), to: .project(project.id)),
          id: Self.mutationID(3)
        )
      )

      // Re-filing X *under* P closes the loop (P waits on X, X now blocked by P).
      await #expect(throws: MutationStoreError.rejected(.cycle)) {
        _ = try await store.append(
          .setActionFields(
            x.id,
            [.status(.toDo), .parent(.project(project.id))],
            id: Self.mutationID(4)
          )
        )
      }

      // Re-filing X under an unrelated new area is accepted — no cycle.
      let area = Self.area(title: "Elsewhere")
      _ = try await store.append(.create(area, id: Self.mutationID(5)))
      _ = try await store.append(
        .setActionFields(x.id, [.status(.toDo), .parent(.area(area.id))], id: Self.mutationID(6))
      )
      #expect(try await store.materializedAction(id: x.id)?.parent == .area(area.id))
    }
  }

  /// JB-260's reject path extended to the new kinds: a write against a
  /// tombstoned project (or area) is refused rather than silently applied —
  /// ``InMemoryMutationStore``'s `targetStatus(of:)` must consult the
  /// project/area tombstone sets, not just the action ones.
  @Test("appendBatch rejects a write against a tombstoned project or area")
  func appendBatchRejectsTombstonedProjectAndArea() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "doomed project")
      let area = Self.area(title: "doomed area")

      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(area, id: Self.mutationID(2)))
      _ = try await store.append(.deleteProject(project.id, id: Self.mutationID(3)))
      _ = try await store.append(.deleteArea(area.id, id: Self.mutationID(4)))

      let staleProjectRename = Mutation.setProjectFields(
        project.id,
        [.projectTitle("too late")],
        id: Self.mutationID(5)
      )
      let staleAreaRename = Mutation.setAreaFields(
        area.id,
        [.areaTitle("too late")],
        id: Self.mutationID(6)
      )

      let result = try await store.appendBatch([staleProjectRename, staleAreaRename])
      #expect(
        result.rejected == [
          RejectedAppend(id: staleProjectRename.id, reason: .tombstonedReference),
          RejectedAppend(id: staleAreaRename.id, reason: .tombstonedReference),
        ]
      )
      #expect(try await store.materializedProject(id: project.id) == nil)
      #expect(try await store.materializedArea(id: area.id) == nil)
    }
  }

  /// A `setFields`/`delete` against a project or area the server never saw a
  /// `create` for is rejected — the create/delete-lifecycle analogue of
  /// ``appendBatchRejectsUnknownEntity()`` for the new kinds.
  @Test("appendBatch rejects a write against an unknown project or area")
  func appendBatchRejectsUnknownProjectAndArea() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let unknownProjectID = EntityID<Project>(rawValue: UUID())
      let unknownAreaID = EntityID<Area>(rawValue: UUID())

      let badProjectRename = Mutation.setProjectFields(
        unknownProjectID,
        [.projectTitle("ghost")],
        id: Self.mutationID(1)
      )
      let badAreaRename = Mutation.setAreaFields(
        unknownAreaID,
        [.areaTitle("ghost")],
        id: Self.mutationID(2)
      )

      let result = try await store.appendBatch([badProjectRename, badAreaRename])
      #expect(
        result.rejected == [
          RejectedAppend(id: badProjectRename.id, reason: .unknownEntity),
          RejectedAppend(id: badAreaRename.id, reason: .unknownEntity),
        ]
      )
      #expect(result.accepted.isEmpty)
    }
  }

  /// JB-276: the containment invariant fires at server reconcile too. The store
  /// must evaluate a `setFields` batch against the *materialized* state of its
  /// target — moving a parentless Triage action to To Do without a parent is
  /// refused, while the same move carrying a parent is accepted.
  @Test("appendBatch enforces the §8.4 parent-required-unless-Triage invariant")
  func appendBatchEnforcesContainment() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      // A parentless capture (Triage) is accepted.
      let action = Action(id: .generate(), title: "captured")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      // Promoting it to To Do without a parent is rejected against the
      // materialized Triage/parentless state.
      let orphanPromote = Mutation.setActionFields(
        action.id,
        [.status(.toDo)],
        id: Self.mutationID(2)
      )
      let rejected = try await store.appendBatch([orphanPromote])
      #expect(rejected.rejected == [RejectedAppend(id: orphanPromote.id, reason: .missingParent)])

      // The same promotion carrying a *live* parent in one batch is accepted.
      // The parent must exist: filing a non-Triage action under a container the
      // server has never seen is itself refused (FU-02 — see
      // `appendBatchRejectsAbsentParent`), so seed the area first.
      let area = Self.area(title: "home")
      _ = try await store.append(.create(area, id: Self.mutationID(3)))
      let filedPromote = Mutation.setActionFields(
        action.id,
        [.status(.toDo), .parent(.area(area.id))],
        id: Self.mutationID(4)
      )
      let accepted = try await store.appendBatch([filedPromote])
      #expect(accepted.rejected.isEmpty)
      #expect(try await store.materializedAction(id: action.id)?.status == .toDo)

      // A parentless non-Triage create is refused up front.
      let orphanCreate = Mutation.create(
        Action(id: .generate(), title: "floating", status: .toDo),
        id: Self.mutationID(5)
      )
      let createResult = try await store.appendBatch([orphanCreate])
      #expect(
        createResult.rejected == [RejectedAppend(id: orphanCreate.id, reason: .missingParent)]
      )
    }
  }

  /// JB-277: the containment-cycle check must run against the *materialized*
  /// projection at each mutation's own turn in the batch, not the state either
  /// device saw when it queued its write. Two reparents that are each
  /// individually fine (both target parentless, top-level projects) close a
  /// loop once the first is folded into `state` ahead of the second — the
  /// concurrent-reconcile case a purely-local check could never catch.
  @Test(
    "appendBatch rejects a reparent that only becomes a cycle once an earlier batch entry lands"
  ) func appendBatchRejectsConcurrentCycle() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let projectA = Self.project(title: "A")
      let projectB = Self.project(title: "B")
      _ = try await store.append(.create(projectA, id: Self.mutationID(1)))
      _ = try await store.append(.create(projectB, id: Self.mutationID(2)))

      // Reparenting B under A is fine on its own (A is top-level). Reparenting
      // A under B is *also* fine on its own (B was top-level when queued) —
      // but applied right after the first, together they close the loop
      // A -> B -> A.
      let reparentBUnderA = Mutation.setProjectFields(
        projectB.id,
        [.projectParent(.project(projectA.id))],
        id: Self.mutationID(3)
      )
      let reparentAUnderB = Mutation.setProjectFields(
        projectA.id,
        [.projectParent(.project(projectB.id))],
        id: Self.mutationID(4)
      )

      let result = try await store.appendBatch([reparentBUnderA, reparentAUnderB])
      #expect(result.accepted.map(\.id) == [reparentBUnderA.id])
      #expect(result.rejected == [RejectedAppend(id: reparentAUnderB.id, reason: .cycle)])

      // The rejected reparent never touched the projection: A is still
      // top-level, and B's successful reparent under A stands.
      #expect(try await store.materializedProject(id: projectA.id)?.parent == nil)
      #expect(try await store.materializedProject(id: projectB.id)?.parent == .project(projectA.id))
    }
  }

  /// The single-`append` analogue of ``appendBatchRejectsConcurrentCycle()``:
  /// once a first reparent has actually been ordered and materialized, a
  /// second, independently-pushed mutation that would close a loop against
  /// that new state is rejected the same way `append` rejects any other
  /// containment violation.
  @Test("append rejects a reparent that would create a cycle against already-materialized state")
  func appendRejectsCycleAgainstMaterializedState() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let area1 = Self.area(title: "Ar1")
      let area2 = Self.area(title: "Ar2")
      _ = try await store.append(.create(area1, id: Self.mutationID(1)))
      _ = try await store.append(.create(area2, id: Self.mutationID(2)))
      _ = try await store.append(
        .setAreaFields(area2.id, [.areaParent(area1.id)], id: Self.mutationID(3))
      )

      // area1 is now area2's parent; parenting area1 under area2 would close
      // the loop.
      let reparent = Mutation.setAreaFields(
        area1.id,
        [.areaParent(area2.id)],
        id: Self.mutationID(4)
      )
      await #expect(throws: MutationStoreError.rejected(.cycle)) {
        try await store.append(reparent)
      }
      #expect(try await store.materializedArea(id: area1.id)?.parent == nil)
    }
  }

  /// FU-03 Gap 1: a `convertToProject` re-materializes a container that
  /// inherits the source action's parent edge, so the cycle walk must inspect
  /// it. Built through the store so the check runs against the running
  /// materialized state, not a hand-supplied lookup.
  @Test("appendBatch rejects a convertToProject that re-materializes an inherited cycle")
  func appendBatchRejectsConvertCycle() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let sharedID = UUID()
      let aProjectID = EntityID<Project>(rawValue: sharedID)
      let aActionID = EntityID<Action>(rawValue: sharedID)
      let bProjectID = EntityID<Project>(rawValue: UUID())

      // Convert A to an action *before* B exists (so it isn't refused for
      // orphaning B), then file B under A, then A under B, closing the loop.
      let createA = Mutation.create(Project(id: aProjectID, title: "A"), id: Self.mutationID(1))
      let convertAToAction = Mutation.convertToAction(aProjectID, id: Self.mutationID(2))
      let createB = Mutation.create(
        Project(id: bProjectID, title: "B", parent: .project(aProjectID)),
        id: Self.mutationID(3)
      )
      let fileAUnderB = Mutation.setActionFields(
        aActionID,
        [.status(.toDo), .parent(.project(bProjectID))],
        id: Self.mutationID(4)
      )
      let convertABack = Mutation.convertToProject(aActionID, id: Self.mutationID(5))

      let result = try await store.appendBatch([
        createA, convertAToAction, createB, fileAUnderB, convertABack,
      ])
      #expect(
        result.accepted.map(\.id) == [createA.id, convertAToAction.id, createB.id, fileAUnderB.id]
      )
      #expect(result.rejected == [RejectedAppend(id: convertABack.id, reason: .cycle)])

      // The rejected convert never landed: A is still a live action under B.
      #expect(try await store.materializedAction(id: aActionID)?.parent == .project(bProjectID))
      #expect(try await store.materializedProject(id: aProjectID) == nil)
    }
  }

  /// FU-03 Gap 2: a `convertToAction` strips the project's container node, so a
  /// live child still filed under it would be orphaned — refused rather than
  /// silently dangling until §8.10's cascade-delete (P16).
  @Test("appendBatch rejects a convertToAction that would orphan live children")
  func appendBatchRejectsConvertOrphan() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let parent = Project(id: EntityID<Project>(rawValue: UUID()), title: "P")
      let child = Project(
        id: EntityID<Project>(rawValue: UUID()),
        title: "C",
        parent: .project(parent.id)
      )

      let createParent = Mutation.create(parent, id: Self.mutationID(1))
      let createChild = Mutation.create(child, id: Self.mutationID(2))
      let convertParent = Mutation.convertToAction(parent.id, id: Self.mutationID(3))

      let result = try await store.appendBatch([createParent, createChild, convertParent])
      #expect(result.accepted.map(\.id) == [createParent.id, createChild.id])
      #expect(
        result.rejected == [RejectedAppend(id: convertParent.id, reason: .wouldOrphanChildren)]
      )

      // The refused convert left the project live and its child intact.
      #expect(try await store.materializedProject(id: parent.id)?.title == "P")
      #expect(
        try await store.materializedAction(id: EntityID<Action>(rawValue: parent.id.rawValue))
          == nil
      )
    }
  }

  /// FU-03: a childless project converts cleanly — the orphan pass only fires
  /// when a live child would actually be stranded.
  @Test("appendBatch accepts a convertToAction of a childless project")
  func appendBatchAcceptsChildlessConvertToAction() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let solo = Project(id: EntityID<Project>(rawValue: UUID()), title: "Solo")

      let createSolo = Mutation.create(solo, id: Self.mutationID(1))
      let convertSolo = Mutation.convertToAction(solo.id, id: Self.mutationID(2))

      let result = try await store.appendBatch([createSolo, convertSolo])
      #expect(result.rejected.isEmpty)
      #expect(result.accepted.map(\.id) == [createSolo.id, convertSolo.id])
      #expect(
        try await store.materializedAction(id: EntityID<Action>(rawValue: solo.id.rawValue)) != nil
      )
      #expect(try await store.materializedProject(id: solo.id) == nil)
    }
  }

  // MARK: DO-39: terminal-requires-descendants-resolved, and "Cancel remaining N"

  /// PRD §8.4: "A container cannot move to a terminal status... while it has
  /// non-terminal descendants." A project with a live To Do action under it
  /// must refuse a `Done` write; resolving the action first (the "Cancel
  /// remaining N" escape hatch, ``SharedMutations/CascadeResolution``) then
  /// lets the identical write through in one ordered batch.
  @Test(
    "appendBatch rejects a project's terminal transition while a non-terminal descendant lives, and accepts it once resolved"
  ) func appendBatchEnforcesTerminalRequiresResolvedDescendants() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "P")
      let child = Action(
        id: .generate(),
        title: "child",
        status: .toDo,
        parent: .project(project.id)
      )
      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(child, id: Self.mutationID(2)))

      let bareTerminal = Mutation.setProjectFields(
        project.id,
        [.projectStatus(.done)],
        id: Self.mutationID(3)
      )
      let earlyResult = try await store.appendBatch([bareTerminal])
      #expect(
        earlyResult.rejected == [
          RejectedAppend(id: bareTerminal.id, reason: .terminalRequiresResolvedDescendants)
        ]
      )
      // Untouched by the reject — still its pre-transition status.
      #expect(try await store.materializedProject(id: project.id)?.status == .onHold)

      // Resolve the one remaining descendant, then retry the identical
      // terminal write, ordered *after* the resolve in one batch — the
      // batching contract `CascadeResolution` documents.
      let resolveChild = Mutation.setActionFields(
        child.id,
        [.status(.cancelled)],
        id: Self.mutationID(4)
      )
      let terminal = Mutation.setProjectFields(
        project.id,
        [.projectStatus(.done)],
        id: Self.mutationID(5)
      )
      let result = try await store.appendBatch([resolveChild, terminal])
      #expect(result.rejected.isEmpty)
      #expect(result.accepted.map(\.id) == [resolveChild.id, terminal.id])
      #expect(try await store.materializedProject(id: project.id)?.status == .done)
      #expect(try await store.materializedAction(id: child.id)?.status == .cancelled)
    }
  }

  /// The nested-intermediate case the ordering contract exists for: cancelling
  /// a non-terminal sub-project is itself a terminal transition, so the
  /// resolve batch must cancel the sub-project's own descendants *before* the
  /// sub-project — ``SharedMutations/CascadeResolution`` emits deepest-first
  /// for exactly this reason. Pushes the builder's real output through
  /// `appendBatch` (not just asserting on the returned set), so a regression
  /// to parent-before-child order fails here as a rejection.
  @Test(
    "CascadeResolution's batch resolves a 2-level tree (sub-project with live action) with zero rejections"
  ) func cascadeResolutionBatchResolvesNestedIntermediates() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let p1 = Self.project(title: "P1")
      var p2 = Self.project(title: "P2")
      p2.status = .active
      p2.parent = .project(p1.id)
      let a3 = Action(id: .generate(), title: "leaf", status: .toDo, parent: .project(p2.id))
      _ = try await store.append(.create(p1, id: Self.mutationID(0xB1)))
      _ = try await store.append(.create(p2, id: Self.mutationID(0xB2)))
      _ = try await store.append(.create(a3, id: Self.mutationID(0xB3)))

      var state = WorldState()
      state.projects = [p1.id: p1, p2.id: p2]
      state.actions = [a3.id: a3]

      let resolve = CascadeResolution.resolveRemainingMutations(
        for: .project(p1.id),
        in: state,
        timestamp: Date(timeIntervalSince1970: 0)
      )
      let terminal = Mutation.setProjectFields(
        p1.id,
        [.projectStatus(.done)],
        id: Self.mutationID(0xB4)
      )
      let result = try await store.appendBatch(resolve + [terminal])

      #expect(result.rejected.isEmpty)
      #expect(result.accepted.count == resolve.count + 1)
      #expect(try await store.materializedProject(id: p1.id)?.status == .done)
      #expect(try await store.materializedProject(id: p2.id)?.status == .cancelled)
      #expect(try await store.materializedAction(id: a3.id)?.status == .cancelled)
    }
  }

  /// The area analogue: Retiring an area with a live non-terminal sub-area is
  /// refused, mirroring the project case — the descendant walk recurses
  /// through nested areas, not just one level.
  @Test("appendBatch rejects an area Retire while a nested sub-area has a live non-terminal action")
  func appendBatchEnforcesTerminalRequiresResolvedDescendantsForAreas() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let parentArea = Self.area(title: "Parent")
      let childArea = Area(id: .generate(), title: "Child", parent: parentArea.id)
      let action = Action(
        id: .generate(),
        title: "leaf",
        status: .toDo,
        parent: .area(childArea.id)
      )
      _ = try await store.append(.create(parentArea, id: Self.mutationID(1)))
      _ = try await store.append(.create(childArea, id: Self.mutationID(2)))
      _ = try await store.append(.create(action, id: Self.mutationID(3)))

      let retire = Mutation.setAreaFields(
        parentArea.id,
        [.areaStatus(.retired)],
        id: Self.mutationID(4)
      )
      let result = try await store.appendBatch([retire])
      #expect(
        result.rejected == [
          RejectedAppend(id: retire.id, reason: .terminalRequiresResolvedDescendants)
        ]
      )
    }
  }

  // MARK: DO-19: cascade delete via per-child tombstone mutations

  /// PRD §8.10: "Deleting a container cascades: all descendants are deleted
  /// recursively, propagated as individual per-child tombstone mutations."
  /// ``SharedMutations/CascadeDelete`` mints the per-entity deletes; pushing
  /// them through `appendBatch` tombstones every descendant and the container
  /// itself, and — since a tombstone is terminal — a later write against any
  /// of them is rejected exactly like any other post-delete write.
  @Test("appendBatch, fed CascadeDelete's mutations, tombstones every descendant and the container")
  func appendBatchCascadeDeletesEveryDescendant() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "P")
      let child = Action(
        id: .generate(),
        title: "child",
        status: .toDo,
        parent: .project(project.id)
      )
      let subProject = Project(
        id: EntityID<Project>(rawValue: UUID()),
        title: "sub",
        status: .done,
        parent: .project(project.id)
      )
      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(child, id: Self.mutationID(2)))
      _ = try await store.append(.create(subProject, id: Self.mutationID(3)))

      let state = WorldState.materialize([
        .create(project, sequence: 1), .create(child, sequence: 2),
        .create(subProject, sequence: 3),
      ])
      let cascade = CascadeDelete.mutations(deleting: .project(project.id), in: state)
      #expect(cascade.count == 3)

      let result = try await store.appendBatch(cascade)
      #expect(result.rejected.isEmpty)
      #expect(result.accepted.count == 3)

      #expect(try await store.materializedProject(id: project.id) == nil)
      #expect(try await store.materializedAction(id: child.id) == nil)
      #expect(try await store.materializedProject(id: subProject.id) == nil)

      // Terminal: a later write against any tombstoned descendant is refused.
      let staleWrite = Mutation.setActionFields(child.id, [.title("too late")])
      let staleResult = try await store.appendBatch([staleWrite])
      #expect(
        staleResult.rejected == [RejectedAppend(id: staleWrite.id, reason: .tombstonedReference)]
      )
    }
  }

  // MARK: DO-113: reference-cascade delete + reference-integrity reject

  /// DO-113's delete-side decision, exercised against the actual server store
  /// (not just the reference `WorldState` fold): ``SharedMutations/ReferenceCascade``
  /// splices its cleanup mutations into ``SharedMutations/CascadeDelete``'s own
  /// batch, and the whole thing pushes through `appendBatch` as one accepted
  /// push — the child action's tag membership and the container's own blocks
  /// link are tombstoned right alongside the descendants themselves, so no
  /// dangling reference survives replaying the store's own log.
  @Test(
    "appendBatch, fed CascadeDelete's mutations, also cleans up referencing tag memberships and blocks links (DO-113)"
  ) func appendBatchCascadeDeleteCleansUpReferences() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "P")
      let child = Action(
        id: .generate(),
        title: "child",
        status: .toDo,
        parent: .project(project.id)
      )
      let tag = Self.tag(name: "context")
      let membership = Self.membership(actionID: child.id, tagID: tag.id)
      let outsider = Self.action(title: "outsider")
      let blocks = Self.blocksLink(from: .project(project.id), to: .action(outsider.id))

      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(child, id: Self.mutationID(2)))
      _ = try await store.append(.create(tag, id: Self.mutationID(3)))
      _ = try await store.append(.create(membership, id: Self.mutationID(4)))
      _ = try await store.append(.create(outsider, id: Self.mutationID(5)))
      _ = try await store.append(.create(blocks, id: Self.mutationID(6)))

      let state = WorldState.materialize([
        .create(project, sequence: 1), .create(child, sequence: 2), .create(tag, sequence: 3),
        .create(membership, sequence: 4), .create(outsider, sequence: 5),
        .create(blocks, sequence: 6),
      ])
      let cascade = CascadeDelete.mutations(deleting: .project(project.id), in: state)
      // The child's own delete, its membership cleanup, the project's own
      // blocks-link cleanup, and the project's own delete.
      #expect(cascade.count == 4)

      let result = try await store.appendBatch(cascade)
      #expect(result.rejected.isEmpty)
      #expect(result.accepted.count == 4)

      // Replay the store's *own* log through the reference fold: the cascade
      // cleaned every reference PRESENT WHEN IT RAN, so none of them dangles
      // here. This is the guarantee the mint-time cascade actually provides —
      // NOT a global "no dangling reference ever survives": a reference ordered
      // before this delete but absent from the deleter's snapshot when it minted
      // the batch is closed by neither this cascade nor the create-side reject
      // (see ReferenceCascade's "residual window" note). This test pins the
      // single-device cascade, not that distributed invariant.
      let log = try await store.mutations(since: .initial)
      let finalState = WorldState.materialize(log)
      #expect(finalState.tombstonedTagMemberships.contains(membership.id))
      #expect(finalState.liveBlocksLinks.isEmpty)
    }
  }

  /// DO-113's create-side decision (the other half of DO-18's "refs to
  /// tombstoned entities"): a `createTagMembership` naming an already-dead tag
  /// is refused, exactly like a create/setFields against a dead parent.
  @Test("appendBatch rejects a createTagMembership referencing a tombstoned tag (DO-113/DO-18)")
  func appendBatchRejectsTagMembershipAgainstTombstonedTag() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "a")
      let tag = Self.tag(name: "doomed")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))
      _ = try await store.append(.create(tag, id: Self.mutationID(2)))
      _ = try await store.append(.deleteTag(tag.id, id: Self.mutationID(3)))

      let membership = Self.membership(actionID: action.id, tagID: tag.id)
      let create = Mutation.create(membership, id: Self.mutationID(4))
      let result = try await store.appendBatch([create])
      #expect(result.rejected == [RejectedAppend(id: create.id, reason: .tombstonedReference)])
      #expect(result.accepted.isEmpty)
    }
  }

  /// The `blocks`/`relates-to` link analogue: a `createBlocksLink` naming an
  /// already-tombstoned endpoint is refused the same way.
  @Test("appendBatch rejects a createBlocksLink referencing a tombstoned endpoint (DO-113/DO-18)")
  func appendBatchRejectsBlocksLinkAgainstTombstonedEndpoint() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let blocker = Self.project(title: "blocker")
      let blocked = Self.action(title: "blocked")
      _ = try await store.append(.create(blocker, id: Self.mutationID(1)))
      _ = try await store.append(.create(blocked, id: Self.mutationID(2)))
      _ = try await store.append(.deleteProject(blocker.id, id: Self.mutationID(3)))

      let link = Self.blocksLink(from: .project(blocker.id), to: .action(blocked.id))
      let create = Mutation.create(link, id: Self.mutationID(4))
      let result = try await store.appendBatch([create])
      #expect(result.rejected == [RejectedAppend(id: create.id, reason: .tombstonedReference)])
      #expect(result.accepted.isEmpty)
    }
  }

  /// FU-02: the containment pass must also refuse a non-Triage action whose
  /// *resulting parent* is a tombstoned container — "re-parenting under a
  /// deleted subtree" (PRD §8.10). At the server, the parent's delete can order
  /// ahead of a create/setFields that still references it; that later write must
  /// be rejected as a tombstoned reference rather than silently ordered under a
  /// dead project, and must never touch the log/sequence or the projection.
  @Test(
    "appendBatch rejects a create or setFields whose resulting parent is a tombstoned container"
  ) func appendBatchRejectsTombstonedParent() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let project = Self.project(title: "container")
      let area = Self.area(title: "elsewhere")

      _ = try await store.append(.create(project, id: Self.mutationID(1)))
      _ = try await store.append(.create(area, id: Self.mutationID(2)))
      // A non-Triage action filed under the live project is accepted up front.
      let child = Action(
        id: .generate(),
        title: "child",
        status: .toDo,
        parent: .project(project.id)
      )
      _ = try await store.append(.create(child, id: Self.mutationID(3)))
      // A second live action, parented elsewhere, we will try to reparent later.
      let sibling = Action(id: .generate(), title: "sibling", status: .toDo, parent: .area(area.id))
      _ = try await store.append(.create(sibling, id: Self.mutationID(4)))

      // Delete the project: its tombstone orders ahead of the doomed writes.
      _ = try await store.append(.deleteProject(project.id, id: Self.mutationID(5)))

      let logBefore = try await store.mutations(since: .initial)
      let seqBefore = try #require(logBefore.compactMap(\.sequence).max())

      // A late create of a new non-Triage action still pointing at the dead
      // project, and a setFields reparenting the live sibling onto it, are both
      // rejected as tombstoned references.
      let orphanCreate = Mutation.create(
        Action(id: .generate(), title: "too late", status: .toDo, parent: .project(project.id)),
        id: Self.mutationID(6)
      )
      let staleReparent = Mutation.setActionFields(
        sibling.id,
        [.parent(.project(project.id))],
        id: Self.mutationID(7)
      )

      let result = try await store.appendBatch([orphanCreate, staleReparent])
      #expect(result.accepted.isEmpty)
      #expect(
        result.rejected == [
          RejectedAppend(id: orphanCreate.id, reason: .tombstonedReference),
          RejectedAppend(id: staleReparent.id, reason: .tombstonedReference),
        ]
      )

      // Neither rejected write touched the log/sequence: no new id was ordered
      // and the max sequence is unchanged.
      let logAfter = try await store.mutations(since: .initial)
      #expect(logAfter.map(\.id) == logBefore.map(\.id))
      #expect(try #require(logAfter.compactMap(\.sequence).max()) == seqBefore)
      // Nor the projection: the doomed create never materialized and the
      // sibling keeps its original parent.
      #expect(try await store.materializedActions().contains { $0.title == "too late" } == false)
      #expect(try await store.materializedAction(id: sibling.id)?.parent == .area(area.id))
    }
  }

  /// FU-02 (absent half): the containment pass must also refuse a non-Triage
  /// action whose resulting parent references a container the server has *never
  /// seen* — its create was itself rejected, or it was never pushed. Unlike the
  /// tombstoned case there is no delete to order ahead; the parent is simply
  /// `.unknown`. Accepting it would sequence a dangling non-Triage action. The
  /// server enforces this (`rejectAbsentParent`) where the client stays
  /// permissive toward not-yet-synced parents.
  @Test("appendBatch rejects a create or setFields whose resulting parent was never created")
  func appendBatchRejectsAbsentParent() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let area = Self.area(title: "elsewhere")
      _ = try await store.append(.create(area, id: Self.mutationID(1)))
      // A live action we will try to reparent onto a never-created project.
      let sibling = Action(id: .generate(), title: "sibling", status: .toDo, parent: .area(area.id))
      _ = try await store.append(.create(sibling, id: Self.mutationID(2)))

      let logBefore = try await store.mutations(since: .initial)
      let seqBefore = try #require(logBefore.compactMap(\.sequence).max())

      // `phantom` is never created, so the server reports it `.unknown`.
      let phantom = EntityID<Project>(rawValue: UUID())
      let orphanCreate = Mutation.create(
        Action(id: .generate(), title: "orphan", status: .toDo, parent: .project(phantom)),
        id: Self.mutationID(3)
      )
      let staleReparent = Mutation.setActionFields(
        sibling.id,
        [.parent(.project(phantom))],
        id: Self.mutationID(4)
      )

      let result = try await store.appendBatch([orphanCreate, staleReparent])
      #expect(result.accepted.isEmpty)
      #expect(
        result.rejected == [
          RejectedAppend(id: orphanCreate.id, reason: .tombstonedReference),
          RejectedAppend(id: staleReparent.id, reason: .tombstonedReference),
        ]
      )

      // Neither rejected write touched the log/sequence or the projection.
      let logAfter = try await store.mutations(since: .initial)
      #expect(logAfter.map(\.id) == logBefore.map(\.id))
      #expect(try #require(logAfter.compactMap(\.sequence).max()) == seqBefore)
      #expect(try await store.materializedActions().contains { $0.title == "orphan" } == false)
      #expect(try await store.materializedAction(id: sibling.id)?.parent == .area(area.id))
    }
  }

  /// FU-01: a bare capture lands in Triage, parentless. Completing it (a
  /// terminal transition) must be accepted at reconcile without a parent — the
  /// §8.4 terminal exemption — so a captured item can be checked off directly
  /// from the inbox rather than dead-ending. Server twin of the client
  /// end-to-end path in `ListFeatureTests.completeTriageCaptureSucceeds`.
  @Test("appendBatch accepts completing a parentless Triage capture")
  func appendBatchAcceptsCompletingTriageCapture() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      // Default create lands the action in Triage, parentless.
      let capture = Action(id: .generate(), title: "buy milk")
      _ = try await store.append(.create(capture, id: Self.mutationID(1)))
      #expect(try await store.materializedAction(id: capture.id)?.status == .triage)

      let complete = Mutation.setActionFields(capture.id, [.status(.done)], id: Self.mutationID(2))
      let result = try await store.appendBatch([complete])
      #expect(result.rejected.isEmpty)
      #expect(result.accepted.count == 1)
      // It completed in place — Done, still parentless. (Dropping Done items out
      // of engage is a view concern, covered by
      // `ListFeatureTests.completeTriageCaptureSucceeds`; the server projection
      // keeps the terminal row.)
      #expect(try await store.materializedAction(id: capture.id)?.status == .done)
      #expect(try await store.materializedAction(id: capture.id)?.parent == nil)
    }
  }

  /// FU-08: the pathological same-UUID history from the FU doc — a project
  /// once lived (and died) at the UUID an action now occupies. Converting the
  /// live action into a project at that id must be refused up front as a
  /// tombstoned reference, not silently ordered and then dropped by the fold
  /// (`convertIntoTombstonedDestinationIsDropped` in SharedMutationsTests keeps
  /// covering the fold-level drop as defense-in-depth for a hand-built log).
  @Test(
    "appendBatch rejects a convertToProject whose destination id is already a tombstoned project"
  ) func appendBatchRejectsConvertIntoTombstonedDestination() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let doomedProjectID = EntityID<Project>(rawValue: UUID())
      let liveActionID = EntityID<Action>(rawValue: doomedProjectID.rawValue)

      _ = try await store.append(
        .create(Project(id: doomedProjectID, title: "old life"), id: Self.mutationID(1))
      )
      _ = try await store.append(.deleteProject(doomedProjectID, id: Self.mutationID(2)))
      _ = try await store.append(
        .create(Action(id: liveActionID, title: "still an action"), id: Self.mutationID(3))
      )

      let logBefore = try await store.mutations(since: .initial)

      let convert = Mutation.convertToProject(liveActionID, id: Self.mutationID(4))
      let result = try await store.appendBatch([convert])
      #expect(result.accepted.isEmpty)
      #expect(result.rejected == [RejectedAppend(id: convert.id, reason: .tombstonedReference)])

      // Never sequenced, and the entity is still a live action.
      let logAfter = try await store.mutations(since: .initial)
      #expect(logAfter.map(\.id) == logBefore.map(\.id))
      #expect(try await store.materializedAction(id: liveActionID)?.title == "still an action")
      #expect(try await store.materializedProject(id: doomedProjectID) == nil)
    }
  }

  /// FU-08: a `createProject` at a UUID where an **action** is already live is
  /// rejected as a kind conflict — the target-kind existence check alone (the
  /// projects table is `.unknown` at this id) can't see the foreign occupant.
  @Test("appendBatch rejects a createProject at a UUID where an action is already live")
  func appendBatchRejectsCreateAtLiveForeignKind() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "already here")
      let sharedID = action.id

      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      let logBefore = try await store.mutations(since: .initial)

      let conflictingProject = Project(
        id: EntityID<Project>(rawValue: sharedID.rawValue),
        title: "usurper"
      )
      let createProject = Mutation.create(conflictingProject, id: Self.mutationID(2))
      let result = try await store.appendBatch([createProject])
      #expect(result.accepted.isEmpty)
      #expect(result.rejected == [RejectedAppend(id: createProject.id, reason: .kindConflict)])

      // Never sequenced, and no project ever materialized at this id.
      let logAfter = try await store.mutations(since: .initial)
      #expect(logAfter.map(\.id) == logBefore.map(\.id))
      #expect(try await store.materializedProject(id: conflictingProject.id) == nil)
      #expect(try await store.materializedAction(id: action.id)?.title == "already here")
    }
  }

  @Test("appendBatch orders a whole batch and dedupes ids within it")
  func appendBatchOrdersAndDedupes() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "one")
      let create = Mutation.create(action, id: Self.mutationID(1))
      let rename = Mutation.setActionFields(action.id, [.title("renamed")], id: Self.mutationID(2))

      // The same `create` id appears twice in the batch — the duplicate must not
      // get its own sequence or re-apply.
      let ordered = try await store.appendBatch([create, create, rename])
      #expect(ordered.accepted.map(\.sequence) == [1, 1, 2])
      #expect(ordered.rejected.isEmpty)

      let log = try await store.mutations(since: .initial)
      #expect(log.map(\.id) == [create.id, rename.id])
      #expect(try await store.materializedAction(id: action.id)?.title == "renamed")
    }
  }

  // MARK: Reject path (JB-260)

  /// A `setFields` against an action the server never saw a `create` for is
  /// rejected — and, crucially, a valid mutation elsewhere in the same batch
  /// still lands, so one bad reference can't sink the whole push.
  @Test("appendBatch rejects a setFields against an unknown entity, without sinking the batch")
  func appendBatchRejectsUnknownEntity() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let known = Self.action(title: "known")
      let unknownID = EntityID<Action>(rawValue: UUID())

      let create = Mutation.create(known, id: Self.mutationID(1))
      let validRename = Mutation.setActionFields(
        known.id,
        [.title("renamed")],
        id: Self.mutationID(2)
      )
      let badRename = Mutation.setActionFields(unknownID, [.title("ghost")], id: Self.mutationID(3))

      let result = try await store.appendBatch([create, validRename, badRename])
      #expect(result.accepted.map(\.id) == [create.id, validRename.id])
      #expect(result.rejected == [RejectedAppend(id: badRename.id, reason: .unknownEntity)])

      // The rejected mutation never got a sequence, never touched the log, and
      // never touched materialized state.
      let log = try await store.mutations(since: .initial)
      #expect(log.map(\.id) == [create.id, validRename.id])
      #expect(try await store.materializedAction(id: known.id)?.title == "renamed")
      #expect(try await store.materializedAction(id: unknownID) == nil)
    }
  }

  /// A tombstoned entity is terminal (PRD §8.10): a later write against it is
  /// rejected rather than silently dropped, and the tombstone itself is
  /// unaffected.
  @Test("appendBatch rejects a write against a tombstoned entity")
  func appendBatchRejectsTombstonedReference() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "doomed")

      _ = try await store.append(.create(action, id: Self.mutationID(1)))
      _ = try await store.append(.deleteAction(action.id, id: Self.mutationID(2)))

      let staleRename = Mutation.setActionFields(
        action.id,
        [.title("too late")],
        id: Self.mutationID(3)
      )
      let recreate = Mutation.create(Action(id: action.id, title: "reborn"), id: Self.mutationID(4))

      let result = try await store.appendBatch([staleRename, recreate])
      #expect(
        result.rejected == [
          RejectedAppend(id: staleRename.id, reason: .tombstonedReference),
          RejectedAppend(id: recreate.id, reason: .tombstonedReference),
        ]
      )
      #expect(result.accepted.isEmpty)
      #expect(try await store.materializedAction(id: action.id) == nil)
    }
  }

  /// A `setFields` mixing a coefficient write into an action-kind mutation (or
  /// vice versa) is malformed for its target's entity kind — rejected before
  /// it can touch either projection.
  @Test("appendBatch rejects a setFields whose changes don't match its entity kind")
  func appendBatchRejectsMalformedOperation() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "one")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      let malformed = Mutation.setActionFields(
        action.id,
        [.coefficient(.high, 2)],
        id: Self.mutationID(2)
      )

      let result = try await store.appendBatch([malformed])
      #expect(result.rejected == [RejectedAppend(id: malformed.id, reason: .malformedOperation)])
      #expect(try await store.materializedAction(id: action.id)?.title == "one")
    }
  }

  /// A single `append` (not a batch) throws rather than silently applying an
  /// invalid mutation.
  @Test("append throws MutationStoreError.rejected for an invalid mutation")
  func appendThrowsOnRejection() async throws {
    await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let unknownID = EntityID<Action>(rawValue: UUID())
      let badRename = Mutation.setActionFields(unknownID, [.title("ghost")])

      await #expect(throws: MutationStoreError.rejected(.unknownEntity)) {
        try await store.append(badRename)
      }
    }
  }

  // MARK: Convergence — concurrent / overlapping pushes (JB-258)

  /// Per-field LWW: two concurrent pushes that write *different* fields commute,
  /// so both writes survive regardless of the order the server ordered them in.
  @Test("concurrent writes to different fields both survive, order-independently")
  func concurrentDisjointFieldsConverge() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "orig", priority: .none)
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      // Built up-front (deterministic ids); only the appends race.
      let renameBatch = [
        Mutation.setActionFields(action.id, [.title("renamed")], id: Self.mutationID(2))
      ]
      let repriceBatch = [
        Mutation.setActionFields(action.id, [.priority(.high)], id: Self.mutationID(3))
      ]

      await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { _ = try await store.appendBatch(renameBatch) }
        group.addTask { _ = try await store.appendBatch(repriceBatch) }
        try? await group.waitForAll()
      }

      let materialized = try #require(try await store.materializedAction(id: action.id))
      #expect(materialized.title == "renamed")
      #expect(materialized.priority == .high)

      // Convergence invariant: the persisted projection equals the reference fold
      // of the totally-ordered log, and the log has no duplicate entries.
      let log = try await store.mutations(since: .initial)
      #expect(log.count == 3)
      #expect(try await store.materializedActions() == WorldState.materialize(log).liveActions)
    }
  }

  /// Conflicting writes to the *same* field: many concurrent pushes race to set
  /// the title. The server picks one total order; the highest-sequence writer
  /// wins, and the materialized state matches replaying the log by sequence — the
  /// same deterministic result every observer sees.
  @Test("conflicting same-field writes converge to the highest-sequence writer")
  func concurrentSameFieldConverges() async throws {
    try await Self.withFrozenClock {
      let store = InMemoryMutationStore()
      let action = Self.action(title: "orig")
      _ = try await store.append(.create(action, id: Self.mutationID(1)))

      let batches = (0..<8).map { i in
        [
          Mutation.setActionFields(
            action.id,
            [.title("title-\(i)")],
            id: Self.mutationID(UInt8(10 + i))
          )
        ]
      }

      await withThrowingTaskGroup(of: Void.self) { group in
        for batch in batches { group.addTask { _ = try await store.appendBatch(batch) } }
        try? await group.waitForAll()
      }

      let log = try await store.mutations(since: .initial)
      // Idempotency / no torn sequences: create + 8 title writes, all distinct.
      #expect(log.count == 9)
      #expect(Set(log.map(\.id)).count == 9)
      #expect(Set(log.compactMap(\.sequence)).count == 9)

      // The winner is the title carried by the highest-sequence setFields.
      let winner = try #require(
        log.filter { if case .setFields = $0.operation { return true } else { return false } }.max {
          ($0.sequence ?? 0) < ($1.sequence ?? 0)
        }
      )
      guard case .setFields(let changes) = winner.operation,
        case .title(let winningTitle) = changes[0]
      else {
        Issue.record("expected a title setFields winner")
        return
      }

      let materialized = try #require(try await store.materializedAction(id: action.id))
      #expect(materialized.title == winningTitle)
      // And the persisted projection matches the reference fold — deterministic
      // given the server's chosen order.
      #expect(try await store.materializedActions() == WorldState.materialize(log).liveActions)
    }
  }

  // MARK: Helpers

  /// Run `operation` with deterministic ids and time.
  static func withFrozenClock<T>(_ operation: () async throws -> T) async rethrows -> T {
    var context = Context.current
    context.uuid = incrementingUUID()
    context.date = { Date(timeIntervalSince1970: 0) }
    return try await Context.$current.withValue(context) { try await operation() }
  }

  static func action(title: String, priority: Priority = .none) -> Action {
    Action(id: .generate(), title: title, priority: priority)
  }

  static func project(title: String) -> Project { Project(id: .generate(), title: title) }

  static func area(title: String) -> Area { Area(id: .generate(), title: title) }

  static func tag(name: String, coefficient: Double = 0) -> SharedModels.Tag {
    SharedModels.Tag(id: .generate(), name: name, coefficient: coefficient)
  }

  static func membership(
    actionID: EntityID<Action>,
    tagID: EntityID<SharedModels.Tag>
  ) -> TagMembership { TagMembership(id: .generate(), actionID: actionID, tagID: tagID) }

  static func energyOption(name: String, sortIndex: Int) -> EnergyOption {
    EnergyOption(id: .generate(), name: name, sortIndex: sortIndex)
  }

  static func blocksLink(from: BlocksEndpoint, to: BlocksEndpoint) -> BlocksLink {
    BlocksLink(id: .generate(), from: from, to: to)
  }

  static func relatesToLink(from: RelatesToEndpoint, to: RelatesToEndpoint) -> RelatesToLink {
    RelatesToLink(id: .generate(), from: from, to: to)
  }

  static func preset(name: String, sortIndex: Int = 0, isSeeded: Bool = false) -> Preset {
    Preset(id: .generate(), name: name, view: ViewSpec(), sortIndex: sortIndex, isSeeded: isSeeded)
  }

  /// A stable, explicit mutation id so concurrent tests don't depend on the order
  /// racing tasks mint ids in.
  static func mutationID(_ n: UInt8) -> EntityID<Mutation> {
    EntityID<Mutation>(rawValue: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n)))
  }
}

/// Opt-in tests that hit a real Postgres. Gated behind `WHATDO_POSTGRES_TESTS`
/// so the default `swift test` needs no database. Bring one up and run them
/// with:
///
///     just db-up && just db-migrate && just test-postgres
///
/// Use `just test-postgres`, not a bare `WHATDO_POSTGRES_TESTS=1 swift test
/// --filter Postgres` — this checkout's `DATABASE_URL` (port derived
/// per-checkout, DO-115) is only exported into processes `just` launches, so a
/// bare invocation falls back to `PostgresDatabase.swift`'s hardcoded 5432
/// default, which this checkout's Docker container doesn't bind. Running
/// outside `just` entirely (Xcode's test navigator, an Xcode scheme, a manual
/// terminal) needs `DATABASE_URL` exported by hand first — see the README.
///
/// `.serialized`: these share one database (and run their own `migrate`), so they
/// must not run concurrently with each other — only the concurrency *inside* a
/// test (racing `appendBatch` calls) is under test.
@Suite(
  "ServerDatabase Postgres (opt-in)",
  .serialized,
  .enabled(if: ProcessInfo.processInfo.environment["WHATDO_POSTGRES_TESTS"] == "1")
) struct ServerDatabasePostgresTests {
  private static let logger = Logger(label: "whatdo.tests.serverdatabase")

  @Test("Postgres: migrate, append, and read back a mutation") func roundTrip() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Random action id so the test re-runs against a dirty DB (a fixed id
        // would stay terminally tombstoned after the first run).
        let action = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "round-trip \(UUID())",
          priority: .medium
        )
        let created = try await store.append(
          .create(action, id: EntityID<Mutation>(rawValue: UUID()))
        )
        #expect(created.sequence != nil)

        let tail = try await store.mutations(
          since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
        )
        let readBack = try #require(tail.first { $0.id == created.id })
        #expect(readBack.sequence == created.sequence)
        #expect(readBack.entityID == action.id.rawValue)

        let materialized = try #require(try await store.materializedAction(id: action.id))
        #expect(materialized.title == action.title)
        #expect(materialized.priority == .medium)

        _ = try await store.append(
          .deleteAction(action.id, id: EntityID<Mutation>(rawValue: UUID()))
        )
        #expect(try await store.materializedAction(id: action.id) == nil)
      }
    }
  }

  /// DO-123: pins that a `nil` coefficient-config payload — the shape a
  /// Settings "Reset" now mints (see
  /// ``SharedMutations/FieldChange/coefficient(_:_:)``'s doc) — actually
  /// survives real Postgres's `payload::jsonb` column (`encodePayload` →
  /// `INSERT … ::jsonb` → `SELECT … payload::text` → `decodePayload`), not
  /// just the in-memory `JSONEncoder`/`JSONDecoder` round trip
  /// ``ServerDatabaseTests/coefficientConfigNilFieldRoundTrips()`` already
  /// covers — Postgres's own JSONB (re)serialization is a distinct hazard
  /// (e.g. key ordering, whitespace) `jsonb` is normally immune to, but this
  /// pins it explicitly for the newly-nilable shape all the same.
  @Test("Postgres: a nil coefficient-config field survives the mutation_log JSONB round-trip")
  func postgresCoefficientConfigNilFieldRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let created = try await store.append(
          .setCoefficientConfigFields(
            [.coefficient(.high, 1.5), .dueCoefficient(0.5)],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )
        _ = try await store.append(
          .setCoefficientConfigFields(
            [.coefficient(.high, nil), .dueCoefficient(nil)],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )

        let tail = try await store.mutations(
          since: PullCursor(lastSequence: created.sequence.map { $0 - 1 })
        )
        let state = WorldState.materialize(tail)
        #expect(state.coefficientConfig.priorityCoefficients[.high] == nil)
        #expect(state.coefficientConfig.dueCoefficient == nil)
      }
    }
  }

  /// FU-06 fold parity against real Postgres: a `[delete X, create X]` log where
  /// X was never created records a *terminal* tombstone, so the later create is
  /// ignored and X stays dead — matching ``SharedMutations/WorldState``. Folded
  /// straight through ``PostgresMutationStore/materializeDirect(_:)`` because the
  /// append path would reject the delete-against-unknown as `unknownEntity`
  /// before this materialization branch could run. Fresh random id so this
  /// re-runs against a dirty DB.
  @Test("Postgres: delete before create is terminal (fold parity, FU-06)")
  func deleteBeforeCreateIsTerminal() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let action = Action(id: EntityID<Action>(rawValue: UUID()), title: "never was \(UUID())")
        try await store.materializeDirect(
          .deleteAction(action.id, id: EntityID<Mutation>(rawValue: UUID()))
        )
        try await store.materializeDirect(.create(action, id: EntityID<Mutation>(rawValue: UUID())))

        #expect(try await store.materializedAction(id: action.id) == nil)
      }
    }
  }

  // MARK: Field-content coverage for the five new entities (DO-53/DO-52/DO-51)

  // The hand-written SQL in `upsertTag`/`upsertTagMembership`/`upsertEnergyOption`/
  // `upsertBlocksLink`/`upsertRelatesToLink` (PostgresMutationStore.swift) had no
  // test reading the actual `tags`/`tag_memberships`/`energy_options`/
  // `blocks_links`/`relates_to_links` columns back out: the server's pull path
  // serves the raw `mutation_log` JSON verbatim and never queries these
  // projection tables, and no `materializedTag(id:)`-style protocol accessor
  // exists (nothing in production reads one yet). These tests query the columns
  // directly — the same tables `upsertX`/`applyXField` actually write — so a
  // wrong column, a broken `WHERE tombstoned = false` guard, or wrong JSONB
  // endpoint encoding would fail here even though it's invisible to every other
  // test in this file (which all read back through the reference `WorldState`
  // fold of the pulled log, not through Postgres's own materialization).

  @Test("Postgres: tag field content (name, coefficient) round-trips through the tags table")
  func postgresTagFieldContentRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // A genuinely random id (not `.generate()`, which under this suite's
        // `withFrozenClock` incrementing UUID generator would be
        // deterministic and collide with this same test's own row from a
        // prior run against a dirty DB) — see the other Postgres tests'
        // "fresh random id" convention.
        let tag = SharedModels.Tag(
          id: EntityID<SharedModels.Tag>(rawValue: UUID()),
          name: "@errands \(UUID())",
          coefficient: 1.5
        )
        _ = try await store.append(.create(tag, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .setTagFields(
            tag.id,
            [.tagName("@renamed \(UUID())"), .tagCoefficient(2.5)],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )

        let rows = try await client.query(
          "SELECT name, coefficient, tombstoned FROM tags WHERE id = \(tag.id.rawValue)",
          logger: Self.logger
        )
        var fetched: (name: String, coefficient: Double, tombstoned: Bool)?
        for try await row in rows { fetched = try row.decode((String, Double, Bool).self) }
        let (name, coefficient, tombstoned) = try #require(fetched)
        #expect(name.hasPrefix("@renamed"))
        #expect(coefficient == 2.5)
        #expect(tombstoned == false)

        _ = try await store.append(.deleteTag(tag.id, id: EntityID<Mutation>(rawValue: UUID())))
        let afterDelete = try await client.query(
          "SELECT tombstoned FROM tags WHERE id = \(tag.id.rawValue)",
          logger: Self.logger
        )
        var deletedTombstoned = false
        for try await row in afterDelete { deletedTombstoned = try row.decode(Bool.self) }
        #expect(deletedTombstoned)
      }
    }
  }

  @Test("Postgres: energy-option field content (name, sortIndex) round-trips")
  func postgresEnergyOptionFieldContentRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random id — see the comment in
        // ``postgresTagFieldContentRoundTrips()``.
        let option = EnergyOption(
          id: EntityID<EnergyOption>(rawValue: UUID()),
          name: "High \(UUID())",
          sortIndex: 3
        )
        _ = try await store.append(.create(option, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .setEnergyOptionFields(
            option.id,
            [.energyOptionName("Peak \(UUID())"), .energyOptionSortIndex(9)],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )

        let rows = try await client.query(
          "SELECT name, sort_index, tombstoned FROM energy_options WHERE id = \(option.id.rawValue)",
          logger: Self.logger
        )
        var fetched: (name: String, sortIndex: Int64, tombstoned: Bool)?
        for try await row in rows { fetched = try row.decode((String, Int64, Bool).self) }
        let (name, sortIndex, tombstoned) = try #require(fetched)
        #expect(name.hasPrefix("Peak"))
        #expect(sortIndex == 9)
        #expect(tombstoned == false)

        _ = try await store.append(
          .deleteEnergyOption(option.id, id: EntityID<Mutation>(rawValue: UUID()))
        )
        let afterDelete = try await client.query(
          "SELECT tombstoned FROM energy_options WHERE id = \(option.id.rawValue)",
          logger: Self.logger
        )
        var deletedTombstoned = false
        for try await row in afterDelete { deletedTombstoned = try row.decode(Bool.self) }
        #expect(deletedTombstoned)
      }
    }
  }

  /// DO-27's live round-trip: the three review fields — including the `jsonb`
  /// checklist array — survive a real Postgres write-then-read on both Project
  /// and Area, decoded back through ``PostgresMutationStore/decodeProject(_:)``/
  /// ``decodeArea(_:)`` (the read path the SQL folds' parity depends on).
  @Test("Postgres: review fields (checklist, frequency, date) round-trip on project and area")
  func postgresReviewFieldsRoundTrip() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()
    let due = Date(timeIntervalSince1970: 7_000)

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random ids — see the comment in
        // ``postgresTagFieldContentRoundTrips()``.
        let project = Project(
          id: EntityID<Project>(rawValue: UUID()),
          title: "Reviewable \(UUID())"
        )
        let area = Area(id: EntityID<Area>(rawValue: UUID()), title: "Reviewable \(UUID())")
        _ = try await store.append(.create(project, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(area, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .setProjectFields(
            project.id,
            [
              .projectReviewChecklist(["Still worth doing?", "Next action?"]),
              .projectReviewFrequency(.quarterly), .projectReviewDate(due),
            ],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )
        _ = try await store.append(
          .setAreaFields(
            area.id,
            [
              .areaReviewChecklist(["Balanced?"]), .areaReviewFrequency(.yearly),
              .areaReviewDate(due),
            ],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )

        let fetchedProject = try #require(try await store.materializedProject(id: project.id))
        #expect(fetchedProject.reviewChecklist == ["Still worth doing?", "Next action?"])
        #expect(fetchedProject.reviewFrequency == .quarterly)
        #expect(fetchedProject.reviewDate == due)

        let fetchedArea = try #require(try await store.materializedArea(id: area.id))
        #expect(fetchedArea.reviewChecklist == ["Balanced?"])
        #expect(fetchedArea.reviewFrequency == .yearly)
        #expect(fetchedArea.reviewDate == due)

        // Clearing the nullable fields reads back as nil; the checklist stays.
        _ = try await store.append(
          .setProjectFields(
            project.id,
            [.projectReviewFrequency(nil), .projectReviewDate(nil)],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )
        let cleared = try #require(try await store.materializedProject(id: project.id))
        #expect(cleared.reviewFrequency == nil)
        #expect(cleared.reviewDate == nil)
        #expect(cleared.reviewChecklist == ["Still worth doing?", "Next action?"])
      }
    }
  }

  @Test("Postgres: notes persist, update, and clear on action, project, and area")
  func postgresNotesRoundTrip() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()
    try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
      client in
      try await MigrationRunner.migrate(client: client, logger: Self.logger)
      let store = PostgresMutationStore(client: client, logger: Self.logger)
      let action = Action(id: EntityID(rawValue: UUID()), title: "Notes action", notes: "initial")
      let project = Project(
        id: EntityID(rawValue: UUID()),
        title: "Notes project",
        notes: "initial"
      )
      let area = Area(id: EntityID(rawValue: UUID()), title: "Notes area", notes: "initial")
      _ = try await store.append(.create(action, id: EntityID(rawValue: UUID())))
      _ = try await store.append(.create(project, id: EntityID(rawValue: UUID())))
      _ = try await store.append(.create(area, id: EntityID(rawValue: UUID())))
      _ = try await store.append(
        .setActionFields(action.id, [.notes("updated")], id: EntityID(rawValue: UUID()))
      )
      _ = try await store.append(
        .setProjectFields(project.id, [.projectNotes(nil)], id: EntityID(rawValue: UUID()))
      )
      _ = try await store.append(
        .setAreaFields(area.id, [.areaNotes("updated")], id: EntityID(rawValue: UUID()))
      )
      #expect(try await store.materializedAction(id: action.id)?.notes == "updated")
      #expect(try await store.materializedProject(id: project.id)?.notes == nil)
      #expect(try await store.materializedArea(id: area.id)?.notes == "updated")
    }
  }

  /// DO-35's live round-trip: proves the embedded ``ViewSpec/ViewSpec`` — not
  /// just scalar columns — survives a real Postgres `jsonb` round-trip
  /// byte-for-byte (decoded back through ``JSONDecoder/whatDo``, mirroring
  /// how `mutations(since:)` decodes every payload column). `sort_index`,
  /// `is_seeded`, and the tombstone lifecycle are covered the same way the
  /// tag/energy-option Postgres tests cover their own scalar columns.
  @Test(
    "Postgres: preset field content (name, view, sortIndex) round-trips through the presets table"
  ) func postgresPresetFieldContentRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random id — see the comment in
        // ``postgresTagFieldContentRoundTrips()``.
        let preset = Preset(
          id: EntityID<Preset>(rawValue: UUID()),
          name: "Today \(UUID())",
          view: .today,
          sortIndex: 0,
          isSeeded: true
        )
        _ = try await store.append(.create(preset, id: EntityID<Mutation>(rawValue: UUID())))

        let newView = ViewSpec(
          filter: ViewFilter(match: .any, conditions: [.due(.isOnOrBefore(.today))]),
          includeInbox: false,
          limit: .top(5)
        )
        _ = try await store.append(
          .setPresetFields(
            preset.id,
            [.presetName("Renamed \(UUID())"), .presetView(newView), .presetSortIndex(7)],
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )

        let rows = try await client.query(
          "SELECT name, view::text, sort_index, is_seeded, tombstoned FROM presets WHERE id = \(preset.id.rawValue)",
          logger: Self.logger
        )
        var fetched:
          (name: String, view: String, sortIndex: Int64, isSeeded: Bool, tombstoned: Bool)?
        for try await row in rows {
          fetched = try row.decode((String, String, Int64, Bool, Bool).self)
        }
        let (name, viewJSON, sortIndex, isSeeded, tombstoned) = try #require(fetched)
        #expect(name.hasPrefix("Renamed"))
        #expect(sortIndex == 7)
        #expect(isSeeded)
        #expect(tombstoned == false)
        let decodedView = try JSONDecoder.whatDo.decode(ViewSpec.self, from: Data(viewJSON.utf8))
        #expect(decodedView == newView)

        _ = try await store.append(
          .deletePreset(preset.id, id: EntityID<Mutation>(rawValue: UUID()))
        )
        let afterDelete = try await client.query(
          "SELECT tombstoned FROM presets WHERE id = \(preset.id.rawValue)",
          logger: Self.logger
        )
        var deletedTombstoned = false
        for try await row in afterDelete { deletedTombstoned = try row.decode(Bool.self) }
        #expect(deletedTombstoned)
      }
    }
  }

  /// The fold-parity regression for the DO-114 offline-seed clobber, at the
  /// Postgres layer: unlike the OR-set kinds above (which overwrite a live
  /// duplicate id), a **keyed** kind's duplicate create at a live id must
  /// *no-op* under `ON CONFLICT (id) DO NOTHING` — first-create-wins — so a
  /// user rename applied between the two creates is never reset to the shipped
  /// default. Preset stands in for all six keyed kinds; they share the clause.
  @Test(
    "Postgres: a duplicate default create for a live preset id no-ops, keeping a rename (DO-114)"
  ) func postgresCreateOnLivePresetIsNoOp() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random id — see the comment in
        // ``postgresTagFieldContentRoundTrips()``.
        let id = EntityID<Preset>(rawValue: UUID())
        let shippedDefault = Preset(
          id: id,
          name: "Today \(UUID())",
          view: .today,
          sortIndex: 0,
          isSeeded: true
        )
        let renamed = "My Today \(UUID())"

        // The account's seeded Today, since renamed by the user.
        _ = try await store.append(
          .create(shippedDefault, id: EntityID<Mutation>(rawValue: UUID()))
        )
        _ = try await store.append(
          .setPresetFields(id, [.presetName(renamed)], id: EntityID<Mutation>(rawValue: UUID()))
        )

        // An offline device's duplicate default create at the same well-known
        // id, later in the total order. Validation accepts a create at a live
        // id (it never rejected one — a reject would roll back the seeder), and
        // `DO NOTHING` folds it as a no-op. The old `DO UPDATE … WHERE
        // tombstoned = false` would have reset `name` to the shipped default
        // here — that is the clobber this fixes.
        let duplicate = Preset(
          id: id,
          name: shippedDefault.name,
          view: .today,
          sortIndex: 0,
          isSeeded: true
        )
        _ = try await store.append(.create(duplicate, id: EntityID<Mutation>(rawValue: UUID())))

        let rows = try await client.query(
          "SELECT name FROM presets WHERE id = \(id.rawValue)",
          logger: Self.logger
        )
        var name: String?
        for try await row in rows { name = try row.decode(String.self) }
        #expect(name == renamed)

        // The reference fold agrees: first create at a live id wins, rename survives.
        let reference = WorldState.materialize([
          .create(shippedDefault), .setPresetFields(id, [.presetName(renamed)]), .create(duplicate),
        ])
        #expect(reference.presets[id]?.name == renamed)
      }
    }
  }

  /// Also the fold-parity regression for finding #1 (DO-53): a *second* create
  /// landing at the same **live** membership id must overwrite the row (last
  /// write wins, matching `WorldState`/`DatabaseClient`), not silently keep the
  /// first row's payload (the bug: `ON CONFLICT (id) DO NOTHING`). And,
  /// separately, a tombstoned row must stay dead even under the new `DO UPDATE`
  /// — the `WHERE tag_memberships.tombstoned = false` guard is what keeps a
  /// live-duplicate overwrite from also resurrecting a terminal tombstone.
  @Test("Postgres: tag-membership field content round-trips; a live duplicate id overwrites")
  func postgresTagMembershipFieldContentRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let actionOne = Action(id: EntityID<Action>(rawValue: UUID()), title: "one \(UUID())")
        let actionTwo = Action(id: EntityID<Action>(rawValue: UUID()), title: "two \(UUID())")
        let tagOne = SharedModels.Tag(
          id: EntityID<SharedModels.Tag>(rawValue: UUID()),
          name: "tag one \(UUID())"
        )
        let tagTwo = SharedModels.Tag(
          id: EntityID<SharedModels.Tag>(rawValue: UUID()),
          name: "tag two \(UUID())"
        )
        _ = try await store.append(.create(actionOne, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(actionTwo, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(tagOne, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(tagTwo, id: EntityID<Mutation>(rawValue: UUID())))

        // A colliding id: the first create lands normally, then a second
        // create at the *identical* membership id (a UUID collision, or a
        // future non-deduped retry path) must overwrite — not be silently
        // dropped. `EntityID.generate()` is deliberately *not* used here: it
        // goes through this suite's `withFrozenClock` incrementing UUID
        // generator, which would mint the same deterministic id on every
        // re-run against a dirty DB and collide with this same test's own
        // tombstoned row from a prior run.
        let sharedID = EntityID<TagMembership>(rawValue: UUID())
        let first = TagMembership(id: sharedID, actionID: actionOne.id, tagID: tagOne.id)
        let second = TagMembership(id: sharedID, actionID: actionTwo.id, tagID: tagTwo.id)
        _ = try await store.append(.create(first, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(second, id: EntityID<Mutation>(rawValue: UUID())))

        let rows = try await client.query(
          "SELECT action_id, tag_id, tombstoned FROM tag_memberships WHERE id = \(sharedID.rawValue)",
          logger: Self.logger
        )
        var fetched: (actionID: UUID, tagID: UUID, tombstoned: Bool)?
        for try await row in rows { fetched = try row.decode((UUID, UUID, Bool).self) }
        let (actionID, tagID, tombstoned) = try #require(fetched)
        #expect(actionID == actionTwo.id.rawValue)
        #expect(tagID == tagTwo.id.rawValue)
        #expect(tombstoned == false)
        // The reference fold agrees: last create at a live id wins.
        let reference = WorldState.materialize([.create(first), .create(second)])
        #expect(reference.tagMemberships[sharedID]?.actionID == actionTwo.id)
        #expect(reference.tagMemberships[sharedID]?.tagID == tagTwo.id)

        // Tombstone terminality survives the new overwrite-on-live path: once
        // dead, a later create must not resurrect it (the `WHERE tombstoned =
        // false` guard on the `DO UPDATE`, not just `ON CONFLICT` itself). The
        // append path would reject this recreate as `tombstonedReference`
        // before it ever reached the SQL (validation runs first), so this goes
        // through `materializeDirect` — the same test seam
        // ``deleteBeforeCreateIsTerminal()`` uses — to actually exercise the
        // guard clause on the upsert itself.
        _ = try await store.append(
          .deleteTagMembership(sharedID, id: EntityID<Mutation>(rawValue: UUID()))
        )
        let third = TagMembership(id: sharedID, actionID: actionOne.id, tagID: tagOne.id)
        try await store.materializeDirect(.create(third, id: EntityID<Mutation>(rawValue: UUID())))
        let afterRecreate = try await client.query(
          "SELECT tombstoned FROM tag_memberships WHERE id = \(sharedID.rawValue)",
          logger: Self.logger
        )
        var stillTombstoned = false
        for try await row in afterRecreate { stillTombstoned = try row.decode(Bool.self) }
        #expect(stillTombstoned)
      }
    }
  }

  /// Field-content coverage plus finding #1's fold-parity regression for
  /// blocks links — mirroring
  /// ``postgresTagMembershipFieldContentRoundTrips()``.
  @Test("Postgres: blocks-link field content round-trips; a live duplicate id overwrites")
  func postgresBlocksLinkFieldContentRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let projectOne = Project(id: EntityID<Project>(rawValue: UUID()), title: "p1 \(UUID())")
        let projectTwo = Project(id: EntityID<Project>(rawValue: UUID()), title: "p2 \(UUID())")
        let actionOne = Action(id: EntityID<Action>(rawValue: UUID()), title: "a1 \(UUID())")
        let actionTwo = Action(id: EntityID<Action>(rawValue: UUID()), title: "a2 \(UUID())")
        _ = try await store.append(.create(projectOne, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(projectTwo, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(actionOne, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(actionTwo, id: EntityID<Mutation>(rawValue: UUID())))

        // See ``postgresTagMembershipFieldContentRoundTrips()`` for why this
        // is a real random id, not `.generate()`.
        let sharedID = EntityID<BlocksLink>(rawValue: UUID())
        let first = BlocksLink(
          id: sharedID,
          from: .project(projectOne.id),
          to: .action(actionOne.id)
        )
        let second = BlocksLink(
          id: sharedID,
          from: .project(projectTwo.id),
          to: .action(actionTwo.id)
        )
        _ = try await store.append(.create(first, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(second, id: EntityID<Mutation>(rawValue: UUID())))

        let rows = try await client.query(
          """
          SELECT from_endpoint::text, to_endpoint::text, tombstoned FROM blocks_links
          WHERE id = \(sharedID.rawValue)
          """,
          logger: Self.logger
        )
        var fetched: (fromText: String, toText: String, tombstoned: Bool)?
        for try await row in rows { fetched = try row.decode((String, String, Bool).self) }
        let (fromText, toText, tombstoned) = try #require(fetched)
        let from: BlocksEndpoint? = try PostgresMutationStore.decodeJSONB(
          fromText,
          context: "blocks link from"
        )
        let to: BlocksEndpoint? = try PostgresMutationStore.decodeJSONB(
          toText,
          context: "blocks link to"
        )
        #expect(from == .project(projectTwo.id))
        #expect(to == .action(actionTwo.id))
        #expect(tombstoned == false)
        let reference = WorldState.materialize([.create(first), .create(second)])
        #expect(reference.blocksLinks[sharedID]?.from == .project(projectTwo.id))
        #expect(reference.blocksLinks[sharedID]?.to == .action(actionTwo.id))

        // See ``postgresTagMembershipFieldContentRoundTrips()`` for why this
        // recreate goes through `materializeDirect` rather than the append
        // path.
        _ = try await store.append(
          .deleteBlocksLink(sharedID, id: EntityID<Mutation>(rawValue: UUID()))
        )
        let third = BlocksLink(
          id: sharedID,
          from: .project(projectOne.id),
          to: .action(actionOne.id)
        )
        try await store.materializeDirect(.create(third, id: EntityID<Mutation>(rawValue: UUID())))
        let afterRecreate = try await client.query(
          "SELECT tombstoned FROM blocks_links WHERE id = \(sharedID.rawValue)",
          logger: Self.logger
        )
        var stillTombstoned = false
        for try await row in afterRecreate { stillTombstoned = try row.decode(Bool.self) }
        #expect(stillTombstoned)
      }
    }
  }

  /// Field-content coverage plus finding #1's fold-parity regression for
  /// relates-to links — mirroring
  /// ``postgresBlocksLinkFieldContentRoundTrips()``.
  @Test("Postgres: relates-to-link field content round-trips; a live duplicate id overwrites")
  func postgresRelatesToLinkFieldContentRoundTrips() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let areaOne = Area(id: EntityID<Area>(rawValue: UUID()), title: "a1 \(UUID())")
        let areaTwo = Area(id: EntityID<Area>(rawValue: UUID()), title: "a2 \(UUID())")
        let projectOne = Project(id: EntityID<Project>(rawValue: UUID()), title: "p1 \(UUID())")
        let projectTwo = Project(id: EntityID<Project>(rawValue: UUID()), title: "p2 \(UUID())")
        _ = try await store.append(.create(areaOne, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(areaTwo, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(projectOne, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(projectTwo, id: EntityID<Mutation>(rawValue: UUID())))

        // See ``postgresTagMembershipFieldContentRoundTrips()`` for why this
        // is a real random id, not `.generate()`.
        let sharedID = EntityID<RelatesToLink>(rawValue: UUID())
        let first = RelatesToLink(
          id: sharedID,
          from: .area(areaOne.id),
          to: .project(projectOne.id)
        )
        let second = RelatesToLink(
          id: sharedID,
          from: .area(areaTwo.id),
          to: .project(projectTwo.id)
        )
        _ = try await store.append(.create(first, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(second, id: EntityID<Mutation>(rawValue: UUID())))

        let rows = try await client.query(
          """
          SELECT from_endpoint::text, to_endpoint::text, tombstoned FROM relates_to_links
          WHERE id = \(sharedID.rawValue)
          """,
          logger: Self.logger
        )
        var fetched: (fromText: String, toText: String, tombstoned: Bool)?
        for try await row in rows { fetched = try row.decode((String, String, Bool).self) }
        let (fromText, toText, tombstoned) = try #require(fetched)
        let from: RelatesToEndpoint? = try PostgresMutationStore.decodeJSONB(
          fromText,
          context: "relates-to link from"
        )
        let to: RelatesToEndpoint? = try PostgresMutationStore.decodeJSONB(
          toText,
          context: "relates-to link to"
        )
        #expect(from == .area(areaTwo.id))
        #expect(to == .project(projectTwo.id))
        #expect(tombstoned == false)
        let reference = WorldState.materialize([.create(first), .create(second)])
        #expect(reference.relatesToLinks[sharedID]?.from == .area(areaTwo.id))
        #expect(reference.relatesToLinks[sharedID]?.to == .project(projectTwo.id))

        // See ``postgresTagMembershipFieldContentRoundTrips()`` for why this
        // recreate goes through `materializeDirect` rather than the append
        // path.
        _ = try await store.append(
          .deleteRelatesToLink(sharedID, id: EntityID<Mutation>(rawValue: UUID()))
        )
        let third = RelatesToLink(
          id: sharedID,
          from: .area(areaOne.id),
          to: .project(projectOne.id)
        )
        try await store.materializeDirect(.create(third, id: EntityID<Mutation>(rawValue: UUID())))
        let afterRecreate = try await client.query(
          "SELECT tombstoned FROM relates_to_links WHERE id = \(sharedID.rawValue)",
          logger: Self.logger
        )
        var stillTombstoned = false
        for try await row in afterRecreate { stillTombstoned = try row.decode(Bool.self) }
        #expect(stillTombstoned)
      }
    }
  }

  /// The real-Postgres analogue of the in-memory reject-path tests (JB-260): a
  /// push batch with one mutation referencing a tombstoned entity comes back
  /// with that mutation rejected and a reason, while a valid mutation
  /// elsewhere in the same batch still lands and the tombstoned row stays
  /// tombstoned (never resurrected, never corrupted).
  @Test(
    "Postgres: appendBatch rejects a write against a tombstoned entity, without corrupting state"
  ) func rejectsTombstonedReference() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random ids so this re-runs against a dirty DB.
        let doomed = Action(id: EntityID<Action>(rawValue: UUID()), title: "doomed \(UUID())")
        let known = Action(id: EntityID<Action>(rawValue: UUID()), title: "known \(UUID())")
        _ = try await store.append(.create(doomed, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(known, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .deleteAction(doomed.id, id: EntityID<Mutation>(rawValue: UUID()))
        )

        let staleRename = Mutation.setActionFields(
          doomed.id,
          [.title("too late")],
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let validRename = Mutation.setActionFields(
          known.id,
          [.title("renamed \(UUID())")],
          id: EntityID<Mutation>(rawValue: UUID())
        )

        let result = try await store.appendBatch([staleRename, validRename])
        #expect(result.accepted.map(\.id) == [validRename.id])
        #expect(
          result.rejected == [RejectedAppend(id: staleRename.id, reason: .tombstonedReference)]
        )

        #expect(try await store.materializedAction(id: doomed.id) == nil)
        let renamed = try #require(try await store.materializedAction(id: known.id))
        guard case .setFields(let changes) = validRename.operation,
          case .title(let expected) = changes[0]
        else {
          Issue.record("expected a title setFields")
          return
        }
        #expect(renamed.title == expected)
      }
    }
  }

  /// FU-02 against real Postgres: a create/setFields whose *resulting parent* is
  /// a tombstoned project is rejected as `.tombstonedReference` (re-parenting
  /// under a deleted subtree, PRD §8.10), and the rejected writes never touch the
  /// projection. Fresh random ids so this re-runs against a dirty DB.
  @Test("Postgres: appendBatch rejects a write whose resulting parent is a tombstoned container")
  func rejectsTombstonedParent() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let project = Project(id: EntityID<Project>(rawValue: UUID()), title: "container \(UUID())")
        let area = Area(id: EntityID<Area>(rawValue: UUID()), title: "elsewhere \(UUID())")
        _ = try await store.append(.create(project, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(area, id: EntityID<Mutation>(rawValue: UUID())))
        let sibling = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "sibling \(UUID())",
          status: .toDo,
          parent: .area(area.id)
        )
        _ = try await store.append(.create(sibling, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .deleteProject(project.id, id: EntityID<Mutation>(rawValue: UUID()))
        )

        let orphanCreate = Mutation.create(
          Action(
            id: EntityID<Action>(rawValue: UUID()),
            title: "too late \(UUID())",
            status: .toDo,
            parent: .project(project.id)
          ),
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let staleReparent = Mutation.setActionFields(
          sibling.id,
          [.parent(.project(project.id))],
          id: EntityID<Mutation>(rawValue: UUID())
        )

        let result = try await store.appendBatch([orphanCreate, staleReparent])
        #expect(result.accepted.isEmpty)
        #expect(
          result.rejected == [
            RejectedAppend(id: orphanCreate.id, reason: .tombstonedReference),
            RejectedAppend(id: staleReparent.id, reason: .tombstonedReference),
          ]
        )
        // The sibling keeps its original parent; the doomed create never landed.
        #expect(try await store.materializedAction(id: sibling.id)?.parent == .area(area.id))
      }
    }
  }

  /// DO-87/DO-50 against real Postgres: a `blocks` edge that closes a combined
  /// containment + `blocks` cycle is rejected as `.cycle` at reconcile, as is a
  /// re-parent that closes a cycle only *through* an existing `blocks` edge —
  /// exercising the store's `liveBlocksLinks`/`containmentParentByID` prefetch
  /// against real JSONB. Fresh random ids so this re-runs against a dirty DB.
  @Test("Postgres: appendBatch rejects a combined containment + blocks cycle")
  func rejectsBlocksCycle() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Project P contains action A. A blocking P is a permanent deadlock — A
        // lives under the very project it blocks.
        let project = Project(id: EntityID<Project>(rawValue: UUID()), title: "P \(UUID())")
        let a = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "A \(UUID())",
          status: .toDo,
          parent: .project(project.id)
        )
        _ = try await store.append(.create(project, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(a, id: EntityID<Mutation>(rawValue: UUID())))

        let deadlock = Mutation.create(
          BlocksLink(
            id: EntityID<BlocksLink>(rawValue: UUID()),
            from: .action(a.id),
            to: .project(project.id)
          ),
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let result = try await store.appendBatch([deadlock])
        #expect(result.accepted.isEmpty)
        #expect(result.rejected == [RejectedAppend(id: deadlock.id, reason: .cycle)])

        // A re-parent that closes a cycle only through an existing blocks edge:
        // X blocks P (both top-level), then X is re-filed under P.
        let x = Action(id: EntityID<Action>(rawValue: UUID()), title: "X \(UUID())")
        _ = try await store.append(.create(x, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .create(
            BlocksLink(
              id: EntityID<BlocksLink>(rawValue: UUID()),
              from: .action(x.id),
              to: .project(project.id)
            ),
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )
        let reparent = Mutation.setActionFields(
          x.id,
          [.status(.toDo), .parent(.project(project.id))],
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let reparentResult = try await store.appendBatch([reparent])
        #expect(reparentResult.rejected == [RejectedAppend(id: reparent.id, reason: .cycle)])
        #expect(try await store.materializedAction(id: x.id)?.parent == nil)
      }
    }
  }

  /// PRD §8.4/DO-39 against real Postgres: a project's `Done` write is refused
  /// while a grandchild action (filed under a live sub-project) is still
  /// non-terminal — exercising ``PostgresMutationStore``'s recursive
  /// `hasNonTerminalDescendant` prefetch, not just the one-level
  /// `projectHasLiveChildren` the orphan pass already covers. Cancelling only
  /// the leaf grandchild is *not* enough — the sub-project itself is still a
  /// live, non-terminal (`onHold`) descendant — so this drives the full
  /// resolution through ``SharedMutations/CascadeResolution`` (which resolves
  /// every non-terminal descendant, container and leaf alike), then lets the
  /// identical `Done` write through in the same ordered batch. Fresh random
  /// ids so this re-runs against a dirty DB.
  @Test(
    "Postgres: appendBatch rejects a project's Done while a live grandchild action is non-terminal, and accepts it once CascadeResolution has resolved the whole subtree"
  ) func rejectsTerminalWithNonTerminalDescendant() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Project -> sub-project (onHold, itself non-terminal) -> action
        // (grandchild, still To Do).
        let project = Project(id: EntityID<Project>(rawValue: UUID()), title: "P \(UUID())")
        _ = try await store.append(.create(project, id: EntityID<Mutation>(rawValue: UUID())))
        let subProject = Project(
          id: EntityID<Project>(rawValue: UUID()),
          title: "sub \(UUID())",
          parent: .project(project.id)
        )
        _ = try await store.append(.create(subProject, id: EntityID<Mutation>(rawValue: UUID())))
        let grandchild = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "leaf \(UUID())",
          status: .toDo,
          parent: .project(subProject.id)
        )
        _ = try await store.append(.create(grandchild, id: EntityID<Mutation>(rawValue: UUID())))

        let bareTerminal = Mutation.setProjectFields(
          project.id,
          [.projectStatus(.done)],
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let earlyResult = try await store.appendBatch([bareTerminal])
        #expect(
          earlyResult.rejected == [
            RejectedAppend(id: bareTerminal.id, reason: .terminalRequiresResolvedDescendants)
          ]
        )

        // Cancelling only the leaf is insufficient — confirm the sub-project's
        // own non-terminal status still blocks the parent.
        let resolveLeafOnly = Mutation.setActionFields(
          grandchild.id,
          [.status(.cancelled)],
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let stillBlockedResult = try await store.appendBatch([resolveLeafOnly, bareTerminal])
        #expect(stillBlockedResult.accepted.map(\.id) == [resolveLeafOnly.id])
        #expect(
          stillBlockedResult.rejected == [
            RejectedAppend(id: bareTerminal.id, reason: .terminalRequiresResolvedDescendants)
          ]
        )

        // CascadeResolution resolves the whole remaining subtree (the
        // sub-project too), and the identical terminal write then succeeds in
        // the same ordered batch.
        let state = WorldState.materialize([
          .create(project, sequence: 1), .create(subProject, sequence: 2),
          .setActionFields(grandchild.id, [.status(.cancelled)], sequence: 3),
        ])
        // Fresh random mutation ids, not the outer incrementing generator —
        // see the identical comment in `cascadeDeletesSubtree()`.
        var context = Context.current
        context.uuid = { UUID() }
        let resolveRemaining = Context.$current.withValue(context) {
          CascadeResolution.resolveRemainingMutations(for: .project(project.id), in: state)
        }
        #expect(resolveRemaining.count == 1)  // just the sub-project; the leaf is already terminal.

        let terminal = Mutation.setProjectFields(
          project.id,
          [.projectStatus(.done)],
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let result = try await store.appendBatch(resolveRemaining + [terminal])
        #expect(result.rejected.isEmpty)
        #expect(try await store.materializedProject(id: project.id)?.status == .done)
        #expect(try await store.materializedProject(id: subProject.id)?.status == .cancelled)
        #expect(try await store.materializedAction(id: grandchild.id)?.status == .cancelled)
      }
    }
  }

  /// PRD §8.10/DO-19 against real Postgres: ``SharedMutations/CascadeDelete``'s
  /// per-child tombstones, pushed through `appendBatch`, remove a project, its
  /// direct action, and a nested sub-project all in one push. Fresh random ids
  /// so this re-runs against a dirty DB.
  @Test("Postgres: appendBatch, fed CascadeDelete's mutations, tombstones a whole subtree")
  func cascadeDeletesSubtree() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let project = Project(id: EntityID<Project>(rawValue: UUID()), title: "P \(UUID())")
        let child = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "child \(UUID())",
          status: .toDo,
          parent: .project(project.id)
        )
        let subProject = Project(
          id: EntityID<Project>(rawValue: UUID()),
          title: "sub \(UUID())",
          status: .done,
          parent: .project(project.id)
        )
        _ = try await store.append(.create(project, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(child, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(subProject, id: EntityID<Mutation>(rawValue: UUID())))

        let state = WorldState.materialize([
          .create(project, sequence: 1), .create(child, sequence: 2),
          .create(subProject, sequence: 3),
        ])
        // Mint the cascade's own mutation ids from a genuinely random
        // generator, not the outer `withFrozenClock` incrementing one: the
        // incrementing generator is deterministic (0, 1, 2, …), and this test
        // re-runs against a dirty, persistent DB — a deterministic id would
        // collide with a leftover row from an earlier run and be silently
        // treated as an idempotent retry (no-op) rather than actually
        // tombstoning anything, exactly like every other id in this test.
        var context = Context.current
        context.uuid = { UUID() }
        let cascade = Context.$current.withValue(context) {
          CascadeDelete.mutations(deleting: .project(project.id), in: state)
        }
        #expect(cascade.count == 3)

        let result = try await store.appendBatch(cascade)
        #expect(result.rejected.isEmpty)
        #expect(result.accepted.count == 3)

        #expect(try await store.materializedProject(id: project.id) == nil)
        #expect(try await store.materializedAction(id: child.id) == nil)
        #expect(try await store.materializedProject(id: subProject.id) == nil)
      }
    }
  }

  /// DO-113's delete-side decision against real Postgres: the
  /// ``SharedMutations/ReferenceCascade`` cleanup ``SharedMutations/CascadeDelete``
  /// splices in pushes through `appendBatch` exactly like the container's own
  /// per-descendant deletes — replaying the store's log back through the
  /// reference fold shows no dangling reference. Fresh random ids so this
  /// re-runs against a dirty DB.
  @Test(
    "Postgres: appendBatch, fed CascadeDelete's mutations, also cleans up referencing tag memberships and blocks links (DO-113)"
  ) func cascadeDeleteCleansUpReferences() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let project = Project(id: EntityID<Project>(rawValue: UUID()), title: "P \(UUID())")
        let child = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "child \(UUID())",
          status: .toDo,
          parent: .project(project.id)
        )
        let tag = SharedModels.Tag(id: EntityID(rawValue: UUID()), name: "context \(UUID())")
        let membership = TagMembership(
          id: EntityID(rawValue: UUID()),
          actionID: child.id,
          tagID: tag.id
        )
        let outsider = Action(id: EntityID<Action>(rawValue: UUID()), title: "outsider \(UUID())")
        let blocks = BlocksLink(
          id: EntityID(rawValue: UUID()),
          from: .project(project.id),
          to: .action(outsider.id)
        )

        _ = try await store.append(.create(project, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(child, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(tag, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(membership, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(outsider, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(blocks, id: EntityID<Mutation>(rawValue: UUID())))

        let state = WorldState.materialize([
          .create(project, sequence: 1), .create(child, sequence: 2), .create(tag, sequence: 3),
          .create(membership, sequence: 4), .create(outsider, sequence: 5),
          .create(blocks, sequence: 6),
        ])
        var context = Context.current
        context.uuid = { UUID() }
        let cascade = Context.$current.withValue(context) {
          CascadeDelete.mutations(deleting: .project(project.id), in: state)
        }
        #expect(cascade.count == 4)

        let result = try await store.appendBatch(cascade)
        #expect(result.rejected.isEmpty)
        #expect(result.accepted.count == 4)

        #expect(try await store.materializedProject(id: project.id) == nil)
        #expect(try await store.materializedAction(id: child.id) == nil)

        // The membership and blocks-link cleanup pushed as ordinary deletes;
        // a redundant delete against either is now the idempotent no-op every
        // OR-set kind gives a second delete of an already-tombstoned row —
        // proof the first one actually landed, without a materialized-tag-
        // membership accessor on the store protocol to read back directly.
        let redundantMembershipDelete = Mutation.deleteTagMembership(
          membership.id,
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let redundantBlocksDelete = Mutation.deleteBlocksLink(
          blocks.id,
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let redundant = try await store.appendBatch([
          redundantMembershipDelete, redundantBlocksDelete,
        ])
        #expect(redundant.rejected.isEmpty)
        #expect(redundant.accepted.count == 2)
      }
    }
  }

  /// DO-113's create-side decision against real Postgres: a `createBlocksLink`
  /// naming an already-tombstoned endpoint is refused. Fresh random ids so
  /// this re-runs against a dirty DB.
  @Test(
    "Postgres: appendBatch rejects a createBlocksLink referencing a tombstoned endpoint (DO-113/DO-18)"
  ) func rejectsBlocksLinkAgainstTombstonedEndpoint() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let blocker = Project(id: EntityID<Project>(rawValue: UUID()), title: "blocker \(UUID())")
        let blocked = Action(id: EntityID<Action>(rawValue: UUID()), title: "blocked \(UUID())")
        _ = try await store.append(.create(blocker, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(.create(blocked, id: EntityID<Mutation>(rawValue: UUID())))
        _ = try await store.append(
          .deleteProject(blocker.id, id: EntityID<Mutation>(rawValue: UUID()))
        )

        let link = BlocksLink(
          id: EntityID(rawValue: UUID()),
          from: .project(blocker.id),
          to: .action(blocked.id)
        )
        let create = Mutation.create(link, id: EntityID<Mutation>(rawValue: UUID()))
        let result = try await store.appendBatch([create])
        #expect(result.rejected == [RejectedAppend(id: create.id, reason: .tombstonedReference)])
        #expect(result.accepted.isEmpty)
      }
    }
  }

  /// FU-02 absent half against real Postgres: a create/setFields whose resulting
  /// parent references a project that was *never created* (the folder reports it
  /// `.unknown`, not tombstoned) is rejected as `.tombstonedReference` under the
  /// server's authoritative `rejectAbsentParent`, and never touches the
  /// projection. Fresh random ids so this re-runs against a dirty DB.
  @Test("Postgres: appendBatch rejects a write whose resulting parent was never created")
  func rejectsAbsentParent() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        let area = Area(id: EntityID<Area>(rawValue: UUID()), title: "elsewhere \(UUID())")
        _ = try await store.append(.create(area, id: EntityID<Mutation>(rawValue: UUID())))
        let sibling = Action(
          id: EntityID<Action>(rawValue: UUID()),
          title: "sibling \(UUID())",
          status: .toDo,
          parent: .area(area.id)
        )
        _ = try await store.append(.create(sibling, id: EntityID<Mutation>(rawValue: UUID())))

        // `phantom` is never created — the server has never seen it.
        let phantom = EntityID<Project>(rawValue: UUID())
        let orphanCreate = Mutation.create(
          Action(
            id: EntityID<Action>(rawValue: UUID()),
            title: "orphan \(UUID())",
            status: .toDo,
            parent: .project(phantom)
          ),
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let staleReparent = Mutation.setActionFields(
          sibling.id,
          [.parent(.project(phantom))],
          id: EntityID<Mutation>(rawValue: UUID())
        )

        let result = try await store.appendBatch([orphanCreate, staleReparent])
        #expect(result.accepted.isEmpty)
        #expect(
          result.rejected == [
            RejectedAppend(id: orphanCreate.id, reason: .tombstonedReference),
            RejectedAppend(id: staleReparent.id, reason: .tombstonedReference),
          ]
        )
        // The sibling keeps its original parent; the doomed create never landed.
        #expect(try await store.materializedAction(id: sibling.id)?.parent == .area(area.id))
      }
    }
  }

  /// FU-08 against real Postgres, mirroring
  /// ``ServerDatabaseTests/appendBatchRejectsConvertIntoTombstonedDestination()``:
  /// a project once lived (and died) at the UUID a live action now occupies;
  /// converting that action into a project must be refused as a tombstoned
  /// reference, never silently sequenced and dropped by materialization.
  @Test(
    "Postgres: appendBatch rejects a convertToProject whose destination id is a tombstoned project"
  ) func rejectsConvertIntoTombstonedDestination() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random shared id so this re-runs against a dirty DB.
        let sharedID = UUID()
        let doomedProjectID = EntityID<Project>(rawValue: sharedID)
        let liveActionID = EntityID<Action>(rawValue: sharedID)

        _ = try await store.append(
          .create(
            Project(id: doomedProjectID, title: "old life \(UUID())"),
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )
        _ = try await store.append(
          .deleteProject(doomedProjectID, id: EntityID<Mutation>(rawValue: UUID()))
        )
        _ = try await store.append(
          .create(
            Action(id: liveActionID, title: "still an action \(UUID())"),
            id: EntityID<Mutation>(rawValue: UUID())
          )
        )

        let convert = Mutation.convertToProject(
          liveActionID,
          id: EntityID<Mutation>(rawValue: UUID())
        )
        let result = try await store.appendBatch([convert])
        #expect(result.accepted.isEmpty)
        #expect(result.rejected == [RejectedAppend(id: convert.id, reason: .tombstonedReference)])

        #expect(try await store.materializedAction(id: liveActionID) != nil)
        #expect(try await store.materializedProject(id: doomedProjectID) == nil)
      }
    }
  }

  // MARK: Convert fold parity with WorldState (§8.4, FU-07)

  // The Postgres convert folds (`convertActionToProject` /
  // `convertProjectToAction`, PostgresMutationStore.swift:~520) are hand-copied
  // from the reference `WorldState` fold, including their
  // destination-tombstone-is-terminal guards. This is the *only* place they get
  // separate coverage: the in-memory store reuses `WorldState`, so an in-memory
  // convert test would check the oracle against itself. Each test folds a convert
  // log straight through `materializeDirect` (→ the static `materialize`),
  // bypassing the append path's validation — which rejects some awkward-but-legal
  // convert logs upstream — then asserts the entity at the (single, shared) id
  // agrees with `WorldState.materialize` of the identical list.

  /// Fold `buildLog().mutations` through the Postgres materializer, then assert
  /// the action and project at `buildLog().id` each agree with the `WorldState`
  /// oracle. Per-id (not whole-table) so it stays correct against the shared,
  /// dirty DB; `buildLog` runs under the frozen clock so mutation ids ascend in
  /// construction order (matching the oracle's total order) while entity ids stay
  /// freshly random per run for re-runnability.
  private func expectPostgresConvertFoldMatchesWorldState(
    _ buildLog: () -> (mutations: [Mutation], id: UUID)
  ) async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()
    try await ServerDatabaseTests.withFrozenClock {
      let log = buildLog()
      let actionID = EntityID<Action>(rawValue: log.id)
      let projectID = EntityID<Project>(rawValue: log.id)
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)
        for mutation in log.mutations { try await store.materializeDirect(mutation) }

        let world = WorldState.materialize(log.mutations)
        #expect(try await store.materializedAction(id: actionID) == world.actions[actionID])
        #expect(try await store.materializedProject(id: projectID) == world.projects[projectID])
      }
    }
  }

  @Test("Postgres: convertToProject folds an action into a project (fold parity, FU-07)")
  func convertActionToProjectFoldParity() async throws {
    try await expectPostgresConvertFoldMatchesWorldState {
      let id = UUID()
      let action = Action(id: EntityID<Action>(rawValue: id), title: "convert me")
      return ([.create(action), .convertToProject(action.id)], id)
    }
  }

  @Test("Postgres: convertToAction folds a project into an action (fold parity, FU-07)")
  func convertProjectToActionFoldParity() async throws {
    try await expectPostgresConvertFoldMatchesWorldState {
      let id = UUID()
      let project = Project(id: EntityID<Project>(rawValue: id), title: "convert me")
      return ([.create(project), .convertToAction(project.id)], id)
    }
  }

  @Test("Postgres: convertToProject into a tombstoned project id is terminal (fold parity, FU-07)")
  func convertActionIntoTombstonedProjectFoldParity() async throws {
    // A project once lived (and died) at the UUID a live action now occupies. The
    // destination-kind tombstone is terminal (PostgresMutationStore.swift:537), so
    // the convert is dropped and the entity stays a live action.
    try await expectPostgresConvertFoldMatchesWorldState {
      let id = UUID()
      let projectID = EntityID<Project>(rawValue: id)
      let actionID = EntityID<Action>(rawValue: id)
      return (
        [
          .create(Project(id: projectID, title: "old life")), .deleteProject(projectID),
          .create(Action(id: actionID, title: "still an action")), .convertToProject(actionID),
        ], id
      )
    }
  }

  @Test("Postgres: convertToAction into a tombstoned action id is terminal (fold parity, FU-07)")
  func convertProjectIntoTombstonedActionFoldParity() async throws {
    // The symmetric guard (PostgresMutationStore.swift:563): an action once lived
    // and died at the UUID a live project now occupies, so converting the project
    // back into an action is dropped and it stays a live project.
    try await expectPostgresConvertFoldMatchesWorldState {
      let id = UUID()
      let actionID = EntityID<Action>(rawValue: id)
      let projectID = EntityID<Project>(rawValue: id)
      return (
        [
          .create(Action(id: actionID, title: "old life")), .deleteAction(actionID),
          .create(Project(id: projectID, title: "still a project")), .convertToAction(projectID),
        ], id
      )
    }
  }

  @Test("Postgres: a convert round-trip action -> project -> action matches WorldState (FU-07)")
  func convertRoundTripFoldParity() async throws {
    try await expectPostgresConvertFoldMatchesWorldState {
      let id = UUID()
      let action = Action(id: EntityID<Action>(rawValue: id), title: "round trip")
      return (
        [
          .create(action), .convertToProject(action.id),
          .convertToAction(EntityID<Project>(rawValue: id)),
        ], id
      )
    }
  }

  /// The real-Postgres analogue of the in-memory convergence test: concurrent
  /// `appendBatch` calls race through the connection pool. The transaction-level
  /// advisory lock serializes their sequence assignment + materialization, so the
  /// projection converges to the highest-sequence title writer — deterministic
  /// given the server order. Uses fresh random ids so it re-runs against a dirty DB.
  @Test("Postgres: concurrent appendBatch pushes converge to the log's total order")
  func concurrentConvergence() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // Fresh random ids on every mutation so this test never collides with a
        // prior run's log rows or a sibling test's ids.
        let actionID = EntityID<Action>(rawValue: UUID())
        let action = Action(id: actionID, title: "start", priority: .medium)
        let createdSeq = try #require(
          try await store.append(.create(action, id: EntityID<Mutation>(rawValue: UUID()))).sequence
        )

        // Build the racing batches up-front; only the appends race.
        let batches: [[Mutation]] = (0..<12).map { i in
          [
            Mutation.setActionFields(
              actionID,
              [.title("t-\(i)")],
              id: EntityID<Mutation>(rawValue: UUID()),
              timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(i))
            )
          ]
        }

        await withThrowingTaskGroup(of: Void.self) { group in
          for batch in batches { group.addTask { _ = try await store.appendBatch(batch) } }
          try? await group.waitForAll()
        }

        // The winner per the server's chosen total order: the highest-sequence
        // title write against this action, read straight from the ordered log.
        let tail = try await store.mutations(since: PullCursor(lastSequence: createdSeq - 1))
        let winner = try #require(
          tail.filter { $0.entityID == actionID.rawValue }.filter {
            if case .setFields = $0.operation { return true } else { return false }
          }.max { ($0.sequence ?? 0) < ($1.sequence ?? 0) }
        )
        guard case .setFields(let changes) = winner.operation,
          case .title(let winningTitle) = changes[0]
        else {
          Issue.record("expected a title setFields winner")
          return
        }

        let materialized = try #require(try await store.materializedAction(id: actionID))
        #expect(materialized.title == winningTitle)

        _ = try await store.append(
          .deleteAction(actionID, id: EntityID<Mutation>(rawValue: UUID()))
        )
      }
    }
  }

  /// JB-259: `mutations(since:)` bounds a single page at
  /// ``ServerDatabase/mutationPullPageSize`` against real Postgres, not just the
  /// in-memory store, and looping the cursor forward still recovers the full,
  /// correctly-ordered tail.
  @Test("Postgres: mutations(since:) bounds a page and a looped pull recovers the full tail")
  func pullPageIsBounded() async throws {
    let configuration = try PostgresDatabase.configurationFromEnvironment()

    try await ServerDatabaseTests.withFrozenClock {
      try await PostgresDatabase.withClient(configuration: configuration, logger: Self.logger) {
        client in
        try await MigrationRunner.migrate(client: client, logger: Self.logger)
        let store = PostgresMutationStore(client: client, logger: Self.logger)

        // A distinct action per mutation (fresh ids so this re-runs against a
        // dirty DB) means every mutation is independently visible in the log.
        let count = mutationPullPageSize + 20
        var pushed: [EntityID<Mutation>] = []
        pushed.reserveCapacity(count)
        for _ in 0..<count {
          let mutationID = EntityID<Mutation>(rawValue: UUID())
          _ = try await store.append(
            .create(
              Action(id: EntityID<Action>(rawValue: UUID()), title: "page-test", priority: .none),
              id: mutationID
            )
          )
          pushed.append(mutationID)
        }

        var cursor = PullCursor(lastSequence: 0)
        var collected: [Mutation] = []
        var pages = 0
        while true {
          let page = try await store.mutations(since: cursor)
          #expect(page.count <= mutationPullPageSize)
          if page.isEmpty { break }
          collected.append(contentsOf: page)
          cursor = PullCursor(lastSequence: page.last?.sequence)
          pages += 1
          if page.count < mutationPullPageSize { break }
        }

        // Only assert on this test's own mutations — a dirty DB may carry rows
        // from earlier runs before the cursor this test started reading from.
        let ours = collected.filter { pushed.contains($0.id) }
        #expect(pages > 1)
        #expect(ours.map(\.id) == pushed)
        #expect(zip(ours, ours.dropFirst()).allSatisfy { ($0.sequence ?? 0) < ($1.sequence ?? 0) })
      }
    }
  }
}
