import Foundation
import Observation
import WhatDoCore

/// A routine's sheet: rename, plan it for days and write about each, log any of the last days or earlier, put it off or
/// bring it back, set how often, see its history, Stop Tracking. Saves as it goes.
@MainActor
@Observable
public final class RoutineDetailModel: Identifiable {
  public let id: Routine.ID
  public var name: String
  /// A window that isn't one of the presets, or one being set up.
  public var windowOpen: Bool
  /// Notes being typed, by the day they're about, until they're saved.
  private var drafts: [LocalDate: String] = [:]
  @ObservationIgnored public internal(set) weak var main: MainModel?

  public init(routine: Routine) {
    id = routine.id
    name = routine.name
    windowOpen = routine.rhythm != nil && Routine.preset(routine.rhythm) == nil
  }

  public var routine: Routine? { main?.book?.routines.first { $0.id == id } }
  public var today: LocalDate? { main?.book?.today }

  public func nameCommitted() async {
    guard let routine else { return }
    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty, typed != routine.name else { return name = routine.name }
    await main?.perform([.routineRenamed(id: id, name: typed)])
  }

  public func dayTapped(_ day: LocalDate) async {
    guard let routine else { return }
    await main?.perform(.log(routine, on: day, done: !routine.days.contains(day)))
  }

  public func earlierPicked(_ day: LocalDate) async {
    guard let routine else { return }
    await main?.perform(.log(routine, on: day, done: true))
  }

  public func removeTapped(_ day: LocalDate) async {
    guard let routine else { return }
    await main?.perform(.log(routine, on: day, done: false))
  }

  public func rhythmTapped(_ rhythm: Routine.Rhythm?) async {
    windowOpen = false
    await main?.perform([.routineRhythmSet(id: id, rhythm: rhythm)])
  }

  public func windowTapped() async {
    windowOpen = true
    let rhythm = routine?.rhythm
    if rhythm == nil || Routine.preset(rhythm) != nil {
      let min = rhythm?.min ?? 30
      await main?.perform([.routineRhythmSet(id: id, rhythm: .init(min: min, max: Swift.max(rhythm?.max ?? 90, min)))])
    }
  }

  public func windowChanged(min: Int, max: Int?) async {
    await main?.perform([.routineRhythmSet(id: id, rhythm: .init(min: min, max: max.map { Swift.max($0, min) }))])
  }

  // MARK: Days

  /// The days it's planned for from today on, less today once it's done, after the one it missed, if any.
  public var plannedDays: [LocalDate] {
    guard let routine, let today else { return [] }
    return routine.missedDays(today: today).prefix(1) + routine.plannedDays.filter { $0 >= today && !routine.days.contains($0) }
  }

  /// The days it was done, and those gone by it was planned for or written about and not done, the latest first.
  public var history: [LocalDate] {
    guard let routine, let today else { return [] }
    let undone = (routine.plannedDays + routine.notes.keys).filter { $0 < today }
    return Set(routine.days + undone).subtracting(plannedDays).sorted(by: >)
  }

  public func planTapped(_ day: LocalDate) async {
    guard let routine, !routine.isPlanned(on: day) else { return }
    await main?.perform(.plan(routine, on: day))
  }

  /// Another day picked for one it's planned for.
  public func planMoved(from day: LocalDate, to other: LocalDate) async {
    guard day != other, let today, var routine else { return }
    // What's being typed goes along. It's saved first, since Undo brings back what was saved.
    let typed = notes(on: day).trimmingCharacters(in: .whitespacesAndNewlines)
    await notesCommitted(on: day)
    routine.notes[day] = typed.isEmpty ? nil : typed
    await main?.perform(.movePlan(routine, from: day, to: other, today: today))
  }

  public func unplanTapped(_ day: LocalDate) async {
    guard let routine, let today else { return }
    await main?.perform(.movePlan(routine, from: day, to: nil, today: today))
  }

  public func notes(on day: LocalDate) -> String { drafts[day] ?? routine?.notes[day] ?? "" }

  public func notesTyped(_ text: String, on day: LocalDate) { drafts[day] = text }

  public func notesCommitted(on day: LocalDate) async {
    guard let routine, let draft = drafts[day] else { return }
    let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if typed != routine.notes[day] ?? "" {
      await main?.perform([.routineDayNotesSet(id: id, date: day, notes: typed.isEmpty ? nil : typed)])
    }
    if drafts[day] == draft { drafts[day] = nil }
  }

  /// Saves whatever is still being typed.
  public func notesCommitted() async {
    for day in drafts.keys { await notesCommitted(on: day) }
  }

  public func putOffTapped(days: Int) async {
    guard let routine else { return }
    main?.destination = nil
    await main?.putOff(routine, days: days)
  }

  public func bringBackTapped() async {
    await main?.perform([.routinePutOff(id: id, putOff: nil)])
  }

  public func stopTrackingTapped() async {
    guard let routine, let main else { return }
    main.destination = nil
    await main.perform(.archive(routine))
  }

  public func closeTapped() async {
    await nameCommitted()
    await notesCommitted()
    main?.destination = nil
  }
}
