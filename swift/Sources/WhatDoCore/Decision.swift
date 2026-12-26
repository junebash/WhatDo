/// A change the user can take back: the events that make it, the events that undo it, and what it was, for the line
/// that offers Undo. Ported from the web's src/ui/sorting.ts and the undoable writes in src/ui/atoms.ts, so every
/// device undoes a decision the same way. Writing it out for people is the app's job; `Summary` only says what
/// happened.
public struct Decision: Hashable, Sendable {
  public enum Summary: Hashable, Sendable {
    /// A task moved, to `to`.
    case moved(title: String, to: Placement)
    case allToBacklog(count: Int)
    /// Passed over while sorting; it stays where it was, in the Inbox or not.
    case skipped(title: String, inInbox: Bool)
    /// The tasks picked as the day's three went first.
    case picked(count: Int)
    case upNow(title: String)
    /// The task up now moved down Today, and another is up now.
    case movedDown(title: String, upNow: String)
    case firstStep(String)
    case routineLogged(name: String, date: LocalDate, done: Bool)
    case routinePutOff(name: String, until: LocalDate)
    case routinePlanned(name: String, onToday: Bool)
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

  /// Clears a pile in one go. Undo puts every task back where it was.
  public static func allToBacklog(_ tasks: [Todo]) -> Decision {
    Decision(
      summary: .allToBacklog(count: tasks.count),
      events: tasks.map { .taskMoved(id: $0.id, to: .backlog) },
      undo: tasks.map(putBack))
  }

  /// Passes over a task. It stays where it is, and the count of how often that happened goes up.
  public static func skip(_ task: Todo) -> Decision {
    Decision(
      summary: .skipped(title: task.title, inInbox: task.placement == .inbox),
      events: [.taskSkipped(id: task.id)],
      undo: [.taskSkipUndone(id: task.id)])
  }

  /// Puts the tasks picked as the ones that matter at the top of `list`, in the order picked. Undo puts back the
  /// old order.
  public static func putFirst(_ picks: [Todo], in list: [Todo]) -> Decision {
    let picked = Set(picks.map { $0.id })
    return rearrange(list, to: picks + list.filter { !picked.contains($0.id) }, .picked(count: picks.count))
  }

  /// Puts a task first in `list`, where Today's Now card takes it from. Undo puts back the old order.
  public static func putUpNow(_ task: Todo, in list: [Todo]) -> Decision {
    rearrange(list, to: [task] + list.filter { $0.id != task.id }, .upNow(title: task.title))
  }

  /// Moves the first task of `list` down to index `at` of the rest, so another is up now. Undo puts back the old
  /// order.
  public static func putLaterToday(_ list: [Todo], at index: Int) -> Decision? {
    guard let task = list.first else { return nil }
    var next = Array(list.dropFirst())
    next.insert(task, at: min(max(0, index), next.count))
    return rearrange(list, to: next, .movedDown(title: task.title, upNow: next[0].title))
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

  /// Puts the tasks of `list` in the order `next`, each right after the one before it, so they follow each other
  /// from where the first one is.
  private static func rearrange(_ list: [Todo], to next: [Todo], _ summary: Summary) -> Decision {
    func arrange(_ order: [Todo]) -> [TaskEvent] {
      order.indices.dropFirst().map { .taskReordered(id: order[$0].id, anchor: order[$0 - 1].id, side: .after) }
    }
    return Decision(summary: summary, events: arrange(next), undo: arrange(list))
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

  /// Puts a routine off: it's back in `days` days, and off Today if it was put there.
  public static func putOff(_ routine: Routine, days: Int, today: LocalDate) -> Decision {
    let until = today.adding(days: days)
    let planned = routine.isPlanned(today: today)
    return Decision(
      summary: .routinePutOff(name: routine.name, until: until),
      events: [.routinePutOff(id: routine.id, putOff: Routine.PutOff(until: until, on: today))]
        + (planned ? [.routinePlanned(id: routine.id, date: nil)] : []),
      undo: [.routinePutOff(id: routine.id, putOff: routine.putOff)]
        + (planned ? [.routinePlanned(id: routine.id, date: today)] : []))
  }

  /// Puts a routine on Today, for today only, or takes it back off.
  public static func plan(_ routine: Routine, onToday: Bool, today: LocalDate) -> Decision {
    Decision(
      summary: .routinePlanned(name: routine.name, onToday: onToday),
      events: [.routinePlanned(id: routine.id, date: onToday ? today : nil)],
      undo: [.routinePlanned(id: routine.id, date: routine.plannedFor)])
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
