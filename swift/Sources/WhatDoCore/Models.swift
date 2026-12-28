/// An id the server made, typed by what it names, so a task's id can't be passed where a routine's belongs.
public struct Identifier<Owner>: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral,
  CustomStringConvertible
{
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { rawValue = value }
  public var description: String { rawValue }
}

/// Where a task lives. Every change of plan, from deciding on a captured task to finishing it, is a move from one
/// placement to another, and any placement can move to any other.
public enum Placement: Hashable, Sendable {
  /// Captured, waiting for a decision.
  case inbox
  case scheduled(LocalDate)
  case backlog
  /// Can't be done yet. The day is when to check back, when it comes back to the Inbox.
  case waiting(LocalDate)
  case done(LocalDate)
  /// Dropped.
  case canceled

  public var scheduledDay: LocalDate? { if case .scheduled(let day) = self { day } else { nil } }
  public var waitingDay: LocalDate? { if case .waiting(let day) = self { day } else { nil } }
  public var doneDay: LocalDate? { if case .done(let day) = self { day } else { nil } }

  public var isOpen: Bool {
    switch self {
    case .inbox, .scheduled, .backlog, .waiting: true
    case .done, .canceled: false
    }
  }
}

/// A decision about where a task goes, relative to today.
public enum Move: Hashable, Sendable {
  case today
  case tomorrow
  case day(LocalDate)
  case backlog
  /// On hold, checking back this many days from today.
  case waiting(days: Int)
  case done
  case drop

  public func placement(today: LocalDate) -> Placement {
    switch self {
    case .today: .scheduled(today)
    case .tomorrow: .scheduled(today.adding(days: 1))
    case .day(let day): .scheduled(day)
    case .backlog: .backlog
    case .waiting(let days): .waiting(today.adding(days: days))
    case .done: .done(today)
    case .drop: .canceled
    }
  }
}

/// A task. Named `Todo` so it doesn't shadow Swift's `Task`.
public struct Todo: Identifiable, Hashable, Sendable {
  public typealias ID = Identifier<Todo>

  public var id: ID
  public var title: String
  public var placement: Placement
  /// Where it gets done, such as "errands". Optional.
  public var context: String?
  public var project: Project.ID?
  public var notes: String?
  /// When it was created, in milliseconds since 1970. Int64, since a wasm32 Int can't hold it.
  public var createdAt: Int64
  /// How often it was pushed to a later day while open.
  public var deferrals: Int
  /// How often it was passed over while sorting the Inbox.
  public var skips: Int
  /// The earliest day it was scheduled for; one still scheduled long after is being put off.
  public var firstPlanned: LocalDate?

  public init(
    id: ID, title: String, placement: Placement, context: String? = nil, project: Project.ID? = nil,
    notes: String? = nil, createdAt: Int64 = 0, deferrals: Int = 0, skips: Int = 0, firstPlanned: LocalDate? = nil
  ) {
    self.id = id
    self.title = title
    self.placement = placement
    self.context = context
    self.project = project
    self.notes = notes
    self.createdAt = createdAt
    self.deferrals = deferrals
    self.skips = skips
    self.firstPlanned = firstPlanned
  }

  /// Whole days since it was first planned, which is how long it has been put off. 0 unless it's on a day: one
  /// that was never planned, is back in the Inbox, parked in the backlog, done or dropped isn't being put off.
  public func daysPutOff(today: LocalDate) -> Int {
    guard let firstPlanned, case .scheduled = placement else { return 0 }
    return Swift.max(0, firstPlanned.days(until: today))
  }

  /// The first line of the notes, as lists show it under the title.
  public var notesPreview: String? {
    notes.flatMap(firstLine)
  }
}

private func firstLine(_ text: String) -> String? {
  text.split(whereSeparator: { $0.isNewline }).first.map(String.init)
}

/// An outcome that takes more than one task. Its next action is its first open task in list order.
public struct Project: Identifiable, Hashable, Sendable {
  public typealias ID = Identifier<Project>

  public var id: ID
  public var name: String
  public var closed: Bool

  public init(id: ID, name: String, closed: Bool = false) {
    self.id = id
    self.name = name
    self.closed = closed
  }
}

/// Something done now and then, kept for "when did I last do that?". Two separate things can put it in front of the
/// user: its rhythm says when it's due (`status`), and the user plans it for days of their choosing (`plannedDays`).
public struct Routine: Identifiable, Hashable, Sendable {
  public typealias ID = Identifier<Routine>

  /// How often it's meant to happen: again no sooner than `min` days after the last time and no later than `max`
  /// (never late without one). With `times`, counted from the `times`-th last time: three times in any 7 days.
  public struct Rhythm: Hashable, Sendable {
    public var min: Int
    public var max: Int?
    public var times: Int?

    public init(min: Int, max: Int? = nil, times: Int? = nil) {
      self.min = min
      self.max = max
      self.times = times
    }
  }

  /// Put off: back on `until`. Only counts while it's newer than the last time, so doing it clears it.
  public struct PutOff: Hashable, Sendable {
    public var until: LocalDate
    /// The day it was put off.
    public var on: LocalDate

    public init(until: LocalDate, on: LocalDate) {
      self.until = until
      self.on = on
    }
  }

  /// Where it stands on a day, worked out from the days it was done, its rhythm and whether it was put off.
  public enum Status: Hashable, Sendable {
    /// No rhythm: it never comes due.
    case whenever
    /// Too soon since the last time.
    case resting(until: LocalDate)
    /// The user put it off.
    case putOff(until: LocalDate)
    /// Worth doing; due by that day, the last before it's late, or never late.
    case ready(dueBy: LocalDate?)
    case due
    case late(days: Int)

    public var isDue: Bool {
      switch self {
      case .due, .late: true
      default: false
      }
    }

    public var isReady: Bool { if case .ready = self { true } else { false } }

    /// When a resting or put-off routine comes back.
    public var backOn: LocalDate? {
      switch self {
      case .resting(let until), .putOff(let until): until
      default: nil
      }
    }
  }

  public var id: ID
  public var name: String
  public var rhythm: Rhythm?
  /// Every day it was done, the latest first.
  public var days: [LocalDate]
  public var putOff: PutOff?
  /// No longer kept track of. Hidden everywhere, history included.
  public var archived: Bool
  /// The days the user means to do it, the soonest first, due or not. It has a place among each day's tasks
  /// (`TaskBook.items(on:)`), and one gone by without it being done waits for a decision (`missedDays`).
  public var plannedDays: [LocalDate]
  /// The planned day that came from `routinePlannedOnly`, which was for that day whether or not it was done, so it's
  /// never missed.
  var plannedOnlyFor: LocalDate?
  /// What the user wrote about doing it on a day, planned or done.
  public var notes: [LocalDate: String]
  /// When it was created, in milliseconds since 1970.
  public var createdAt: Int64

  public init(
    id: ID, name: String, rhythm: Rhythm? = nil, days: [LocalDate] = [], putOff: PutOff? = nil,
    archived: Bool = false, plannedDays: [LocalDate] = [], notes: [LocalDate: String] = [:], createdAt: Int64 = 0
  ) {
    self.id = id
    self.name = name
    self.rhythm = rhythm
    self.days = days
    self.putOff = putOff
    self.archived = archived
    self.plannedDays = plannedDays
    self.notes = notes
    self.createdAt = createdAt
  }

  public func isPlanned(on day: LocalDate) -> Bool { plannedDays.contains(day) }

  /// The planned days gone by that it hasn't been done on or since, the latest first. None once it's planned for
  /// today, which says when instead.
  public func missedDays(today: LocalDate) -> [LocalDate] {
    guard !isPlanned(on: today) else { return [] }
    let last = days.first { $0 <= today }
    return plannedDays.filter { day in day < today && day != plannedOnlyFor && last.map { $0 < day } ?? true }.reversed()
  }

  /// The next day after `today` it's planned for.
  public func nextPlanned(after today: LocalDate) -> LocalDate? { plannedDays.first { $0 > today } }

  /// The first line of a day's notes, as lists show it under the name.
  public func notesPreview(on day: LocalDate) -> String? { notes[day].flatMap(firstLine) }

  public func status(today: LocalDate) -> Status {
    guard let rhythm else { return .whenever }
    let last = days.first { $0 <= today }
    if let putOff, putOff.until > today, last.map({ putOff.on > $0 }) ?? true {
      return .putOff(until: putOff.until)
    }
    // Days ahead of today, logged by a clock that ran fast, don't count yet.
    let counted = days.filter { $0 <= today }
    guard let oldest = counted.last else { return .due }
    // Done fewer times than it counts: the next one is welcome now, and due a window after the oldest.
    let n = (rhythm.times ?? 1) - 1
    let anchor = n < counted.count ? counted[n] : nil
    if let anchor {
      let readyAt = anchor.adding(days: rhythm.min)
      if today < readyAt { return .resting(until: readyAt) }
    }
    guard let max = rhythm.max else { return .ready(dueBy: nil) }
    let dueBy = (anchor ?? oldest).adding(days: Swift.max(max, rhythm.min))
    if today > dueBy { return .late(days: dueBy.days(until: today)) }
    return today == dueBy ? .due : .ready(dueBy: dueBy)
  }

  /// How far past its last day it is, counted in its own gaps rather than days: 9 days late every other day is 4.5,
  /// two weeks late every two months about 0.23. Ready routines count down to 0 the same way. Nil when it can't be
  /// late or isn't waiting to be done. The arithmetic follows src/domain/Routine.ts step for step, so the doubles match.
  public func lateness(today: LocalDate) -> Double? {
    guard let rhythm else { return nil }
    // The usual gap between two times: "3× a week" is a time every 7/3 days.
    let gap = Double(Swift.max(rhythm.max ?? rhythm.min, rhythm.min)) / Double(rhythm.times ?? 1)
    switch status(today: today) {
    case .late(let days): return Double(days) / gap
    case .due: return 0
    case .ready(let dueBy?): return -Double(today.days(until: dueBy)) / gap
    default: return nil
    }
  }

  /// Latest first by `lateness`, those that can't be late last. Swift's sort is stable, so ties keep their order.
  public static func byLateness(_ routines: [Routine], today: LocalDate) -> [Routine] {
    routines.sorted { ($0.lateness(today: today) ?? -.infinity) > ($1.lateness(today: today) ?? -.infinity) }
  }

  /// By name, the way JavaScript's `localeCompare` orders the names people type: letters compare ignoring case, and
  /// on a tie lowercase comes first, so "apple" < "Apple" < "Bike". Not full Unicode collation: accents and
  /// punctuation compare by code point.
  public static func byName(_ routines: [Routine]) -> [Routine] {
    routines.sorted { a, b in
      let x = a.name.lowercased(), y = b.name.lowercased()
      if x != y { return x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars) }
      for (p, q) in zip(a.name.unicodeScalars, b.name.unicodeScalars) where p != q { return p.properties.isLowercase }
      return false
    }
  }
}

/// Something to do on a day: a task scheduled for it, or a routine planned for it. A day's are in one order.
public enum DayItem: Identifiable, Hashable, Sendable {
  case task(Todo)
  case routine(Routine, on: LocalDate)

  public enum ID: Hashable, Sendable, CustomStringConvertible {
    case task(Todo.ID)
    case routine(Routine.ID, on: LocalDate)

    public var description: String {
      switch self {
      case .task(let id): id.rawValue
      case .routine(let id, let day): "\(id) \(day)"
      }
    }
  }

  public var id: ID {
    switch self {
    case .task(let task): .task(task.id)
    case .routine(let routine, let day): .routine(routine.id, on: day)
    }
  }

  public var task: Todo? { if case .task(let task) = self { task } else { nil } }

  public var title: String {
    switch self {
    case .task(let task): task.title
    case .routine(let routine, _): routine.name
    }
  }

  /// Still to do.
  public var isOpen: Bool {
    switch self {
    case .task(let task): task.placement.isOpen
    case .routine(let routine, let day): !routine.days.contains(day)
    }
  }
}
