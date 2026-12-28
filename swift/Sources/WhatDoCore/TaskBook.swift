/// Every task, project and routine, as the events made them. Ported from src/domain/TaskBook.ts: `apply` is its
/// reducer and the rest its queries. The book holds no clock, so queries that depend on the day take it.
public struct TaskBook: Hashable, Sendable {
  /// The one list order: creation order, as rearranged by reorders. Every query keeps it, so a task keeps its place
  /// relative to the others when it moves between lists. Among the tasks, each day a routine was ever planned for
  /// holds a place, which it keeps when it's taken off that day, so that putting it back changes nothing.
  private var list: [Place]
  /// In creation order.
  public var projects: [Project]
  /// In creation order, archived ones included.
  public var routines: [Routine]

  private enum Place: Hashable, Sendable {
    case task(Todo)
    case routine(Routine.ID, on: LocalDate)

    var id: DayItem.ID {
      switch self {
      case .task(let task): .task(task.id)
      case .routine(let id, let day): .routine(id, on: day)
      }
    }

    var task: Todo? { if case .task(let task) = self { task } else { nil } }
  }

  /// The days `routines` are planned for come after the tasks.
  public init(tasks: [Todo] = [], projects: [Project] = [], routines: [Routine] = []) {
    self.projects = projects
    self.routines = routines
    list = tasks.map(Place.task) + routines.flatMap { routine in routine.plannedDays.map { .routine(routine.id, on: $0) } }
  }

  /// In list order.
  public var tasks: [Todo] {
    get { list.compactMap(\.task) }
    set {
      var rest = newValue[...]
      list = list.compactMap { $0.task == nil ? $0 : rest.popFirst().map(Place.task) } + rest.map(Place.task)
    }
  }

  public init(replaying history: some Sequence<Recorded>) {
    self.init()
    for recorded in history { apply(recorded) }
  }
}

// MARK: Reducer

extension TaskBook {
  /// Total: an event that can't apply, such as one for a task it hasn't seen (replicas arrive out of order) or a
  /// reorder against a missing anchor, changes nothing.
  public mutating func apply(_ recorded: Recorded) {
    switch recorded.event {
    case let .taskCreated(id, title, placement, context, project, notes):
      guard index(of: .task(id)) == nil else { return }
      list.append(
        .task(
          Todo(
            id: id, title: title, placement: placement, context: context, project: project, notes: notes,
            createdAt: recorded.at, firstPlanned: earliestPlanned(nil, placement))))
    case let .taskRenamed(id, title):
      updateTask(id) { $0.title = title }
    case let .taskMoved(id, to, restore):
      updateTask(id) { task in
        if let restore {
          task.deferrals = restore.deferrals
          task.firstPlanned = restore.firstPlanned
        } else {
          if case .scheduled(let from) = task.placement, case .scheduled(let day) = to, day > from {
            task.deferrals += 1
          }
          // Waiting is out of the user's hands, so the time spent on hold doesn't count as putting the task off.
          task.firstPlanned = if case .waiting = to { nil } else { earliestPlanned(task.firstPlanned, to) }
        }
        task.placement = to
      }
    case let .reordered(id, anchor, side):
      guard id != anchor, let from = index(of: id), index(of: anchor) != nil else { return }
      let moved = list.remove(at: from)
      let at = index(of: anchor)!
      list.insert(moved, at: side == .after ? at + 1 : at)
    case let .taskContextSet(id, context):
      updateTask(id) { $0.context = context }
    case let .taskProjectSet(id, project):
      // The project isn't looked up: it may be created by an event this device hasn't seen yet.
      updateTask(id) { $0.project = project }
    case let .taskNotesSet(id, notes):
      updateTask(id) { $0.notes = notes }
    case let .taskSkipped(id):
      updateTask(id) { $0.skips += 1 }
    case let .taskSkipUndone(id):
      updateTask(id) { $0.skips = max(0, $0.skips - 1) }
    case let .taskRestarted(id):
      updateTask(id) {
        $0.skips = 0
        $0.firstPlanned = nil
      }
    case let .projectCreated(id, name):
      guard !projects.contains(where: { $0.id == id }) else { return }
      projects.append(Project(id: id, name: name))
    case let .projectClosed(id):
      if let i = projects.firstIndex(where: { $0.id == id }) { projects[i].closed = true }
    case let .routineCreated(id, name, rhythm):
      guard !routines.contains(where: { $0.id == id }) else { return }
      routines.append(Routine(id: id, name: name, rhythm: rhythm, createdAt: recorded.at))
    case let .routineRenamed(id, name):
      updateRoutine(id) { $0.name = name }
    case let .routineRhythmSet(id, rhythm):
      updateRoutine(id) { $0.rhythm = rhythm }
    case let .routineLogged(id, date, undone):
      updateRoutine(id) { routine in
        let others = routine.days.filter { $0 != date }
        routine.days = undone ? others : (others + [date]).sorted(by: >)
      }
    case let .routinePutOff(id, putOff):
      updateRoutine(id) { $0.putOff = putOff }
    case let .routineArchived(id, archived):
      updateRoutine(id) { $0.archived = archived }
    case let .routinePlannedOnly(id, date):
      updateRoutine(id) {
        $0.plannedDays = date.map { [$0] } ?? []
        $0.plannedOnlyFor = date
      }
      if let date { makePlace(for: id, on: date) }
    case let .routineDayPlanned(id, date, planned):
      updateRoutine(id) { routine in
        let others = routine.plannedDays.filter { $0 != date }
        routine.plannedDays = planned ? (others + [date]).sorted() : others
        if routine.plannedOnlyFor == date { routine.plannedOnlyFor = nil }
      }
      if planned { makePlace(for: id, on: date) }
    case let .routineDayNotesSet(id, date, notes):
      updateRoutine(id) { $0.notes[date] = notes }
    }
  }

  private func index(of id: DayItem.ID) -> Int? { list.firstIndex { $0.id == id } }

  /// Last in the list, unless the routine has had a place on that day before.
  private mutating func makePlace(for id: Routine.ID, on date: LocalDate) {
    guard routines.contains(where: { $0.id == id }), index(of: .routine(id, on: date)) == nil else { return }
    list.append(.routine(id, on: date))
  }

  private mutating func updateTask(_ id: Todo.ID, _ change: (inout Todo) -> Void) {
    guard let i = index(of: .task(id)), var task = list[i].task else { return }
    change(&task)
    list[i] = .task(task)
  }

  private mutating func updateRoutine(_ id: Routine.ID, _ change: (inout Routine) -> Void) {
    if let i = routines.firstIndex(where: { $0.id == id }) { change(&routines[i]) }
  }
}

/// The earlier of the day already known and the day a task is now scheduled for.
private func earliestPlanned(_ known: LocalDate?, _ placement: Placement) -> LocalDate? {
  guard case .scheduled(let day) = placement, known.map({ $0 > day }) ?? true else { return known }
  return day
}

// MARK: Queries

extension TaskBook {
  public func scheduledOn(_ date: LocalDate) -> [Todo] {
    tasks.filter { $0.placement == .scheduled(date) }
  }

  /// What the user means to do on `date`, in list order: its tasks still open and the routines planned for it, which
  /// stay once they're done.
  public func items(on date: LocalDate) -> [DayItem] {
    let planned = activeRoutines.filter { $0.isPlanned(on: date) }
    return list.compactMap { place in
      switch place {
      case .task(let task): task.placement == .scheduled(date) ? .task(task) : nil
      case .routine(let id, date): planned.first { $0.id == id }.map { .routine($0, on: date) }
      case .routine: nil
      }
    }
  }

  public func doneOn(_ date: LocalDate) -> [Todo] {
    tasks.filter { $0.placement == .done(date) }
  }

  /// Open tasks from days already past, the earliest first. These wait for the user to decide their fate.
  public func leftovers(today: LocalDate) -> [Todo] {
    tasks.filter { $0.placement.scheduledDay.map { $0 < today } ?? false }.sorted(by: byDay)
  }

  /// Routines planned for a day already past and not done since, each once, on the latest such day; the earliest day
  /// first. These wait for a decision as leftovers do.
  public func missedRoutines(today: LocalDate) -> [DayItem] {
    activeRoutines.compactMap { routine in routine.missedDays(today: today).first.map { (routine, $0) } }
      .sorted { $0.1 < $1.1 }.map { .routine($0, on: $1) }
  }

  /// Tasks on days after today, the soonest first.
  public func upcoming(today: LocalDate) -> [Todo] {
    tasks.filter { $0.placement.scheduledDay.map { $0 > today } ?? false }.sorted(by: byDay)
  }

  public var backlog: [Todo] {
    tasks.filter { $0.placement == .backlog }
  }

  /// Waiting tasks whose day to check back is still ahead, the soonest first.
  public func waiting(today: LocalDate) -> [Todo] {
    tasks.filter { $0.placement.waitingDay.map { $0 > today } ?? false }.sorted(by: byDay)
  }

  /// Waiting tasks whose day to check back has come, the longest waiting first. They're back in the Inbox.
  public func checkBack(today: LocalDate) -> [Todo] {
    tasks.filter { $0.placement.waitingDay.map { $0 <= today } ?? false }.sorted(by: byDay)
  }

  /// Captured tasks nobody has given a day or sent to the backlog yet.
  public var inbox: [Todo] {
    tasks.filter { $0.placement == .inbox }
  }

  /// The contexts open tasks have, sorted as JavaScript sorts strings (by UTF-16 code unit). With `since`, also
  /// those of tasks finished on or after that day, so a context with nothing left to do stays on offer for a while.
  public func contexts(since: LocalDate? = nil) -> [String] {
    let found = tasks.compactMap { task -> String? in
      guard let context = task.context else { return nil }
      let recent = since.map { since in task.placement.doneDay.map { $0 >= since } ?? false } ?? false
      return task.placement.isOpen || recent ? context : nil
    }
    var sorted: [String] = []
    for context in found.sorted(by: { $0.utf16.lexicographicallyPrecedes($1.utf16) })
    where !(sorted.last.map { $0.utf16.elementsEqual(context.utf16) } ?? false) {
      sorted.append(context)
    }
    return sorted
  }

  public struct ProjectSteps: Hashable, Sendable {
    public var project: Project
    /// Its open tasks, in list order. The first is the next action; with none, the project is stalled.
    public var steps: [Todo]

    public init(project: Project, steps: [Todo]) {
      self.project = project
      self.steps = steps
    }
  }

  /// Every project that isn't closed, with what's left to do in it.
  public var openProjects: [ProjectSteps] {
    let tasks = tasks
    return projects.filter { !$0.closed }.map { project in
      ProjectSteps(project: project, steps: tasks.filter { $0.project == project.id && $0.placement.isOpen })
    }
  }

  /// Routines still kept track of, in creation order.
  public var activeRoutines: [Routine] {
    routines.filter { !$0.archived }
  }

  /// Routines done on `date`, by name.
  public func routinesDoneOn(_ date: LocalDate) -> [Routine] {
    Routine.byName(activeRoutines.filter { $0.days.contains(date) })
  }

  /// Routines planned for `today` and not done yet that day, the latest against its rhythm first.
  public func routinesOnToday(_ today: LocalDate) -> [Routine] {
    Routine.byLateness(activeRoutines.filter { $0.isPlanned(on: today) && !$0.days.contains(today) }, today: today)
  }

  public struct DoneDay: Hashable, Sendable {
    public var date: LocalDate
    /// In list order.
    public var tasks: [Todo]
    /// Routines done that day, by name.
    public var routines: [Routine]
  }

  /// What got done before `date`, tasks and routines, one entry per day that has any, the latest day first.
  public func doneBefore(_ date: LocalDate) -> [DoneDay] {
    var days: [LocalDate: DoneDay] = [:]
    for task in tasks {
      guard let day = task.placement.doneDay, day < date else { continue }
      days[day, default: DoneDay(date: day, tasks: [], routines: [])].tasks.append(task)
    }
    for routine in activeRoutines {
      for day in routine.days where day < date {
        days[day, default: DoneDay(date: day, tasks: [], routines: [])].routines.append(routine)
      }
    }
    return days.keys.sorted(by: >).map { day in
      var done = days[day]!
      done.routines = Routine.byName(done.routines)
      return done
    }
  }
}

/// Orders tasks by their placement's day. Swift's sort is stable, so ties keep list order.
private func byDay(_ a: Todo, _ b: Todo) -> Bool {
  func day(_ task: Todo) -> LocalDate? {
    task.placement.scheduledDay ?? task.placement.waitingDay ?? task.placement.doneDay
  }
  guard let x = day(a), let y = day(b) else { return false }
  return x < y
}
