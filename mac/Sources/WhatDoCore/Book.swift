/// What the app shows, as the server last reported it: open tasks and those done today, open projects, and
/// habits, read on the server's today. Its places (Today, Inbox, Later, Habits) are built from `TaskBook`'s queries.
public struct Book: Hashable, Sendable {
  /// Today on the server, in its time zone.
  public var today: LocalDate
  public var contents: TaskBook

  public init(today: LocalDate, tasks: [Todo] = [], projects: [Project] = [], habits: [Habit] = []) {
    self.today = today
    contents = TaskBook(tasks: tasks, projects: projects, habits: habits)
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

  public var habits: [Habit] {
    get { contents.habits }
    set { contents.habits = newValue }
  }

  public func project(_ id: Project.ID?) -> Project? {
    projects.first { $0.id == id }
  }
}

// MARK: Today

extension Book {
  /// Past this many tasks on Today, counting what's done, the first three are the ones that matter.
  static let lineAfter = 5

  public struct TodayPlan: Hashable, Sendable {
    /// The day's three, or everything planned while there are few enough tasks.
    public var three: [Todo]
    /// Under the line: what comes after the three.
    public var ifThereIsTime: [Todo]
    public var done: [Todo]
    /// Habits done today, by name.
    public var habitsDone: [Habit]
  }

  /// Each task done today has taken one of the three, so with one done the first two planned are the three.
  public var todayPlan: TodayPlan {
    let planned = contents.scheduledOn(today)
    let done = contents.doneOn(today)
    let places = planned.count + done.count > Self.lineAfter ? max(0, 3 - done.count) : planned.count
    return TodayPlan(
      three: Array(planned.prefix(places)),
      ifThereIsTime: Array(planned.dropFirst(places)),
      done: done,
      habitsDone: contents.habitsDoneOn(today)
    )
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

    public var count: Int { leftovers.count + checkBack.count + captured.count }
    public var isEmpty: Bool { count == 0 }
  }

  public var inbox: Inbox {
    Inbox(
      leftovers: contents.leftovers(today: today),
      checkBack: contents.checkBack(today: today),
      captured: contents.inbox
    )
  }
}

// MARK: Later

extension Book {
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

    public var isEmpty: Bool { days.isEmpty && backlog.isEmpty && waiting.isEmpty }
  }

  public var later: Later {
    // Upcoming tasks come sorted by day, list order within one, so each day is a run.
    var days: [Later.Day] = []
    for task in contents.upcoming(today: today) {
      guard let date = task.placement.scheduledDay else { continue }
      if days.last?.date == date { days[days.count - 1].tasks.append(task) } else {
        days.append(Later.Day(date: date, tasks: [task]))
      }
    }
    return Later(days: days, backlog: contents.backlog, waiting: contents.waiting(today: today))
  }
}

// MARK: Habits

extension Book {
  public struct Habits: Hashable, Sendable {
    /// Due today or late, the latest against its rhythm first.
    public var due: [Habit]
    /// Worth doing, nearest the end of its window first.
    public var ready: [Habit]
    /// Resting or put off, the soonest back first.
    public var comingUp: [Habit]
    /// No rhythm.
    public var whenever: [Habit]

    public var isEmpty: Bool { due.isEmpty && ready.isEmpty && comingUp.isEmpty && whenever.isEmpty }
  }

  public var habitGroups: Habits {
    let habits = contents.activeHabits
    let latest = Habit.byLateness(habits, today: today)
    let backOn = { (habit: Habit) in habit.status(today: today).backOn }
    return Habits(
      due: latest.filter { $0.status(today: today).isDue },
      ready: latest.filter { $0.status(today: today).isReady },
      comingUp: habits.filter { backOn($0) != nil }.sorted { backOn($0)! < backOn($1)! },
      whenever: habits.filter { $0.status(today: today) == .whenever }
    )
  }
}
