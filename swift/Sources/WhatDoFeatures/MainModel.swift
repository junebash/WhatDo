import CasePaths
import Dependencies
import Foundation
import Observation
import SwiftNavigation
import WhatDoClient
import WhatDoCore

/// The signed-in app: the places in the sidebar, the capture field under them, and what they present.
@MainActor
@Observable
public final class MainModel {
  public enum Place: String, CaseIterable, Hashable, Identifiable, Sendable {
    case inbox, today, later, habits
    public var id: Self { self }
  }

  @CasePathable
  public enum Destination {
    case alert(AlertState<AlertAction>)
    case taskDetail(TaskDetailModel)
  }

  public enum AlertAction: Equatable, Sendable {
    case confirmSignOut
  }

  public var place: Place? = .today
  public var destination: Destination?
  public var captureText = ""
  /// Bound to the capture field's focus, so the model can put the cursor there.
  public var isCaptureFocused = false
  /// What this Mac has, read on its own today. Nil until the device has loaded.
  public var book: Book? {
    contents.map { contents in
      var book = Book(today: today)
      book.contents = contents
      return book
    }
  }
  /// Why changes aren't reaching the server, shown while it lasts. Changes that fail alert instead.
  public private(set) var connectionProblem: String?
  private var contents: TaskBook?
  private var today = LocalDate(year: 1970, month: 1, day: 1)
  private var capturedID: Todo.ID?

  @ObservationIgnored public var onSignedOut: @MainActor () -> Void = unimplemented("MainModel.onSignedOut")
  @ObservationIgnored @Dependency(\.calendar) private var calendar
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored @Dependency(\.date.now) private var now
  @ObservationIgnored @Dependency(\.whatDo) private var whatDo

  public init() {}

  /// The task captured last, offered "Do today" while it's still in the Inbox.
  public var capturedTask: Todo? {
    book?.tasks.first { $0.id == capturedID && $0.placement == .inbox }
  }

  public func badge(for place: Place) -> Int {
    switch place {
    case .inbox: book?.inbox.count ?? 0
    case .habits: book?.habitGroups.due.count ?? 0
    case .today, .later: 0
    }
  }

  /// Shows what this Mac has and keeps up with it as changes arrive from here and from other devices, and with the
  /// day as it turns.
  public func task() async {
    today = LocalDate(now, in: calendar)
    let dayTurns = Task { [weak self] in
      while !Task.isCancelled {
        try? await self?.clock.sleep(for: .seconds(60))
        guard let self else { return }
        let day = LocalDate(now, in: calendar)
        if day != today { today = day }
      }
    }
    defer { dayTurns.cancel() }
    let updates = await whatDo.updates()
    for await snapshot in updates {
      guard snapshot.sync != .signedOut else { return onSignedOut() }
      contents = snapshot.book
      connectionProblem =
        snapshot.sync == .offline ? "Can't reach the server. Changes are kept on this Mac and sync once it's back." : nil
    }
  }

  public func captureCommandTapped() {
    isCaptureFocused = true
  }

  public func captureSubmitted() async {
    // The field keeps focus, so a brain dump is type, Return, type, Return.
    isCaptureFocused = true
    let typed = captureText
    let (title, context) = Context.extract(typed.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !title.isEmpty else { return }
    captureText = ""
    do {
      capturedID = try await whatDo.addTask(title, context, nil)
    } catch {
      if captureText.isEmpty { captureText = typed }
      handle(error)
    }
  }

  public func doTodayButtonTapped() async {
    guard let task = capturedTask else { return }
    capturedID = nil
    await move(task, .today)
  }

  public func move(_ task: Todo, _ move: Move) async {
    guard let today = book?.today else { return }
    await perform { try await whatDo.moveTask(task.id, move.placement(today: today)) }
  }

  /// Only tasks done today are listed, and reopening one puts it back on today.
  public func checkboxTapped(_ task: Todo) async {
    await move(task, task.placement.isOpen ? .done : .today)
  }

  public func taskTapped(_ task: Todo) {
    guard let today = book?.today else { return }
    let model = withDependencies(from: self) { TaskDetailModel(task: task, today: today) }
    model.onFinish = { [weak self] changes in await self?.finishEditing(task, changes) }
    destination = .taskDetail(model)
  }

  public func didItButtonTapped(_ habit: Habit) async {
    guard let today = book?.today else { return }
    await perform { try await whatDo.logHabit(habit.id, today, false) }
  }

  /// Takes today back off a habit done today.
  public func habitUndoButtonTapped(_ habit: Habit) async {
    guard let today = book?.today else { return }
    await perform { try await whatDo.logHabit(habit.id, today, true) }
  }

  public func habitsDueButtonTapped() {
    place = .habits
  }

  public func signOutButtonTapped() {
    destination = .alert(.signOut)
  }

  public func alertButtonTapped(_ action: AlertAction?) async {
    switch action {
    case .confirmSignOut:
      await whatDo.signOut()
      onSignedOut()
    case nil:
      break
    }
  }

  private func finishEditing(_ task: Todo, _ changes: [TaskDetailModel.Change]) async {
    destination = nil
    guard !changes.isEmpty else { return }
    await perform {
      for change in changes {
        switch change {
        case .rename(let title): try await whatDo.renameTask(task.id, title)
        case .notes(let notes): try await whatDo.setNotes(task.id, notes)
        case .context(let context): try await whatDo.setContext(task.id, context)
        case .move(let placement): try await whatDo.moveTask(task.id, placement)
        }
      }
    }
  }

  /// Runs a change. The book follows from the device's next snapshot.
  private func perform(_ work: () async throws -> Void) async {
    do {
      try await work()
    } catch {
      handle(error)
    }
  }

  private func handle(_ error: any Error) {
    switch error {
    case WhatDoError.signedOut: onSignedOut()
    case is CancellationError: break
    default: destination = .alert(.failed(error))
    }
  }
}

extension AlertState where Action == MainModel.AlertAction {
  static var signOut: Self {
    AlertState {
      TextState("Sign out of WhatDo?")
    } actions: {
      ButtonState(role: .destructive, action: .confirmSignOut) { TextState("Sign Out") }
      ButtonState(role: .cancel) { TextState("Cancel") }
    } message: {
      TextState("Your tasks stay on the server and your other devices, and come back when you sign in again.")
    }
  }

  static func failed(_ error: any Error) -> Self {
    AlertState {
      TextState("That didn't go through")
    } message: {
      TextState(error.localizedDescription)
    }
  }
}
