import Foundation
import Observation
import WhatDoCore

/// A routine's sheet: rename, log any of the last days or earlier, put it on Today, off or back, set how often, see its
/// history, Stop Tracking. Saves as it goes.
@MainActor
@Observable
public final class RoutineDetailModel: Identifiable {
  public let id: Routine.ID
  public var name: String
  /// A window that isn't one of the presets, or one being set up.
  public var windowOpen: Bool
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

  public func onTodayTapped() async {
    guard let routine, let today else { return }
    await main?.perform(.plan(routine, onToday: !routine.isPlanned(today: today), today: today))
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
    main?.destination = nil
  }
}
