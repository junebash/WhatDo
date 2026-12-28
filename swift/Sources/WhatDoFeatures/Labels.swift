import Foundation
import WhatDoCore

// How the app writes days, tasks, routines and decisions out, ported from the web's labels (src/core/LocalDate.ts,
// src/ui/TaskRow.tsx, src/ui/Routines.tsx, src/ui/sorting.ts), so the Mac says the same things.

extension LocalDate {
  /// The day written out for the user's locale.
  public func formatted(_ format: Date.FormatStyle) -> String {
    var format = format
    format.timeZone = .gmt
    return date(in: Self.gmt).formatted(format)
  }

  private static let gmt: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return calendar
  }()

  /// Relative to `today`: "Today", "Tomorrow", "Yesterday", the weekday within a week, else a short date.
  public func label(today: LocalDate) -> String {
    let offset = today.days(until: self)
    switch offset {
    case 0: return "Today"
    case 1: return "Tomorrow"
    case -1: return "Yesterday"
    case 2..<7: return formatted(.dateTime.weekday(.wide))
    default: return formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }
  }

  /// A day that isn't ahead, to end a phrase such as "Planned …": "today", "yesterday", the weekday within a week,
  /// else a short date.
  public func ago(today: LocalDate) -> String {
    let days = days(until: today)
    switch days {
    case ...0: return "today"
    case 1: return "yesterday"
    case 2..<7: return formatted(.dateTime.weekday(.wide))
    default: return formatted(.dateTime.month(.abbreviated).day())
    }
  }

  /// A day from today on, to end a phrase: "today", "tomorrow", "Tuesday", "Dec 19".
  public func ahead(today: LocalDate) -> String {
    let label = label(today: today)
    return today.days(until: self) <= 1 ? label.lowercased() : label
  }

  /// A heading for a day gone by: "Yesterday", the weekday within a week, else the date with its weekday.
  public func past(today: LocalDate) -> String {
    let days = days(until: today)
    return days > 1 && days < 7 ? formatted(.dateTime.weekday(.wide)) : label(today: today)
  }

  /// "Check back tomorrow", "Check back Saturday", and once it's past, "Check back was Monday".
  public func checkBack(today: LocalDate) -> String {
    self < today ? "Check back was \(ago(today: today))" : "Check back \(ahead(today: today))"
  }
}

extension Todo {
  /// Being put off gets a mention once it has lasted this many days.
  public static let putOffFromDays = 7
  /// A card skipped this often asks what's in the way instead of offering the same buttons again.
  public static let stuckAfterSkips = 3

  public func putOffLabel(today: LocalDate) -> String? {
    let days = daysPutOff(today: today)
    return days >= Self.putOffFromDays ? "put off \(days) days" : nil
  }

  public var skippedLabel: String? { skips > 0 ? "skipped \(skips)×" : nil }

  /// The task's story in one line, from what the book records: "Captured Monday, put off 9 days, skipped once."
  public func history(today: LocalDate, calendar: Calendar) -> String? {
    var parts: [String] = []
    if createdAt > 0 {
      let captured = LocalDate(Date(timeIntervalSince1970: Double(createdAt) / 1000), in: calendar)
      parts.append("captured \(captured.ago(today: today))")
    }
    let days = daysPutOff(today: today)
    if days > 0 { parts.append("put off \(days) \(days == 1 ? "day" : "days")") }
    if skips > 0 { parts.append("skipped \(skips == 1 ? "once" : "\(skips) times")") }
    guard !parts.isEmpty else { return nil }
    let line = parts.joined(separator: ", ")
    return line.prefix(1).uppercased() + line.dropFirst() + "."
  }

  /// What the Inbox asks about a task, by why it's there.
  public func sortQuestion(today: LocalDate) -> String {
    switch placement {
    case .waiting: "Can you do it now?"
    case .scheduled(let day) where day < today: "Planned for \(day.ago(today: today)), didn't happen. When now?"
    default: "When will you do it?"
    }
  }

  /// Where an open task sits, for lists that mix days and the backlog.
  public func whenLabel(today: LocalDate) -> String? {
    switch placement {
    case .scheduled(let day): day.label(today: today)
    case .backlog: "Backlog"
    case .inbox: "Inbox"
    case .waiting(let day): day.checkBack(today: today)
    case .done, .canceled: nil
    }
  }

  /// How long it has been up for a decision: "Planned Monday", "Captured 3 days ago".
  public func since(today: LocalDate, calendar: Calendar) -> String? {
    switch placement {
    case .scheduled(let day): return "Planned \(day.ago(today: today))"
    case .inbox:
      let captured = LocalDate(Date(timeIntervalSince1970: Double(createdAt) / 1000), in: calendar)
      return "Captured \(captured.ago(today: today))"
    case .waiting(let day): return day.checkBack(today: today)
    default: return nil
    }
  }

  /// How long the Backlog has had it, near enough: "Added 3 weeks ago".
  public func added(today: LocalDate, calendar: Calendar) -> String? {
    guard createdAt > 0 else { return nil }
    let day = LocalDate(Date(timeIntervalSince1970: Double(createdAt) / 1000), in: calendar)
    return "Added \(Routine.since(day, today: today))"
  }

  /// Why it's up for sorting.
  public var origin: String {
    switch placement {
    case .inbox: "New"
    case .waiting: "Waiting"
    default: "From earlier"
    }
  }
}

extension Routine {
  public static let presets: [(String, Rhythm)] = [
    ("Daily", Rhythm(min: 1, max: 1)),
    ("Every other day", Rhythm(min: 2, max: 2)),
    ("Every 3 days", Rhythm(min: 3, max: 3)),
    ("2× a week", Rhythm(min: 7, max: 7, times: 2)),
    ("3× a week", Rhythm(min: 7, max: 7, times: 3)),
    ("Weekly", Rhythm(min: 7, max: 7)),
    ("Every 2 weeks", Rhythm(min: 14, max: 14)),
    ("Monthly", Rhythm(min: 30, max: 30)),
  ]

  /// Spans offered for a window's two ends, in days.
  public static let spans = [1, 2, 3, 4, 5, 7, 10, 14, 21, 30, 45, 60, 90, 120, 180, 365]

  /// A number of days in words.
  public static func span(_ days: Int) -> String {
    let (n, unit) =
      days % 365 == 0 ? (days / 365, "year")
      : days >= 30 && days % 30 == 0 ? (days / 30, "month")
      : days >= 7 && days % 7 == 0 ? (days / 7, "week") : (days, "day")
    return "\(n) \(unit)\(n == 1 ? "" : "s")"
  }

  /// The preset a rhythm is, if any.
  public static func preset(_ rhythm: Rhythm?) -> String? {
    guard let rhythm else { return nil }
    return presets.first { $0.1.min == rhythm.min && $0.1.max == rhythm.max && ($0.1.times ?? 1) == (rhythm.times ?? 1) }?.0
  }

  public var rhythmLabel: String? {
    guard let rhythm else { return nil }
    if let named = Self.preset(rhythm) { return named }
    guard let max = rhythm.max else { return "At least \(Self.span(rhythm.min))" }
    let (low, high) = (Self.span(rhythm.min), Self.span(max))
    if max == rhythm.min { return "Every \(low)" }
    // "Every 1 to 2 weeks", the unit said once when both ends have the same.
    let (from, to) = (low.split(separator: " "), high.split(separator: " "))
    let sameUnit = from[1].hasPrefix("\(to[1].prefix(3))")
    return "Every \(sameUnit ? String(from[0]) : low) to \(high)"
  }

  /// The last day it was done, not counting days ahead of today.
  public func lastDay(today: LocalDate) -> LocalDate? { days.first { $0 <= today } }

  /// "Done 3 weeks ago", "Not done yet".
  public func lastDone(today: LocalDate) -> String {
    lastDay(today: today).map { "Done \(Self.since($0, today: today))" } ?? "Not done yet"
  }

  /// Its row's one line: first that it's planned, on the list of a `day` it's planned for, or was, or else where its
  /// rhythm has it, so a plan never reads as something overdue. Then the rest: how late a planned one is, the next day
  /// another is planned for, and how often it's meant to happen.
  public func standing(today: LocalDate, on day: LocalDate? = nil) -> (state: String?, rest: String) {
    let status = status(today: today)
    if let day, day > today, isPlanned(on: day) { return ("Planned", rhythmLabel ?? lastDone(today: today)) }
    if days.contains(today) {
      return (status.backOn.map { "Done. Back \($0.ahead(today: today))" } ?? "Done", rhythmLabel ?? "Whenever")
    }
    let often = rhythmLabel ?? lastDone(today: today)
    if isPlanned(on: today) {
      return (day == nil ? "Planned today" : "Planned", [status.isDue ? status.label(today: today) : nil, often].joined())
    }
    if let day, day < today, isPlanned(on: day) {
      return ("From \(day.ago(today: today))", [status.isDue ? status.label(today: today) : nil, often].joined())
    }
    let planned =
      missedDays(today: today).first.map { "Planned \($0.ago(today: today))" }
      ?? nextPlanned(after: today).map { "Planned \($0.ahead(today: today))" }
    return (status.label(today: today), [planned, often].joined())
  }

  /// How long ago a day was, for "when did I last…": "today", "3 days ago", "5 weeks ago".
  public static func since(_ day: LocalDate, today: LocalDate) -> String {
    let n = day.days(until: today)
    if n <= 0 { return "today" }
    if n == 1 { return "yesterday" }
    if n < 14 { return "\(n) days ago" }
    if n < 60 { return "\(Int((Double(n) / 7).rounded())) weeks ago" }
    return "\(Int((Double(n) / 30).rounded())) months ago"
  }
}

extension Routine.Status {
  /// Where a routine stands, the first fact on its row; nil without a rhythm.
  public func label(today: LocalDate) -> String? {
    switch self {
    case .late(let days): "\(days) \(days == 1 ? "day" : "days") late"
    case .due: "Due today"
    case .ready(let dueBy): dueBy.map { "Due by \($0.ahead(today: today))" } ?? "Ready any time"
    case .resting(let until), .putOff(let until): "Back \(until.ahead(today: today))"
    case .whenever: nil
    }
  }
}

extension Decision.Summary {
  /// What the line above the capture field says about it.
  public func text(today: LocalDate) -> String {
    switch self {
    case .moved(let title, let to):
      let title = brief(title)
      return switch to {
      case .done: "Done: \(title)"
      case .canceled: "Dropped \(title)"
      case .waiting(let day): "\(title) → \(day.checkBack(today: today))"
      case .scheduled(let day): "\(title) → \(day.label(today: today))"
      case .backlog: "\(title) → Backlog"
      case .inbox: "\(title) → Inbox"
      }
    case .allToBacklog(let tasks, let routines):
      let unplanned = "\(routines) \(routines == 1 ? "routine" : "routines") unplanned"
      return routines == 0 ? "\(tasks) moved to Backlog" : tasks == 0 ? unplanned : "\(tasks) moved to Backlog, \(unplanned)"
    case .skipped(let title, let inInbox): return "Skipped \(brief(title)). It stays \(inInbox ? "in the inbox" : "here")."
    case .picked(let count):
      let counted = ["None", "One", "Two", "Three"]
      return "\(count < counted.count ? counted[count] : String(count)) picked. The rest wait under “If there's time”."
    case .upNow(let title): return "Up now: \(brief(title))"
    case .movedDown(let title, let upNow): return "\(brief(title)) moved down. Up now: \(brief(upNow))"
    case .firstStep(let step): return "First step: \(brief(step))"
    case .routineLogged(let name, let date, let done): return "\(name): \(done ? "done" : "not done") \(date.ago(today: today))"
    case .routinePutOff(let name, let until):
      return "\(name): back \(until.ahead(today: today))"
    case .rearranged(let title): return "\(brief(title)) moved"
    case .routinePlanned(let name, let day, let planned):
      return planned ? "\(name) → \(day.label(today: today))" : "\(name) is off \(day.label(today: today))"
    case .routineArchived(let name): return "Stopped tracking \(name)"
    }
  }
}

extension [String?] {
  /// The facts there are, on one line.
  fileprivate func joined() -> String { compactMap { $0 }.joined(separator: " · ") }
}

/// Cut short, so what happened to a task stays in view after a long title.
func brief(_ title: String) -> String {
  title.count > 48 ? String(title.prefix(47)).trimmingCharacters(in: .whitespaces) + "…" : title
}
