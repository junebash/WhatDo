import Testing
import WhatDoCore
import WhatDoSync
import WhatDoWire

private func entry(_ id: String, _ at: Int64, _ event: TaskEvent) -> Entry { Entry(id: id, at: at, event: event) }

private func online(_ entries: [Entry] = [], pending: [String] = [], cursor: Int64 = 0) -> Store {
  var store = Store()
  _ = store.handle(.loaded(entries: entries, pending: pending, cursor: cursor))
  _ = store.handle(.connected)
  return store
}

private func events(_ entries: [(Int64, Entry)], through: Int64) -> Store.Input {
  .received(.events(entries.map { .init(seq: $0.0, entry: $0.1) }, through: through))
}

struct StoreTests {
  let created = entry("e1", 100, .taskCreated(id: "t", title: "Old", placement: .inbox))

  @Test func anEditThatArrivesLateStillLosesToANewerOne() {
    var store = online([created, entry("e3", 300, .taskRenamed(id: "t", title: "Newest"))])
    // Written elsewhere at 200, synced after this device applied the edit at 300.
    let commands = store.handle(events([(1, entry("e2", 200, .taskRenamed(id: "t", title: "Older")))], through: 1))
    #expect(store.book.tasks.map(\.title) == ["Newest"])
    #expect(store.entries.map(\.id) == ["e1", "e2", "e3"])
    #expect(commands.contains(.bookChanged))
  }

  @Test func anEditThatArrivesLateAndIsNewerWins() {
    var store = online([created, entry("e2", 200, .taskRenamed(id: "t", title: "Older"))])
    _ = store.handle(events([(1, entry("e3", 300, .taskRenamed(id: "t", title: "Newest")))], through: 1))
    #expect(store.book.tasks.map(\.title) == ["Newest"])
  }

  @Test func anEntryDeliveredTwiceAppliesOnce() {
    var store = online([created])
    let skip = entry("s", 200, .taskSkipped(id: "t"))
    _ = store.handle(events([(1, skip)], through: 1))
    let again = store.handle(events([(1, skip)], through: 1))
    #expect(store.book.tasks.first?.skips == 1)
    #expect(!again.contains(.bookChanged))
    #expect(!again.contains { if case .save = $0 { true } else { false } })
  }

  @Test func aWriteSortsAfterEverythingSeenEvenWhenTheClockIsBehind() {
    // Another device's clock runs ahead: its rename is stamped 10_000.
    var store = online([created, entry("e2", 10_000, .taskRenamed(id: "t", title: "Theirs"))])
    let commands = store.handle(.write(.taskRenamed(id: "t", title: "Mine"), id: "e3", now: 500))
    #expect(store.book.tasks.map(\.title) == ["Mine"])
    #expect(store.entries.last?.at == 10_001)
    #expect(commands.contains(.send(.push([store.entries.last!]))))
  }

  @Test func pendingWritesGoUpAgainOnEveryConnectionUntilAcked() {
    var store = Store()
    _ = store.handle(.loaded(entries: [], pending: [], cursor: 7))
    _ = store.handle(.write(.taskCreated(id: "t", title: "Offline", placement: .inbox), id: "w", now: 100))
    #expect(store.state == .offline)

    let first = store.handle(.connected)
    let written = store.entries[0]
    #expect(first == [.send(.hello(after: 7)), .send(.push([written]))])
    _ = store.handle(.disconnected)
    #expect(store.handle(.connected) == [.send(.hello(after: 7)), .send(.push([written]))])

    #expect(store.handle(.received(.ack(["w", "unknown"]))) == [.acked(["w"])])
    #expect(store.handle(.connected) == [.send(.hello(after: 7))])
  }

  @Test func itsOwnWriteComingBackCountsAsAcked() {
    var store = online()
    _ = store.handle(.write(.taskCreated(id: "t", title: "A", placement: .inbox), id: "w", now: 100))
    let commands = store.handle(events([(4, store.entries[0])], through: 4))
    #expect(commands == [.acked(["w"]), .saveCursor(4)])
    #expect(store.pending.isEmpty)
    #expect(store.book.tasks.count == 1)
  }

  @Test func theCursorOnlyMovesForward() {
    var store = online(cursor: 9)
    #expect(store.handle(events([], through: 5)) == [])
    #expect(store.cursor == 9)
    #expect(store.handle(events([], through: 12)) == [.saveCursor(12)])
    #expect(store.state == .syncing(caughtUp: true))
  }

  @Test func aWriteMadeWhileLoadingAppliesOnTopOfWhatLoads() {
    var store = Store()
    // The clock says 50, before the stored creation at 100.
    #expect(store.handle(.write(.taskRenamed(id: "t", title: "New"), id: "w", now: 50)) == [])
    let commands = store.handle(.loaded(entries: [created], pending: [], cursor: 0))
    #expect(store.book.tasks.map(\.title) == ["New"])
    #expect(store.pending == ["w"])
    #expect(commands.contains(.save([entry("w", 101, .taskRenamed(id: "t", title: "New"))], pending: true)))
  }

  @Test func anEventThisBuildDoesNotKnowIsKeptAndPassedOnUnchanged() throws {
    let text = #"{"type":"push","events":[{"id":"x","at":5,"event":{"_tag":"TaskStarred","payload":{"id":"t","why":["a",1]}}}]}"#
    let message = try #require(Message(text))
    guard case .push(let entries) = message else { Issue.record("not a push"); return }
    #expect(entries[0].event == nil)
    #expect(message.text == text)

    var store = online([created])
    let commands = store.handle(events([(1, entries[0])], through: 1))
    #expect(store.book.tasks.map(\.title) == ["Old"])
    #expect(!commands.contains(.bookChanged))
    #expect(store.entries.count == 2)
  }

  @Test func aKnownEventThatDoesNotDecodeIsRefused() {
    #expect(Message(#"{"type":"push","events":[{"id":"x","at":5,"event":{"_tag":"TaskRenamed","payload":{"id":"t"}}}]}"#) == nil)
    #expect(Message(#"{"type":"push","events":[{"at":5,"event":{"_tag":"TaskSkipped","payload":{"id":"t"}}}]}"#) == nil)
  }

  @Test func everyEventSurvivesTheWireFormat() throws {
    let all: [TaskEvent] = [
      .taskCreated(id: "t", title: "A \"quoted\"\nline", placement: .waiting(LocalDate(year: 2026, month: 12, day: 3)),
        context: "errands", project: "p", notes: "n"),
      .taskCreated(id: "t", title: "B", placement: .inbox),
      .taskRenamed(id: "t", title: "C"),
      .taskMoved(id: "t", to: .done(LocalDate(year: 2026, month: 1, day: 2)),
        restore: .init(deferrals: 2, firstPlanned: LocalDate(year: 2025, month: 12, day: 31))),
      .taskMoved(id: "t", to: .canceled),
      .reordered(.task("t"), anchor: .task("u"), side: .after),
      .reordered(.routine("h", on: LocalDate(year: 2026, month: 3, day: 2)), anchor: .task("u"), side: .before),
      .reordered(.task("t"), anchor: .routine("h", on: LocalDate(year: 2026, month: 3, day: 2)), side: .after),
      .taskContextSet(id: "t", context: nil), .taskProjectSet(id: "t", project: "p"), .taskNotesSet(id: "t", notes: nil),
      .taskSkipped(id: "t"), .taskSkipUndone(id: "t"), .taskRestarted(id: "t"),
      .projectCreated(id: "p", name: "P"), .projectClosed(id: "p"),
      .routineCreated(id: "h", name: "H", rhythm: .init(min: 7, max: 7, times: 3)),
      .routineRenamed(id: "h", name: "I"), .routineRhythmSet(id: "h", rhythm: nil),
      .routineLogged(id: "h", date: LocalDate(year: 2026, month: 2, day: 28), undone: true),
      .routinePutOff(id: "h", putOff: .init(until: LocalDate(year: 2026, month: 3, day: 1), on: LocalDate(year: 2026, month: 2, day: 27))),
      .routinePutOff(id: "h", putOff: nil), .routineArchived(id: "h", archived: false),
      .routinePlannedOnly(id: "h", date: LocalDate(year: 2026, month: 3, day: 2)), .routinePlannedOnly(id: "h", date: nil),
      .routineDayPlanned(id: "h", date: LocalDate(year: 2026, month: 3, day: 2), planned: true),
      .routineDayPlanned(id: "h", date: LocalDate(year: 2026, month: 3, day: 2), planned: false),
      .routineDayNotesSet(id: "h", date: LocalDate(year: 2026, month: 3, day: 2), notes: "Bring a towel"),
      .routineDayNotesSet(id: "h", date: LocalDate(year: 2026, month: 3, day: 2), notes: nil),
    ]
    let sent = all.enumerated().map { entry("id\($0.offset)", Int64($0.offset), $0.element) }
    let read = try #require(Message(Message.push(sent).text))
    #expect(read == .push(sent))
  }
}
