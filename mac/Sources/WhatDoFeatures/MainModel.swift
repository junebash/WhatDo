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
  public private(set) var book: Book?
  /// Why the last refresh failed, shown until one works. Mutations that fail alert instead.
  public private(set) var connectionProblem: String?
  private var capturedID: Todo.ID?

  @ObservationIgnored public var onSignedOut: @MainActor () -> Void = unimplemented("MainModel.onSignedOut")
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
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

  /// Loads, then keeps up with other devices. The server doesn't push to MCP clients, so it asks every 30 seconds.
  public func task() async {
    await refresh()
    while !Task.isCancelled {
      try? await clock.sleep(for: .seconds(30))
      await refresh()
    }
  }

  public func refresh() async {
    do {
      book = try await whatDo.book()
      connectionProblem = nil
    } catch {
      handle(error, quietly: true)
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
      return handle(error)
    }
    await refresh()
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

  /// Runs a change, then reloads, also after a failure, since part of it may have gone through.
  private func perform(_ work: () async throws -> Void) async {
    do {
      try await work()
    } catch {
      handle(error)
    }
    await refresh()
  }

  private func handle(_ error: any Error, quietly: Bool = false) {
    switch error {
    case WhatDoError.signedOut: onSignedOut()
    case is CancellationError: break
    case _ where quietly: connectionProblem = error.localizedDescription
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
      TextState("Your tasks stay on the server and your other devices.")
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
