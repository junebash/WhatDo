/// What the app shows, as the server last reported it: open tasks and those done today, open projects, and
/// routines, read on the server's today. Its places (Today, Inbox, Later, Routines) are built from `TaskBook`'s queries.
public struct Book: Hashable, Sendable {
  /// Today on the server, in its time zone.
  public var today: LocalDate
  public var contents: TaskBook

  public init(today: LocalDate, tasks: [Todo] = [], projects: [Project] = [], routines: [Routine] = []) {
    self.today = today
    contents = TaskBook(tasks: tasks, projects: projects, routines: routines)
  }

  /// In list order, which every list keeps.
  public var tasks: [Todo] {
    get { contents.tasks }
    set { contents.tasks = newValue }
  }

  public var projects: [Project] {
    get { contents.projects }
    set { contents.projects = newValue }
  }

  public var routines: [Routine] {
    get { contents.routines }
    set { contents.routines = newValue }
  }

  public func project(_ id: Project.ID?) -> Project? {
    projects.first { $0.id == id }
  }
}

// MARK: Today

extension Book {
  /// Past this many tasks on Today, counting what's done, the first three are the ones that matter.
  public static let lineAfter = 5

  /// Today's list and where its line falls, ported from the web's src/ui/TodayLine.tsx. Each task done today has
  /// taken one of the three, so with one done the first two planned are the three.
  public struct TodayPlan: Hashable, Sendable {
    /// Everything planned for today, in list order, narrowed to the context when there is one.
    public var planned: [Todo]
    public var done: [Todo]
    /// How many of the three are still open: three, less what's done today.
    public var places: Int
    /// Whether there's a line under the three. Not while narrowed to a context: the first three of those aren't the
    /// day's three.
    public var split: Bool
    /// Where a task added to Today goes, as the task it goes before: first under the line, so it neither bumps one
    /// of the three nor ends up hidden at the bottom. Nil, for last, while adding one draws no line.
    public var landing: Todo.ID?

    /// The day's three, or everything planned while there's no line.
    public var three: [Todo] { split ? Array(planned.prefix(places)) : planned }
    /// Under the line: what comes after the three.
    public var ifThereIsTime: [Todo] { split ? Array(planned.dropFirst(places)) : [] }
  }

  public var todayPlan: TodayPlan { todayPlan(in: nil) }

  /// With `keepsThree`, the day's three were picked, so the line stays however few tasks are left.
  public func todayPlan(in context: String?, keepsThree: Bool = false) -> TodayPlan {
    let planned = Self.narrow(contents.scheduledOn(today), to: context)
    let done = contents.doneOn(today)
    let places = max(0, 3 - done.count)
    let counted = planned.count + done.count
    func hasLine(_ count: Int) -> Bool { context == nil && (keepsThree || count > Self.lineAfter) }
    return TodayPlan(
      planned: planned,
      done: done,
      places: places,
      split: hasLine(counted),
      // Counting the one being added, which can be what draws the line.
      landing: hasLine(counted + 1) && places < planned.count ? planned[places].id : nil
    )
  }

  /// With a context chosen and none of its tasks on Today, the first of its tasks after today, to offer as Now.
  public func fromLater(_ context: String) -> Todo? {
    (contents.upcoming(today: today) + contents.backlog).first { $0.context == context }
  }

  /// The tasks in `context`, or all of them without one.
  public static func narrow(_ tasks: [Todo], to context: String?) -> [Todo] {
    guard let context else { return tasks }
    return tasks.filter { $0.context == context }
  }
}

// MARK: Inbox

extension Book {
  /// Everything that wants a decision, in the order it's asked.
  public struct Inbox: Hashable, Sendable {
    /// Open tasks from days already past, the earliest first.
    public var leftovers: [Todo]
    /// Waiting tasks whose day to check back has come, the longest waiting first.
    public var checkBack: [Todo]
    /// Captured with no decision yet.
    public var captured: [Todo]
    /// Projects with no next action. None while narrowed to a context: such a project has no context to be in.
    public var stalled: [Project] = []

    /// Leftovers, then what checks back, then what was captured: the queue's tasks in the order it asks.
    public var tasks: [Todo] { leftovers + checkBack + captured }
    public var count: Int { leftovers.count + checkBack.count + captured.count + stalled.count }
    public var isEmpty: Bool { count == 0 }
  }

  public var inbox: Inbox { inbox(in: nil) }

  public func inbox(in context: String?) -> Inbox {
    Inbox(
      leftovers: Self.narrow(contents.leftovers(today: today), to: context),
      checkBack: Self.narrow(contents.checkBack(today: today), to: context),
      captured: Self.narrow(contents.inbox, to: context),
      stalled: context == nil ? contents.openProjects.filter { $0.steps.isEmpty }.map { $0.project } : []
    )
  }
}

// MARK: Later

extension Book {
  /// Days after today that Later lists even when nothing is planned for them, so any of them can be added to.
  public static let emptyDaysListed = 7
  /// Days the board always has, today included. It goes on to the last day anything is planned for.
  public static let boardDays = 14

  public struct Later: Hashable, Sendable {
    public struct Day: Hashable, Sendable, Identifiable {
      public var date: LocalDate
      /// In list order.
      public var tasks: [Todo]
      public var id: LocalDate { date }
    }

    /// Days after today with something planned, the soonest first.
    public var days: [Day]
    public var backlog: [Todo]
    /// Waiting tasks whose day to check back is still ahead, the soonest first.
    public var waiting: [Todo]
    /// The coming week's days, with or without anything planned, then any later day that has something.
    public var listed: [Day] = []

    public var isEmpty: Bool { days.isEmpty && backlog.isEmpty && waiting.isEmpty }
  }

  public var later: Later { later(in: nil) }

  public func later(in context: String?) -> Later {
    // Upcoming tasks come sorted by day, list order within one, so each day is a run.
    var days: [Later.Day] = []
    for task in Self.narrow(contents.upcoming(today: today), to: context) {
      guard let date = task.placement.scheduledDay else { continue }
      if days.last?.date == date { days[days.count - 1].tasks.append(task) } else {
        days.append(Later.Day(date: date, tasks: [task]))
      }
    }
    var listed = (1...Self.emptyDaysListed).map { Later.Day(date: today.adding(days: $0), tasks: []) }
    for day in days {
      if let i = listed.firstIndex(where: { $0.date == day.date }) { listed[i] = day } else { listed.append(day) }
    }
    return Later(
      days: days, backlog: Self.narrow(contents.backlog, to: context),
      waiting: Self.narrow(contents.waiting(today: today), to: context), listed: listed)
  }

  /// The board's days: today, then on for `boardDays` or to the last day anything is planned for.
  public var boardDays: [LocalDate] {
    let last = contents.upcoming(today: today).compactMap { $0.placement.scheduledDay }.max()
    let count = max(Self.boardDays, (last.map { today.days(until: $0) } ?? 0) + 1)
    return (0..<count).map { today.adding(days: $0) }
  }
}

// MARK: Projects

extension Book {
  /// Every open project with its open steps. Narrowed to a context, only those with a step in it.
  public func projects(in context: String?) -> [TaskBook.ProjectSteps] {
    guard let context else { return contents.openProjects }
    return contents.openProjects.filter { $0.steps.contains { $0.context == context } }
  }

  /// The project a task belongs to, with its steps, while it's open.
  public func projectSteps(_ id: Project.ID?) -> TaskBook.ProjectSteps? {
    contents.openProjects.first { $0.project.id == id }
  }

  /// Whether the task is its project's next action.
  public func isNextAction(_ task: Todo) -> Bool {
    projectSteps(task.project)?.steps.first?.id == task.id
  }
}

// MARK: Routines

extension Book {
  /// The routines of today: due, late or put on Today, the latest against their rhythm first. One done today keeps the
  /// place it had, so the list shows how far along the day is. They never count toward the day's three.
  public var routinesToday: [Routine] {
    let listed = contents.activeRoutines.filter {
      $0.days.contains(today) || $0.isPlanned(today: today) || $0.status(today: today).isDue
    }
    let asOfThisMorning = listed.map { routine in
      var routine = routine
      routine.days.removeAll { $0 == today }
      return routine
    }
    return Routine.byLateness(asOfThisMorning, today: today).compactMap { ranked in listed.first { $0.id == ranked.id } }
  }

  public struct Routines: Hashable, Sendable {
    public var today: [Routine]
    /// Worth doing already, nearest the end of its window first, then resting or put off, the soonest back first.
    public var soon: [Routine]
    /// No rhythm, the longest since it was done first.
    public var whenever: [Routine]

    public var isEmpty: Bool { today.isEmpty && soon.isEmpty && whenever.isEmpty }
  }

  public var routineGroups: Routines {
    let listed = routinesToday
    let rest = contents.activeRoutines.filter { !listed.contains($0) }
    let backOn = { (routine: Routine) in routine.status(today: today).backOn }
    return Routines(
      today: listed,
      soon: Routine.byLateness(rest.filter { $0.status(today: today).isReady }, today: today)
        + rest.filter { backOn($0) != nil }.sorted { backOn($0)! < backOn($1)! },
      // Those never done come before the rest.
      whenever: rest.filter { $0.status(today: today) == .whenever }.sorted { a, b in
        guard let x = a.days.first else { return b.days.first != nil }
        return b.days.first.map { x < $0 } ?? false
      }
    )
  }
}
