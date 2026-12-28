/// A change the user can take back: the events that make it, the events that undo it, and what it was, for the line
/// that offers Undo. Ported from the web's src/ui/sorting.ts and the undoable writes in src/ui/atoms.ts, so every
/// device undoes a decision the same way. Writing it out for people is the app's job; `Summary` only says what
/// happened.
public struct Decision: Hashable, Sendable {
  public enum Summary: Hashable, Sendable {
    /// A task moved, to `to`.
    case moved(title: String, to: Placement)
    /// Tasks moved to the backlog, and routines taken off the day they were planned for, having no backlog to go to.
    case allToBacklog(tasks: Int, routines: Int)
    /// Passed over while sorting; it stays where it was, in the Inbox or not.
    case skipped(title: String, inInbox: Bool)
    /// The tasks picked as the day's three went first.
    case picked(count: Int)
    case upNow(title: String)
    /// The task up now moved down Today, and another is up now.
    case movedDown(title: String, upNow: String)
    /// Moved to another place in its day, with the same task still up now.
    case rearranged(title: String)
    case firstStep(String)
    case routineLogged(name: String, date: LocalDate, done: Bool)
    case routinePutOff(name: String, until: LocalDate)
    /// Planned for a day, or taken off it.
    case routinePlanned(name: String, day: LocalDate, planned: Bool)
    case routineArchived(name: String)
  }

  public var summary: Summary
  public var events: [TaskEvent]
  public var undo: [TaskEvent]

  public init(summary: Summary, events: [TaskEvent], undo: [TaskEvent]) {
    self.summary = summary
    self.events = events
    self.undo = undo
  }
}

// MARK: Tasks

extension Decision {
  /// Moves a task. Undo puts it back as it was, counts included, so taking a move back leaves no trace in how long
  /// it was put off.
  public static func move(_ task: Todo, to placement: Placement) -> Decision {
    Decision(
      summary: .moved(title: task.title, to: placement),
      events: [.taskMoved(id: task.id, to: placement)],
      undo: [putBack(task)])
  }

  /// Clears a pile in one go. Undo puts everything back where it was.
  public static func allToBacklog(_ pile: [DayItem], today: LocalDate) -> Decision {
    let decisions = pile.map { item in
      switch item {
      case .task(let task): move(task, to: .backlog)
      case .routine(let routine, let day): movePlan(routine, from: day, to: nil, today: today)
      }
    }
    let tasks = pile.count { $0.task != nil }
    return Decision(
      summary: .allToBacklog(tasks: tasks, routines: pile.count - tasks),
      events: decisions.flatMap(\.events), undo: decisions.flatMap(\.undo))
  }

  /// Passes over a task. It stays where it is, and the count of how often that happened goes up.
  public static func skip(_ task: Todo) -> Decision {
    Decision(
      summary: .skipped(title: task.title, inInbox: task.placement == .inbox),
      events: [.taskSkipped(id: task.id)],
      undo: [.taskSkipUndone(id: task.id)])
  }

  /// Puts the tasks picked as the ones that matter before the day's other tasks, in the order picked. Undo puts back
  /// the old order.
  public static func putFirst(_ picks: [Todo], in day: [DayItem]) -> Decision {
    let picked = Set(picks.map { $0.id })
    let rest = day.compactMap(\.task).filter { !picked.contains($0.id) }
    return rearrange(day, tasks: picks + rest, .picked(count: picks.count))
  }

  /// Puts a task before the day's other tasks, where Today's Now card takes it from. Undo puts back the old order.
  public static func putUpNow(_ task: Todo, in day: [DayItem]) -> Decision {
    rearrange(day, tasks: [task] + day.compactMap(\.task).filter { $0.id != task.id }, .upNow(title: task.title))
  }

  /// Moves the day's first task down to index `at` of its other tasks, so another is up now. Undo puts back the old
  /// order.
  public static func putLaterToday(_ day: [DayItem], at index: Int) -> Decision? {
    var next = day.compactMap(\.task)
    guard !next.isEmpty else { return nil }
    let task = next.removeFirst()
    next.insert(task, at: min(max(0, index), next.count))
    return rearrange(day, tasks: next, .movedDown(title: task.title, upNow: next[0].title))
  }

  /// Puts one item of a day right before `anchor`, or last without one. Nil when that's where it is.
  public static func put(_ item: DayItem, before anchor: DayItem?, in day: [DayItem]) -> Decision? {
    guard item.id != anchor?.id, let from = day.firstIndex(where: { $0.id == item.id }) else { return nil }
    var next = day
    next.remove(at: from)
    guard let at = anchor.map({ anchor in next.firstIndex { $0.id == anchor.id } }) ?? next.count, at != from else {
      return nil
    }
    /// Right by its neighbor at `index` of the others.
    func put(at index: Int) -> TaskEvent {
      index < next.count
        ? .reordered(item.id, anchor: next[index].id, side: .before)
        : .reordered(item.id, anchor: next[index - 1].id, side: .after)
    }
    let decision = (events: [put(at: at)], undo: [put(at: from)])
    next.insert(item, at: at)
    let before = day.lazy.compactMap(\.task).first
    let after = next.lazy.compactMap(\.task).first
    let summary: Summary =
      if let before, let after, before.id != after.id {
        before.id == item.task?.id ? .movedDown(title: before.title, upNow: after.title) : .upNow(title: after.title)
      } else { .rearranged(title: item.title) }
    return Decision(summary: summary, events: decision.events, undo: decision.undo)
  }

  /// Writes a first step at the top of a task's notes, where its row and the Now card show it. Undo puts back its
  /// notes.
  public static func addFirstStep(_ task: Todo, step: String) -> Decision? {
    let first = trimmed(step)
    guard !first.isEmpty else { return nil }
    return Decision(
      summary: .firstStep(first),
      events: [.taskNotesSet(id: task.id, notes: task.notes.map { "\(first)\n\($0)" } ?? first)],
      undo: [.taskNotesSet(id: task.id, notes: task.notes)])
  }

  /// Rewrites a task as the first thing to physically do. The task starts over: how long the old title was put off
  /// and how often it was skipped don't describe the new one. With `project`, the old title becomes that new
  /// project and the task its first step. Not undoable, like on the web.
  public static func rewriteAsFirstStep(_ task: Todo, title: String, project: Project.ID?) -> [TaskEvent] {
    var events: [TaskEvent] = [.taskRenamed(id: task.id, title: title), .taskRestarted(id: task.id)]
    if let project {
      events += [.projectCreated(id: project, name: task.title), .taskProjectSet(id: task.id, project: project)]
    }
    return events
  }

  private static func putBack(_ task: Todo) -> TaskEvent {
    .taskMoved(
      id: task.id, to: task.placement,
      restore: TaskEvent.Restore(deferrals: task.deferrals, firstPlanned: task.firstPlanned))
  }

  /// Puts the day's tasks in the order `tasks`, and its routines where they were, so many places from the top. Each
  /// item goes right after the one before it, so they follow each other from where the first one is.
  private static func rearrange(_ day: [DayItem], tasks: [Todo], _ summary: Summary) -> Decision {
    func arrange(_ order: [DayItem.ID]) -> [TaskEvent] {
      order.indices.dropFirst().map { .reordered(order[$0], anchor: order[$0 - 1], side: .after) }
    }
    var tasks = tasks[...]
    let next = day.map { $0.task == nil ? $0.id : .task(tasks.removeFirst().id) }
    return Decision(summary: summary, events: arrange(next), undo: arrange(day.map(\.id)))
  }
}

// MARK: Routines

extension Decision {
  /// Logs a routine on `date`, or takes the day back off when not `done`. Undo does the opposite; logging clears a
  /// put-off for good, so undoing a log puts it back.
  public static func log(_ routine: Routine, on date: LocalDate, done: Bool) -> Decision {
    var undo: [TaskEvent] = [.routineLogged(id: routine.id, date: date, undone: done)]
    if done, let putOff = routine.putOff { undo.append(.routinePutOff(id: routine.id, putOff: putOff)) }
    return Decision(
      summary: .routineLogged(name: routine.name, date: date, done: done),
      events: [.routineLogged(id: routine.id, date: date, undone: !done)],
      undo: undo)
  }

  /// Puts a routine off: it's back in `days` days. Its planned days stay.
  public static func putOff(_ routine: Routine, days: Int, today: LocalDate) -> Decision {
    let until = today.adding(days: days)
    return Decision(
      summary: .routinePutOff(name: routine.name, until: until),
      events: [.routinePutOff(id: routine.id, putOff: Routine.PutOff(until: until, on: today))],
      undo: [.routinePutOff(id: routine.id, putOff: routine.putOff)])
  }

  /// Plans a routine for a day, besides any others.
  public static func plan(_ routine: Routine, on day: LocalDate) -> Decision {
    Decision(
      summary: .routinePlanned(name: routine.name, day: day, planned: true),
      events: [.routineDayPlanned(id: routine.id, date: day, planned: true)],
      undo: [.routineDayPlanned(id: routine.id, date: day, planned: routine.isPlanned(on: day))])
  }

  /// Moves a routine planned for `day` to another, its notes with it, under any that day already has. Without another
  /// it's only taken off the day, whose notes stay. Deciding about a missed day settles the ones missed before it.
  public static func movePlan(_ routine: Routine, from day: LocalDate, to other: LocalDate?, today: LocalDate) -> Decision {
    var decision =
      other.map { plan(routine, on: $0) }
      ?? Decision(summary: .routinePlanned(name: routine.name, day: day, planned: false), events: [], undo: [])
    guard day != other else { return decision }
    let missed = routine.missedDays(today: today)
    for day in [day] + (missed.contains(day) ? missed.filter { $0 < day } : []) {
      decision.events.append(.routineDayPlanned(id: routine.id, date: day, planned: false))
      decision.undo.append(.routineDayPlanned(id: routine.id, date: day, planned: true))
    }
    if let other, let notes = routine.notes[day] {
      let there = routine.notes[other]
      decision.events += [
        .routineDayNotesSet(id: routine.id, date: other, notes: there.map { "\($0)\n\(notes)" } ?? notes),
        .routineDayNotesSet(id: routine.id, date: day, notes: nil),
      ]
      decision.undo += [
        .routineDayNotesSet(id: routine.id, date: other, notes: there),
        .routineDayNotesSet(id: routine.id, date: day, notes: notes),
      ]
    }
    return decision
  }

  /// Does today what was planned for a day ahead: the plan comes to today, then it's logged.
  public static func doEarly(_ routine: Routine, plannedFor day: LocalDate, today: LocalDate) -> Decision {
    let move = movePlan(routine, from: day, to: today, today: today)
    let log = log(routine, on: today, done: true)
    return Decision(summary: log.summary, events: move.events + log.events, undo: log.undo + move.undo)
  }

  /// Stops tracking a routine. Undo tracks it again.
  public static func archive(_ routine: Routine) -> Decision {
    Decision(
      summary: .routineArchived(name: routine.name),
      events: [.routineArchived(id: routine.id, archived: true)],
      undo: [.routineArchived(id: routine.id, archived: false)])
  }
}

/// Without leading and trailing whitespace. Here because WhatDoCore has no Foundation.
func trimmed(_ text: String) -> String {
  let scalars = text.unicodeScalars
  guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
    let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
  else { return "" }
  return String(scalars[first...last])
}
