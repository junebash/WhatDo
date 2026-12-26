import ConcurrencyExtras
import CustomDump
import Dependencies
import Foundation
import Testing
import WhatDoClient
import WhatDoCore
import WhatDoFeatures

/// The device as the models see it: a book the test changes, sent to the model as a snapshot each time.
final class FakeDevice: Sendable {
  let book: LockIsolated<TaskBook>
  private let snapshots = AsyncStream.makeStream(of: Snapshot.self)

  init(_ book: TaskBook = TaskBook()) {
    self.book = LockIsolated(book)
  }

  var updates: @Sendable () async -> AsyncStream<Snapshot> {
    { [snapshots, book] in
      snapshots.continuation.yield(Snapshot(book: book.value, sync: .upToDate))
      return snapshots.stream
    }
  }

  func change(_ sync: Snapshot.Sync = .upToDate, _ edit: (inout TaskBook) -> Void = { _ in }) {
    var changed = book.value
    edit(&changed)
    let result = changed
    book.setValue(result)
    snapshots.continuation.yield(Snapshot(book: book.value, sync: sync))
  }
}

/// Lets the model's task take what was sent to it.
@MainActor
func settle(_ done: @MainActor () -> Bool) async {
  for _ in 0..<1000 where !done() { await Task.yield() }
}

@MainActor
struct MainModelTests {
  let today = LocalDate(year: 2026, month: 1, day: 31)

  /// A dependency setup on `today`, at noon in the test's calendar.
  func onToday(_ values: inout DependencyValues) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    values.calendar = calendar
    values.date.now = today.date(in: calendar).addingTimeInterval(12 * 3600)
    values.continuousClock = TestClock()
  }

  func start(_ model: MainModel) async -> Task<Void, Never> {
    let task = Task { await model.task() }
    await settle { model.book != nil }
    return task
  }

  /// A model whose writes apply to a fake device's book, recorded in order.
  func model(_ book: TaskBook = TaskBook(), at hour: Double = 12, written: LockIsolated<[TaskEvent]>) -> (MainModel, FakeDevice) {
    let device = FakeDevice(book)
    let model = withDependencies {
      onToday(&$0)
      $0.date.now = today.date(in: $0.calendar).addingTimeInterval(hour * 3600)
      $0.uuid = .incrementing
      $0.defaultAppStorage = UserDefaults(suiteName: UUID().uuidString)!
      $0.whatDo.updates = device.updates
      $0.whatDo.write = { events in
        written.withValue { $0 += events }
        device.change { book in for event in events { book.apply(Recorded(event, at: 0)) } }
      }
    } operation: {
      MainModel()
    }
    return (model, device)
  }

  @Test func captureFilesToTheInboxWithItsContextAndOffersDoToday() async {
    let written = LockIsolated<[TaskEvent]>([])
    let (model, _) = model(written: written)
    let task = await start(model)
    defer { task.cancel() }

    model.captureText = "  Buy milk @Errands "
    await model.captureSubmitted()
    await settle { model.capturedTask != nil }
    #expect(model.captureText == "")
    #expect(model.isCaptureFocused)
    #expect(model.capturedTask?.title == "Buy milk")

    await model.doTodayButtonTapped()
    let id = Todo.ID(rawValue: "00000000-0000-0000-0000-000000000000")
    expectNoDifference(
      written.value,
      [
        .taskCreated(id: id, title: "Buy milk", placement: .inbox, context: "errands"),
        .taskMoved(id: id, to: .scheduled(today)),
      ])
    #expect(model.capturedTask == nil)

    // A lone @context narrows every place instead of capturing a task, and Undo shows everything again.
    let count = written.value.count
    model.captureText = "@Errands"
    await model.captureSubmitted()
    #expect(model.contextFilter == "errands")
    #expect(model.captureText == "")
    await model.undoButtonTapped()
    #expect(model.contextFilter == nil)
    model.captureText = "@nowhere"
    await model.captureSubmitted()
    #expect(model.contextFilter == nil)
    #expect(written.value.count == count)
  }

  @Test func undoTakesAMoveBackWithoutCountingItAsPutOff() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let task = Todo(id: "t1", title: "Taxes", placement: .scheduled(today), firstPlanned: today)
    let (model, device) = model(TaskBook(tasks: [task]), written: written)
    let running = await start(model)
    defer { running.cancel() }

    await model.move(task, .tomorrow)
    await settle { model.book?.tasks.first?.deferrals == 1 }
    guard case .offer(let offer) = model.line else { Issue.record("no undo offered"); return }
    #expect(offer.text == "Taxes → Tomorrow")
    await model.undoButtonTapped()
    await settle { model.book?.tasks.first?.placement == .scheduled(today) }
    #expect(device.book.value.tasks == [task])
    #expect(model.line == nil)
  }

  @Test func reopeningATaskCanBeUndoneAndADroppedOneIsNotFinished() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let done = Todo(id: "done", title: "Taxes", placement: .done(today), firstPlanned: today)
    let dropped = Todo(id: "dropped", title: "Gym", placement: .canceled)
    let (model, device) = model(TaskBook(tasks: [done, dropped]), written: written)
    let running = await start(model)
    defer { running.cancel() }
    func placement(_ id: Todo.ID) -> Placement? { device.book.value.tasks.first { $0.id == id }?.placement }

    await model.checkboxTapped(done)
    #expect(placement("done") == .scheduled(today))
    await model.undoButtonTapped()
    #expect(device.book.value.tasks.first { $0.id == "done" } == done)

    await model.checkboxTapped(dropped)
    #expect(placement("dropped") == .backlog)
  }

  @Test func todaysTopTaskCanBeDraggedDownAndAnotherDraggedOntoTheNowCard() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let tasks = ["a", "b", "c", "d"].map {
      Todo(id: Todo.ID(rawValue: $0), title: $0, placement: .scheduled(today), firstPlanned: today)
    }
    let (model, _) = model(TaskBook(tasks: tasks), written: written)
    let running = await start(model)
    defer { running.cancel() }
    func listed() -> [Todo] { model.todayScreen?.plan.planned ?? [] }
    func order() -> [String] { listed().map(\.id.rawValue) }
    let (a, c, d) = (tasks[0], tasks[2], tasks[3])
    #expect(model.todayScreen?.now?.id == "a")

    // The Now card's task, dropped before c, moves down there and b is up now.
    await model.dropped(a, before: c)
    await settle { order() == ["b", "a", "c", "d"] }
    #expect(order() == ["b", "a", "c", "d"])
    guard case .offer(let offer) = model.line else { Issue.record("no undo offered"); return }
    #expect(offer.text == "a moved down. Up now: b")
    await model.undoButtonTapped()
    await settle { order() == ["a", "b", "c", "d"] }
    #expect(order() == ["a", "b", "c", "d"])

    // Dropped below the last row, it goes last.
    await model.dropped(a, before: nil)
    await settle { order() == ["b", "c", "d", "a"] }
    #expect(order() == ["b", "c", "d", "a"])

    // Dropped where it already is, or onto itself, nothing is written.
    let before = written.value.count
    await model.dropped(listed()[0], before: listed()[1])
    await model.dropped(d, before: d)
    #expect(written.value.count == before)

    // Another task dropped on the card is up now; the card's own task dropped on it stays.
    await model.droppedOnNowCard(d)
    await settle { order() == ["d", "b", "c", "a"] }
    #expect(order() == ["d", "b", "c", "a"])
    let count = written.value.count
    await model.droppedOnNowCard(d)
    #expect(written.value.count == count)

    // A task of the list dropped before another takes its place; the card's task stays.
    await model.dropped(listed()[3], before: listed()[1])
    await settle { order() == ["d", "a", "b", "c"] }
    #expect(order() == ["d", "a", "b", "c"])
  }

  @Test func todayMovesThroughItsPhasesAndAChosenPhaseHoldsUntilTheDayMovesOn() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let yesterday = today.adding(days: -1)
    let leftover = Todo(id: "old", title: "Old", placement: .scheduled(yesterday), firstPlanned: yesterday)
    let planned = Todo(id: "new", title: "New", placement: .scheduled(today), firstPlanned: today)
    let (model, device) = model(TaskBook(tasks: [leftover, planned]), written: written)
    let running = await start(model)
    defer { running.cancel() }

    // Something left from yesterday to decide: the day starts with Plan, and choosing Do holds.
    #expect(model.phase == .plan)
    model.phaseTapped(.doing)
    #expect(model.phase == .doing)

    // Once it's decided, the day is in Do by itself, and Plan chosen now holds in turn.
    await model.move(leftover, to: .backlog)
    await settle { model.automaticPhase == .doing }
    model.phaseTapped(.plan)
    #expect(model.phase == .plan)

    // All to tomorrow moves what didn't happen, and Undo puts it back as it was.
    await model.allToTomorrow([planned])
    await settle { device.book.value.tasks.first { $0.id == "new" }?.placement == .scheduled(today.adding(days: 1)) }
    await model.undoButtonTapped()
    await settle { device.book.value.tasks.first { $0.id == "new" }?.placement == .scheduled(today) }
    #expect(device.book.value.tasks.first { $0.id == "new" } == planned)

    // In the evening the day wraps up, even with a leftover still undecided.
    let (evening, _) = self.model(TaskBook(tasks: [leftover, planned]), at: 19, written: written)
    let wrapping = await start(evening)
    defer { wrapping.cancel() }
    #expect(evening.phase == .wrapUp)
  }

  @Test func finishingTheThreeLeavesTheRestOfTodayInView() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let tasks = ["a", "b", "c", "d", "e", "f"].map {
      Todo(id: Todo.ID(rawValue: $0), title: $0, placement: .scheduled(today), firstPlanned: today)
    }
    let (model, _) = model(TaskBook(tasks: tasks), written: written)
    let running = await start(model)
    defer { running.cancel() }
    func shown() -> [String] { model.todayScreen?.shown.map(\.id.rawValue) ?? [] }

    // Picking the three folds the rest away.
    for task in tasks.prefix(3) { await model.pickTapped(task) }
    await settle { shown() == ["a", "b", "c"] }
    #expect(shown() == ["a", "b", "c"])

    for task in tasks.prefix(3) { await model.move(task, .done) }
    await settle { shown() == ["d", "e", "f"] }
    #expect(shown() == ["d", "e", "f"])
    #expect(model.todayScreen?.threeDone == true)

    // The day keeps its three once they're picked, even with too few tasks left to draw the line.
    await model.move(tasks[5], .tomorrow)
    await settle { shown() == ["d", "e"] }
    #expect(shown() == ["d", "e"])
    #expect(model.todayScreen?.threeDone == true)
  }

  @Test func aRowShowsItsMarkBeforeTheListsFollow() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let task = Todo(id: "t", title: "Taxes", placement: .scheduled(today), firstPlanned: today)
    let (model, _) = model(TaskBook(tasks: [task]), written: written)
    let clock = TestClock()
    await withDependencies(from: model) {
      $0.continuousClock = clock
    } operation: {
      let model = MainModel()
      let running = await start(model)
      defer { running.cancel() }

      // Written at once, while the row stays with its mark.
      await model.perform(.move(.tomorrow), on: task)
      #expect(written.value == [.taskMoved(id: "t", to: .scheduled(today.adding(days: 1)))])
      #expect(model.isMarked(task))
      #expect(model.marked(task).placement == .scheduled(today.adding(days: 1)))
      #expect(model.todayScreen?.plan.planned == [task])

      // A second swipe on it changes nothing.
      await model.perform(.move(.done), on: task)
      #expect(written.value.count == 1)

      await clock.advance(by: .seconds(1))
      await settle { model.todayScreen?.plan.planned.isEmpty == true }
      #expect(model.todayScreen?.plan.planned.isEmpty == true)
      #expect(!model.isMarked(task))
    }
  }

  @Test func aRoutineIsTickedInPlaceAndOffersOnlyWhatItsDayAllows() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let weekly = Routine.Rhythm(min: 7, max: 7)
    let due = Routine(id: "due", name: "Laundry", rhythm: weekly, days: [today.adding(days: -7)])
    let resting = Routine(id: "resting", name: "Bathroom", rhythm: weekly, days: [today.adding(days: -2)])
    let whenever = Routine(id: "whenever", name: "Read")
    let (model, _) = model(TaskBook(routines: [due, resting, whenever]), written: written)
    let running = await start(model)
    defer { running.cancel() }

    expectNoDifference(due.actions(today: today), RowActions(leading: [.done], trailing: [.putOffToTomorrow, .putOff]))
    expectNoDifference(resting.actions(today: today), RowActions(leading: [.done]))
    expectNoDifference(whenever.actions(today: today), RowActions(leading: [.done, .doToday]))

    await model.perform(.done, on: due)
    // Its row says so before the lists follow.
    #expect(model.marked(due).days.first == today)
    #expect(model.marked(due).standing(today: today).state == "Done. Back Sat, Feb 7")
    #expect(written.value == [.routineLogged(id: "due", date: today)])
  }

  @Test func aFullSwipeRightAlwaysFinishesATask() {
    for placement in [Placement.inbox, .backlog, .scheduled(today), .scheduled(today.adding(days: 4)), .waiting(today)] {
      #expect(Todo(id: "t", title: "t", placement: placement).actions(today: today).leading.first == .move(.done))
    }
    let onTomorrow = Todo(id: "t", title: "t", placement: .scheduled(today.adding(days: 1))).actions(today: today)
    expectNoDifference(onTomorrow.trailing, [.move(.backlog), .move(.drop)])
    let backlog = Todo(id: "t", title: "t", placement: .backlog).actions(today: today)
    expectNoDifference(backlog.leading, [.move(.done), .move(.today)])
    expectNoDifference(backlog.trailing, [.move(.tomorrow), .move(.drop)])
  }

  @Test func theSheetSavesAsItGoesAndAMoveClosesIt() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let task = Todo(id: "t1", title: "Call", placement: .inbox, context: "calls", notes: "555-0100")
    let (model, _) = model(TaskBook(tasks: [task]), written: written)
    let running = await start(model)
    defer { running.cancel() }

    model.taskTapped(task)
    let sheet = try #require(model.destination?[case: \.taskDetail])
    sheet.title = " Call the dentist "
    await sheet.titleCommitted()
    #expect(written.value == [.taskRenamed(id: "t1", title: "Call the dentist")])
    sheet.notes = "555-0100\n"
    await sheet.notesCommitted()
    #expect(written.value.count == 1)
    await sheet.move(to: .backlog)
    #expect(model.destination == nil)
    #expect(written.value.last == .taskMoved(id: "t1", to: .backlog))
  }

  @Test func theInboxGoesOneCardAtATimeAndADecidedCardStaysUntilNext() async throws {
    let written = LockIsolated<[TaskEvent]>([])
    let a = Todo(id: "a", title: "A", placement: .inbox), b = Todo(id: "b", title: "B", placement: .inbox)
    let (model, _) = model(TaskBook(tasks: [a, b]), written: written)
    let running = await start(model)
    defer { running.cancel() }

    #expect(model.sortQueue.current == .task(a))
    #expect(model.sortQueue.progress == "1 of 2")
    await model.cardMove(a, to: .backlog)
    await settle { model.book?.tasks.first?.placement == .backlog }
    guard case .task(let kept) = model.sortQueue.current else { Issue.record("no card"); return }
    #expect(kept.id == "a")
    model.nextCardTapped()
    #expect(model.sortQueue.current == .task(b))
    #expect(model.sortQueue.progress == "2 of 2")

    await model.cardSkipped(b)
    await settle { model.book?.tasks.last?.skips == 1 }
    #expect(model.sortQueue.current == .allSkipped(count: 1))

    // Once it's empty it says how many the round went through, and the next capture starts another.
    await model.move(b, to: .canceled)
    await settle { model.sortQueue.current == .empty }
    #expect(model.sortQueue.sorted == 2)
    await model.add("C", to: .inbox)
    await settle { model.sortQueue.current != .empty }
    #expect(model.sortQueue.progress == "1 of 1")
  }

  @Test func todayIsTheMacsOwnDay() async {
    let model = withDependencies {
      onToday(&$0)
      $0.whatDo.updates = FakeDevice().updates
    } operation: {
      MainModel()
    }
    let task = await start(model)
    defer { task.cancel() }
    #expect(model.book?.today == today)
  }

  @Test func beingOfflineShowsAProblemAndAFailedChangeShowsANotice() async {
    let device = FakeDevice()
    let model = withDependencies {
      onToday(&$0)
      $0.defaultAppStorage = UserDefaults(suiteName: UUID().uuidString)!
      $0.whatDo.updates = device.updates
      $0.uuid = .incrementing
      $0.whatDo.write = { _ in throw WhatDoError.rejected("Title too long") }
    } operation: {
      MainModel()
    }
    let task = await start(model)
    defer { task.cancel() }
    #expect(model.connectionProblem == nil)

    device.change(.offline)
    await settle { model.connectionProblem != nil }
    #expect(model.connectionProblem != nil)

    model.captureText = "Something"
    await model.captureSubmitted()
    #expect(model.notice == "Title too long")
    #expect(model.captureText == "Something")

    device.change(.upToDate)
    await settle { model.connectionProblem == nil }
    #expect(model.connectionProblem == nil)
  }
}

@MainActor
struct AppModelTests {
  @Test func goesBackToSignInWhenTheServerEndsTheSignIn() async {
    let model = withDependencies {
      $0.whatDo.server = { URL(string: "https://whatdo.example.com") }
      $0.whatDo.updates = { AsyncStream { $0.yield(Snapshot(sync: .signedOut)) } }
      $0.calendar = Calendar(identifier: .gregorian)
      $0.date.now = Date(timeIntervalSince1970: 0)
      $0.continuousClock = TestClock()
    } operation: {
      AppModel()
    }
    #expect(model.root.is(\.main))
    await model.main?.task()
    #expect(model.root.is(\.signIn))
  }

  @Test func signingInShowsTheTasks() async throws {
    let signedIn = LockIsolated<URL?>(nil)
    let model = withDependencies {
      $0.whatDo.server = { nil }
      $0.whatDo.signIn = { signedIn.setValue($0) }
    } operation: {
      AppModel()
    }
    let signIn = try #require(model.root[case: \.signIn])
    signIn.serverText = "whatdo.example.com"
    await signIn.signInButtonTapped()
    #expect(signedIn.value == URL(string: "https://whatdo.example.com"))
    #expect(model.root.is(\.main))
  }
}
