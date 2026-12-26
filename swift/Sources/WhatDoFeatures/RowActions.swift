import WhatDoCore

/// What a row offers. Its swipes, its menu and a Mac's hover buttons all show this one list.
public struct RowActions<Action: Hashable & Sendable>: Equatable, Sendable {
  /// Swiped right, to do it or bring it closer. A full swipe takes the first.
  public var leading: [Action]
  /// Swiped left, to send it away, the gentlest first. A full swipe takes the first.
  public var trailing: [Action]

  public init(leading: [Action], trailing: [Action] = []) {
    self.leading = leading
    self.trailing = trailing
  }
}

public enum TaskAction: Hashable, Sendable {
  case move(Move)
  case reopen
  // The Now card's own.
  case start
  case laterToday
  case tooBig
}

extension Todo {
  /// Done is always the full swipe right, wherever the task is. Moves that would leave it where it is aren't offered.
  public func actions(today: LocalDate) -> RowActions<TaskAction> {
    guard placement.isOpen else { return RowActions(leading: [.reopen]) }
    func offered(_ moves: [Move]) -> [TaskAction] {
      moves.filter { $0.placement(today: today) != placement }.map(TaskAction.move)
    }
    return RowActions(leading: offered([.done, .today]), trailing: offered([.tomorrow, .backlog, .drop]))
  }
}

extension MainModel.TodayScreen {
  /// The Now card's actions. While its timer runs, or when it's offered from Later, it's sent away as any row is.
  public func nowActions(_ task: Todo, today: LocalDate) -> RowActions<TaskAction> {
    if running?.id == task.id { return RowActions(leading: [.move(.done)], trailing: task.actions(today: today).trailing) }
    let leading: [TaskAction] = [.move(.done), .start]
    if fromLater?.id == task.id { return RowActions(leading: leading, trailing: task.actions(today: today).trailing) }
    return RowActions(leading: leading, trailing: [.move(.tomorrow)] + (laterAt == nil ? [] : [.laterToday]) + [.tooBig])
  }
}

public enum RoutineAction: Hashable, Sendable {
  case done
  case notDone
  case doToday
  case takeOffToday
  case putOffToTomorrow
  /// Asks how long.
  case putOff
}

extension Routine {
  public func actions(today: LocalDate) -> RowActions<RoutineAction> {
    guard !days.contains(today) else { return RowActions(leading: [.notDone]) }
    let status = status(today: today)
    // A due one is on Today by itself, so it's neither put there nor taken off by hand.
    let onToday: [RoutineAction] =
      status.isDue ? [] : isPlanned(today: today) ? [.takeOffToday] : status.backOn == nil ? [.doToday] : []
    return RowActions(
      leading: [.done] + onToday, trailing: status.isDue || status.isReady ? [.putOffToTomorrow, .putOff] : [])
  }
}

extension MainModel {
  public func perform(_ action: TaskAction, on task: Todo) async {
    switch action {
    case .move(let move):
      guard let today = book?.today else { return }
      await decide(task, move.placement(today: today))
    case .reopen: await checkboxTapped(task)
    case .start: await startButtonTapped(task)
    case .laterToday: await laterTodayButtonTapped()
    case .tooBig: setNowMode(.tooBig, for: task)
    }
  }

  /// `putOff` only asks, which is its row's to do.
  public func perform(_ action: RoutineAction, on routine: Routine) async {
    switch action {
    case .done: await log(routine)
    case .notDone: await log(routine, done: false)
    case .doToday: await planToday(routine, true)
    case .takeOffToday: await planToday(routine, false)
    case .putOffToTomorrow: await putOff(routine, days: 1)
    case .putOff: break
    }
  }
}
