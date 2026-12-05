import Foundation
import Observation
import WhatDoCore

/// A habit's sheet, ported from the web's HabitSheet: rename, log any of the last days or earlier, rhythm presets
/// and a window, Put on Today, past times, Not yet or Ask now, Stop tracking. Saves as it goes.
@MainActor
@Observable
public final class HabitDetailModel: Identifiable {
  public let id: Habit.ID
  public var name: String
  /// A window that isn't one of the presets, or one being set up.
  public var windowOpen: Bool
  @ObservationIgnored public internal(set) weak var main: MainModel?

  public init(habit: Habit) {
    id = habit.id
    name = habit.name
    windowOpen = habit.rhythm != nil && Habit.preset(habit.rhythm) == nil
  }

  public var habit: Habit? { main?.book?.habits.first { $0.id == id } }
  public var today: LocalDate? { main?.book?.today }

  public func nameCommitted() async {
    guard let habit else { return }
    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty, typed != habit.name else { return name = habit.name }
    await main?.perform([.habitRenamed(id: id, name: typed)])
  }

  public func dayTapped(_ day: LocalDate) async {
    guard let habit else { return }
    await main?.log(habit, on: day, done: !habit.days.contains(day))
  }

  public func earlierPicked(_ day: LocalDate) async {
    guard let habit else { return }
    await main?.log(habit, on: day, done: true)
  }

  public func removeTapped(_ day: LocalDate) async {
    guard let habit else { return }
    await main?.log(habit, on: day, done: false)
  }

  public func rhythmTapped(_ rhythm: Habit.Rhythm?) async {
    windowOpen = false
    await main?.perform([.habitRhythmSet(id: id, rhythm: rhythm)])
  }

  public func windowTapped() async {
    windowOpen = true
    let rhythm = habit?.rhythm
    if rhythm == nil || Habit.preset(rhythm) != nil {
      let min = rhythm?.min ?? 30
      await main?.perform([.habitRhythmSet(id: id, rhythm: .init(min: min, max: Swift.max(rhythm?.max ?? 90, min)))])
    }
  }

  public func windowChanged(min: Int, max: Int?) async {
    await main?.perform([.habitRhythmSet(id: id, rhythm: .init(min: min, max: max.map { Swift.max($0, min) }))])
  }

  public func onTodayTapped() async {
    guard let habit, let today else { return }
    await main?.planToday(habit, !habit.isPlanned(today: today))
  }

  public func notYetTapped(days: Int) async {
    guard let habit else { return }
    main?.destination = nil
    await main?.notYet(habit, days: days)
  }

  public func askNowTapped() async {
    await main?.perform([.habitPutOff(id: id, putOff: nil)])
  }

  public func stopTrackingTapped() async {
    guard let habit, let main else { return }
    main.destination = nil
    await main.perform(.archive(habit))
  }

  public func closeTapped() async {
    await nameCommitted()
    main?.destination = nil
  }
}
