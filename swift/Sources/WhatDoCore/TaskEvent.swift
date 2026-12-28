/// Every change to the book is one of these, ported from src/domain/TaskEvents.ts in the decoded shape its reducer
/// receives. How the journal and sync store them (the inbox as a backlog flag, waiting as a scheduled flag) belongs
/// to the TypeScript journal codec, not here. An absent optional means what each case says.
public enum TaskEvent: Hashable, Sendable {
  case taskCreated(
    id: Todo.ID, title: String, placement: Placement, context: String? = nil, project: Project.ID? = nil,
    notes: String? = nil)
  case taskRenamed(id: Todo.ID, title: String)
  /// With `restore`, takes an earlier move back: the task returns to `to` with the counts it had before it left.
  case taskMoved(id: Todo.ID, to: Placement, restore: Restore? = nil)
  /// Puts a task, or a routine planned for a day, right before or after `anchor`.
  case reordered(DayItem.ID, anchor: DayItem.ID, side: Side)
  /// No context clears it.
  case taskContextSet(id: Todo.ID, context: String?)
  /// No project takes the task out of its project.
  case taskProjectSet(id: Todo.ID, project: Project.ID?)
  /// No notes clears them.
  case taskNotesSet(id: Todo.ID, notes: String?)
  /// Passed over while sorting: only its skip count goes up.
  case taskSkipped(id: Todo.ID)
  case taskSkipUndone(id: Todo.ID)
  /// Rewritten as a first step, so how long it was put off and how often it was skipped no longer describe it.
  case taskRestarted(id: Todo.ID)
  case projectCreated(id: Project.ID, name: String)
  case projectClosed(id: Project.ID)
  case routineCreated(id: Routine.ID, name: String, rhythm: Routine.Rhythm? = nil)
  case routineRenamed(id: Routine.ID, name: String)
  /// No rhythm makes it a routine that never comes due.
  case routineRhythmSet(id: Routine.ID, rhythm: Routine.Rhythm?)
  /// `undone` takes the day back off.
  case routineLogged(id: Routine.ID, date: LocalDate, undone: Bool = false)
  /// No put-off asks again now.
  case routinePutOff(id: Routine.ID, putOff: Routine.PutOff?)
  case routineArchived(id: Routine.ID, archived: Bool)
  /// Plans the routine for `date` and no other day, that day only, done or not; no date leaves it with none. Builds
  /// from before a routine could have several planned days wrote it, and this one only reads it.
  case routinePlannedOnly(id: Routine.ID, date: LocalDate?)
  /// Plans the routine for `date`, or takes that day back off, and leaves its other days alone.
  case routineDayPlanned(id: Routine.ID, date: LocalDate, planned: Bool)
  /// Notes for the one time it's done on `date`. No notes clears them.
  case routineDayNotesSet(id: Routine.ID, date: LocalDate, notes: String?)

  public struct Restore: Hashable, Sendable {
    public var deferrals: Int
    public var firstPlanned: LocalDate?

    public init(deferrals: Int, firstPlanned: LocalDate? = nil) {
      self.deferrals = deferrals
      self.firstPlanned = firstPlanned
    }
  }

  public enum Side: Hashable, Sendable {
    case before, after
  }
}

/// An event and when it was recorded, which becomes the `createdAt` of what it creates.
public struct Recorded: Hashable, Sendable {
  public var event: TaskEvent
  /// Milliseconds since 1970.
  public var at: Int64

  public init(_ event: TaskEvent, at: Int64) {
    self.event = event
    self.at = at
  }
}
