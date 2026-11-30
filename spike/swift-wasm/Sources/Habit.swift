/// Port of `status` from src/domain/Habit.ts. The Mac's `Habit` only stores the status the server worked out, so
/// this is the computation itself, written against the `LocalDate` API both LocalDate variants share.
public struct Habit: Sendable {
  public struct Rhythm: Sendable {
    public var min: Int
    public var max: Int?
    public var times: Int?
  }

  public struct PutOff: Sendable {
    public var until: LocalDate
    public var on: LocalDate
  }

  /// Same cases as the Mac's `Habit.Status`.
  public enum Status: Equatable, Sendable {
    case whenever
    case resting(until: LocalDate)
    case putOff(until: LocalDate)
    case ready(dueBy: LocalDate?)
    case due
    case late(days: Int)
  }

  public var rhythm: Rhythm?
  /// Every day it was done, the latest first.
  public var days: [LocalDate]
  public var putOff: PutOff?

  public func status(today: LocalDate) -> Status {
    guard let rhythm else { return .whenever }
    let last = days.first { $0 <= today }
    if let putOff, putOff.until > today, last.map({ putOff.on > $0 }) ?? true {
      return .putOff(until: putOff.until)
    }
    // Days ahead of today, logged by a clock that ran fast, don't count yet.
    let counted = days.filter { $0 <= today }
    guard let oldest = counted.last else { return .due }
    let index = (rhythm.times ?? 1) - 1
    let anchor = index < counted.count ? counted[index] : nil
    if let anchor {
      let readyAt = anchor.adding(days: rhythm.min)
      if today < readyAt { return .resting(until: readyAt) }
    }
    guard let max = rhythm.max else { return .ready(dueBy: nil) }
    let dueBy = (anchor ?? oldest).adding(days: Swift.max(max, rhythm.min))
    if today > dueBy { return .late(days: dueBy.days(until: today)) }
    return today == dueBy ? .due : .ready(dueBy: dueBy)
  }
}
