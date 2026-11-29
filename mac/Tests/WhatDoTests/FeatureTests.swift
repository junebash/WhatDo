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

@MainActor
struct MainModelTests {
  // Not the Mac's date, so a model that works out today itself gets it wrong.
  let today = LocalDate(year: 2026, month: 1, day: 31)

  @Test func captureFilesToTheInboxWithItsContextAndOffersDoToday() async {
    let calls = LockIsolated<[Call]>([])
    let book = LockIsolated(Book(today: today))
    let model = withDependencies {
      $0.whatDo.book = { book.value }
      $0.whatDo.addTask = { title, context, placement in
        calls.withValue { $0.append(.add(title, context: context, placement)) }
        book.withValue { $0.tasks.append(Todo(id: "new", title: title, placement: .inbox, context: context)) }
        return "new"
      }
      $0.whatDo.moveTask = { id, to in calls.withValue { $0.append(.move(id, to)) } }
    } operation: {
      MainModel()
    }
    await model.refresh()

    model.captureText = "  Buy milk @Errands "
    await model.captureSubmitted()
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
      $0.calendar = Calendar(identifier: .gregorian)
      $0.whatDo.book = { Book(today: today, tasks: [task]) }
      $0.whatDo.renameTask = { id, title in calls.withValue { $0.append(.rename(id, title)) } }
      $0.whatDo.setNotes = { id, notes in calls.withValue { $0.append(.notes(id, notes)) } }
      $0.whatDo.setContext = { id, context in calls.withValue { $0.append(.context(id, context)) } }
      $0.whatDo.moveTask = { id, to in calls.withValue { $0.append(.move(id, to)) } }
    } operation: {
      MainModel()
    }
    await model.refresh()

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

  @Test func aFailedChangeAlertsAndAFailedRefreshDoesNot() async {
    let model = withDependencies {
      $0.whatDo.book = { throw URLError(.notConnectedToInternet) }
      $0.whatDo.addTask = { _, _, _ in throw WhatDoError.rejected("Title too long") }
    } operation: {
      MainModel()
    }
    await model.refresh()
    #expect(model.connectionProblem != nil)
    #expect(model.destination == nil)

    model.captureText = "Something"
    await model.captureSubmitted()
    #expect(model.destination?.is(\.alert) == true)
    #expect(model.captureText == "Something")
  }
}

@MainActor
struct AppModelTests {
  @Test func goesBackToSignInWhenTheServerEndsTheSignIn() async {
    let model = withDependencies {
      $0.whatDo.server = { URL(string: "https://whatdo.example.com") }
      $0.whatDo.book = { throw WhatDoError.signedOut }
    } operation: {
      AppModel()
    }
    #expect(model.root.is(\.main))
    await model.main?.refresh()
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
