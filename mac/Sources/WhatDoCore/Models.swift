import CasePaths
import Foundation

/// An id the server made, typed by what it names, so a task's id can't be passed where a habit's belongs.
public struct Identifier<Owner>: RawRepresentable, Hashable, Sendable, Codable, ExpressibleByStringLiteral,
  CustomStringConvertible
{
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { rawValue = value }
  public var description: String { rawValue }
}

/// Where a task lives. Every change of plan, from deciding on a captured task to finishing it, is a move from one
/// placement to another, and any placement can move to any other.
@CasePathable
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

  public var isOpen: Bool {
    switch self {
    case .inbox, .scheduled, .backlog, .waiting: true
    case .done, .canceled: false
    }
  }
}

// The server's shape: {"_tag":"Scheduled","date":"2026-11-28"}.
extension Placement: Codable {
  private enum CodingKeys: String, CodingKey {
    case tag = "_tag"
    case date
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let date = { try container.decode(LocalDate.self, forKey: .date) }
    switch try container.decode(String.self, forKey: .tag) {
    case "Inbox": self = .inbox
    case "Scheduled": self = .scheduled(try date())
    case "Backlog": self = .backlog
    case "Waiting": self = .waiting(try date())
    case "Done": self = .done(try date())
    case "Canceled": self = .canceled
    case let tag:
      throw DecodingError.dataCorruptedError(forKey: .tag, in: container, debugDescription: "No placement \(tag)")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    let (tag, date): (String, LocalDate?) =
      switch self {
      case .inbox: ("Inbox", nil)
      case .scheduled(let date): ("Scheduled", date)
      case .backlog: ("Backlog", nil)
      case .waiting(let date): ("Waiting", date)
      case .done(let date): ("Done", date)
      case .canceled: ("Canceled", nil)
      }
    try container.encode(tag, forKey: .tag)
    try container.encodeIfPresent(date, forKey: .date)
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
public struct Todo: Identifiable, Hashable, Sendable, Codable {
  public typealias ID = Identifier<Todo>

  public var id: ID
  public var title: String
  public var placement: Placement
  /// Where it gets done, such as "errands". Optional.
  public var context: String?
  public var project: Project.ID?
  public var notes: String?
  /// How often it was pushed to a later day while open.
  public var deferrals: Int
  /// How often it was passed over while sorting the Inbox.
  public var skips: Int
  /// The earliest day it was scheduled for; one still scheduled long after is being put off.
  public var firstPlanned: LocalDate?

  public init(
    id: ID, title: String, placement: Placement, context: String? = nil, project: Project.ID? = nil,
    notes: String? = nil, deferrals: Int = 0, skips: Int = 0, firstPlanned: LocalDate? = nil
  ) {
    self.id = id
    self.title = title
    self.placement = placement
    self.context = context
    self.project = project
    self.notes = notes
    self.deferrals = deferrals
    self.skips = skips
    self.firstPlanned = firstPlanned
  }

  /// The first line of the notes, as lists show it under the title.
  public var notesPreview: String? {
    notes?.split(whereSeparator: \.isNewline).first.map(String.init)
  }
}

/// An outcome that takes more than one task. Its next action is its first open task in list order.
public struct Project: Identifiable, Hashable, Sendable, Codable {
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

/// Something done now and then, kept for "when did I last do that?". Never planned, never on a day.
public struct Habit: Identifiable, Hashable, Sendable, Codable {
  public typealias ID = Identifier<Habit>

  /// How often it's meant to happen: again no sooner than `min` days after the last time and no later than `max`
  /// (never late without one). With `times`, counted from the `times`-th last time: three times in any 7 days.
  public struct Rhythm: Hashable, Sendable, Codable {
    public var min: Int
    public var max: Int?
    public var times: Int?

    public init(min: Int, max: Int? = nil, times: Int? = nil) {
      self.min = min
      self.max = max
      self.times = times
    }
  }

  /// Where it stands today. The server works it out from the days it was done and its rhythm.
  @CasePathable
  public enum Status: Hashable, Sendable {
    /// No rhythm: it never comes due.
    case whenever
    /// Too soon since the last time.
    case resting(until: LocalDate)
    /// The user said not yet.
    case putOff(until: LocalDate)
    /// Worth doing; due by that day, or never late.
    case ready(dueBy: LocalDate?)
    case due
    case late(days: Int)

    public var isDue: Bool { self == .due || self.is(\.late) }
  }

  public var id: ID
  public var name: String
  public var rhythm: Rhythm?
  /// Every day it was done, the latest first.
  public var days: [LocalDate]
  public var status: Status

  public init(id: ID, name: String, rhythm: Rhythm? = nil, days: [LocalDate] = [], status: Status = .whenever) {
    self.id = id
    self.name = name
    self.rhythm = rhythm
    self.days = days
    self.status = status
  }

  /// How far past its last day it is, counted in its own gaps rather than days: 9 days late every other day is 4.5,
  /// two weeks late every two months about 0.23. Ready habits count down to 0 the same way. Nil when it can't be
  /// late or isn't waiting to be done.
  public func lateness(today: LocalDate) -> Double? {
    guard let rhythm else { return nil }
    let gap = Double(Swift.max(rhythm.max ?? rhythm.min, rhythm.min)) / Double(rhythm.times ?? 1)
    switch status {
    case .late(let days): return Double(days) / gap
    case .due: return 0
    case .ready(let dueBy?): return -Double(today.days(until: dueBy)) / gap
    default: return nil
    }
  }
}

extension Habit.Status: Codable {
  private enum CodingKeys: String, CodingKey {
    case tag = "_tag"
    case until, dueBy, days
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .tag) {
    case "Whenever": self = .whenever
    case "Resting": self = .resting(until: try container.decode(LocalDate.self, forKey: .until))
    case "PutOff": self = .putOff(until: try container.decode(LocalDate.self, forKey: .until))
    case "Ready": self = .ready(dueBy: try container.decodeIfPresent(LocalDate.self, forKey: .dueBy))
    case "Due": self = .due
    case "Late": self = .late(days: try container.decode(Int.self, forKey: .days))
    case let tag:
      throw DecodingError.dataCorruptedError(forKey: .tag, in: container, debugDescription: "No habit status \(tag)")
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .whenever: try container.encode("Whenever", forKey: .tag)
    case .resting(let until):
      try container.encode("Resting", forKey: .tag)
      try container.encode(until, forKey: .until)
    case .putOff(let until):
      try container.encode("PutOff", forKey: .tag)
      try container.encode(until, forKey: .until)
    case .ready(let dueBy):
      try container.encode("Ready", forKey: .tag)
      try container.encodeIfPresent(dueBy, forKey: .dueBy)
    case .due: try container.encode("Due", forKey: .tag)
    case .late(let days):
      try container.encode("Late", forKey: .tag)
      try container.encode(days, forKey: .days)
    }
  }
}
