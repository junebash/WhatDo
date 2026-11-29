/// What the app shows, as the server last reported it: open tasks and those done today, open projects, and
/// habits. Tasks are in list order, which every list keeps. The queries mirror the PWA's (src/domain/TaskBook.ts).
public struct Book: Hashable, Sendable {
  /// Today on the server, in its time zone.
  public var today: LocalDate
  public var tasks: [Todo]
  public var projects: [Project]
  public var habits: [Habit]

  public init(today: LocalDate, tasks: [Todo] = [], projects: [Project] = [], habits: [Habit] = []) {
    self.today = today
    self.tasks = tasks
    self.projects = projects
    self.habits = habits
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
    let planned = tasks.filter { $0.placement == .scheduled(today) }
    let done = tasks.filter { $0.placement == .done(today) }
    let places = planned.count + done.count > Self.lineAfter ? max(0, 3 - done.count) : planned.count
    return TodayPlan(
      three: Array(planned.prefix(places)),
      ifThereIsTime: Array(planned.dropFirst(places)),
      done: done,
      habitsDone: habits.filter { $0.days.contains(today) }.sorted { $0.name < $1.name }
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
      leftovers: tasks.filter { $0.placement[case: \.scheduled].map { $0 < today } ?? false }.sorted(by: date),
      checkBack: tasks.filter { $0.placement[case: \.waiting].map { $0 <= today } ?? false }.sorted(by: date),
      captured: tasks.filter { $0.placement == .inbox }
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
    let upcoming = Dictionary(grouping: tasks.filter { $0.placement[case: \.scheduled].map { $0 > today } ?? false }) {
      $0.placement[case: \.scheduled]!
    }
    return Later(
      days: upcoming.keys.sorted().map { Later.Day(date: $0, tasks: upcoming[$0]!) },
      backlog: tasks.filter { $0.placement == .backlog },
      waiting: tasks.filter { $0.placement[case: \.waiting].map { $0 > today } ?? false }.sorted(by: date)
    )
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
    // Stable, so habits that can't be compared keep the server's order.
    let latest = habits.sorted { ($0.lateness(today: today) ?? -.infinity) > ($1.lateness(today: today) ?? -.infinity) }
    let back = { (habit: Habit) in habit.status[case: \.resting] ?? habit.status[case: \.putOff] }
    return Habits(
      due: latest.filter { $0.status.isDue },
      ready: latest.filter { $0.status.is(\.ready) },
      comingUp: habits.filter { back($0) != nil }.sorted { back($0)! < back($1)! },
      whenever: habits.filter { $0.status == .whenever }
    )
  }
}

/// Orders tasks by their placement's day. Swift's sort is stable, so ties keep list order.
private func date(_ a: Todo, _ b: Todo) -> Bool {
  func day(_ task: Todo) -> LocalDate? {
    task.placement[case: \.scheduled] ?? task.placement[case: \.waiting] ?? task.placement[case: \.done]
  }
  guard let x = day(a), let y = day(b) else { return false }
  return x < y
}
