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
  /// Off the day it's planned for.
  case unplan
  /// What's planned for one day is planned for tomorrow instead.
  case moveToTomorrow
  case putOffToTomorrow
  /// Asks how long.
  case putOff
}

extension Routine {
  /// On its row in the list of a `day` it's planned for, they're about that day's plan; elsewhere, about today's when
  /// there is one. Without a plan, one that's due or ready is put off by its rhythm.
  public func actions(today: LocalDate, on day: LocalDate? = nil) -> RowActions<RoutineAction> {
    let doneToday = days.contains(today)
    if let day, day > today {
      return RowActions(
        leading: doneToday ? [] : [.done, .doToday],
        trailing: (day == today.adding(days: 1) ? [] : [.moveToTomorrow]) + [.unplan])
    }
    guard !doneToday else { return RowActions(leading: [.notDone]) }
    if isPlanned(on: today) { return RowActions(leading: [.done], trailing: [.moveToTomorrow, .unplan]) }
    if let day, day < today { return RowActions(leading: [.done, .doToday], trailing: [.moveToTomorrow, .unplan]) }
    let status = status(today: today)
    return RowActions(
      leading: [.done] + (status.backOn == nil ? [.doToday] : []),
      trailing: status.isDue || status.isReady ? [.putOffToTomorrow, .putOff] : [])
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

  /// `day` is the one whose list the routine's row is in. `putOff` only asks, which is its row's to do.
  public func perform(_ action: RoutineAction, on routine: Routine, listedOn day: LocalDate? = nil) async {
    guard let today = book?.today else { return }
    switch action {
    case .done:
      if let day, day > today {
        await decide(routine, .doEarly(routine, plannedFor: day, today: today))
      } else {
        await log(routine)
      }
    case .notDone: await log(routine, done: false)
    case .doToday: await plan(routine, on: today, from: day)
    case .unplan: await decide(routine, .movePlan(routine, from: day ?? today, to: nil, today: today))
    case .moveToTomorrow: await plan(routine, on: today.adding(days: 1), from: day ?? today)
    case .putOffToTomorrow: await putOff(routine, days: 1)
    case .putOff: break
    }
  }
}
