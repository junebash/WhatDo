import ConcurrencyExtras
import CustomDump
import Dependencies
import Foundation
import Testing
import WhatDoClient
import WhatDoCore
import WhatDoFeatures

/// What the models asked the server to do, in order.
enum Call: Equatable {
  case add(String, context: String?, Placement?)
  case rename(Todo.ID, String)
  case notes(Todo.ID, String?)
  case context(Todo.ID, String?)
  case move(Todo.ID, Placement)
}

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

  @Test func captureFilesToTheInboxWithItsContextAndOffersDoToday() async {
    let calls = LockIsolated<[Call]>([])
    let device = FakeDevice()
    let model = withDependencies {
      onToday(&$0)
      $0.whatDo.updates = device.updates
      $0.whatDo.addTask = { title, context, placement in
        calls.withValue { $0.append(.add(title, context: context, placement)) }
        device.change { $0.tasks.append(Todo(id: "new", title: title, placement: .inbox, context: context)) }
        return "new"
      }
      $0.whatDo.moveTask = { id, to in calls.withValue { $0.append(.move(id, to)) } }
    } operation: {
      MainModel()
    }
    let task = await start(model)
    defer { task.cancel() }

    model.captureText = "  Buy milk @Errands "
    await model.captureSubmitted()
    await settle { model.capturedTask != nil }
    #expect(model.captureText == "")
    #expect(model.isCaptureFocused)
    #expect(model.capturedTask?.title == "Buy milk")

    await model.doTodayButtonTapped()
    expectNoDifference(
      calls.value,
      [.add("Buy milk", context: "errands", nil), .move("new", .scheduled(today))])
    #expect(model.capturedTask == nil)
  }

  @Test func sheetSavesOnlyWhatChangedBeforeMoving() async throws {
    let calls = LockIsolated<[Call]>([])
    let task = Todo(id: "t1", title: "Call", placement: .inbox, context: "calls", notes: "555-0100")
    let model = withDependencies {
      onToday(&$0)
      $0.whatDo.updates = FakeDevice(TaskBook(tasks: [task])).updates
      $0.whatDo.renameTask = { id, title in calls.withValue { $0.append(.rename(id, title)) } }
      $0.whatDo.setNotes = { id, notes in calls.withValue { $0.append(.notes(id, notes)) } }
      $0.whatDo.setContext = { id, context in calls.withValue { $0.append(.context(id, context)) } }
      $0.whatDo.moveTask = { id, to in calls.withValue { $0.append(.move(id, to)) } }
    } operation: {
      MainModel()
    }
    let running = await start(model)
    defer { running.cancel() }

    model.taskTapped(task)
    let sheet = try #require(model.destination?[case: \.taskDetail])
    sheet.title = " Call the dentist "
    sheet.context = "@Calls"
    sheet.notes = "555-0100\n"
    await sheet.moveButtonTapped(.tomorrow)

    #expect(model.destination == nil)
    expectNoDifference(
      calls.value,
      [.rename("t1", "Call the dentist"), .move("t1", .scheduled(LocalDate(year: 2026, month: 2, day: 1)))])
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

  @Test func beingOfflineShowsAProblemAndAFailedChangeAlerts() async {
    let device = FakeDevice()
    let model = withDependencies {
      onToday(&$0)
      $0.whatDo.updates = device.updates
      $0.whatDo.addTask = { _, _, _ in throw WhatDoError.rejected("Title too long") }
    } operation: {
      MainModel()
    }
    let task = await start(model)
    defer { task.cancel() }
    #expect(model.connectionProblem == nil)

    device.change(.offline)
    await settle { model.connectionProblem != nil }
    #expect(model.connectionProblem != nil)
    #expect(model.destination == nil)

    model.captureText = "Something"
    await model.captureSubmitted()
    #expect(model.destination?.is(\.alert) == true)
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
