import Dependencies
import Foundation
import Observation
import WhatDoCore

/// A task's sheet: drafts of its title, notes and context, and where to move it. It only collects the changes; the
/// presenter makes them, so failures surface in one place.
@MainActor
@Observable
public final class TaskDetailModel: Identifiable {
  public enum Change: Equatable, Sendable {
    case rename(String)
    case notes(String?)
    case context(String?)
    case move(Placement)
  }

  public let task: Todo
  public let today: LocalDate
  public var title: String
  public var notes: String
  public var context: String
  /// The day "Pick day" moves the task to.
  public var pickedDay: Date

  @ObservationIgnored public var onFinish: @MainActor ([Change]) async -> Void = unimplemented(
    "TaskDetailModel.onFinish")
  @ObservationIgnored @Dependency(\.calendar) private var calendar

  public init(task: Todo, today: LocalDate) {
    @Dependency(\.calendar) var calendar
    self.task = task
    self.today = today
    title = task.title
    notes = task.notes ?? ""
    context = task.context.map { "@\($0)" } ?? ""
    pickedDay = today.adding(days: 1).date(in: calendar)
  }

  /// What differs from the task. An emptied title keeps the old one; a context that can't be one is ignored.
  public var changes: [Change] {
    var changes: [Change] = []
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty, title != task.title { changes.append(.rename(title)) }
    let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    if (notes.isEmpty ? nil : notes) != task.notes { changes.append(.notes(notes.isEmpty ? nil : notes)) }
    let typed = context.trimmingCharacters(in: .whitespacesAndNewlines)
    let context = typed.isEmpty ? nil : Context.normalize(typed) ?? task.context
    if context != task.context { changes.append(.context(context)) }
    return changes
  }

  public func saveButtonTapped() async {
    await onFinish(changes)
  }

  public func cancelButtonTapped() async {
    await onFinish([])
  }

  public func moveButtonTapped(_ move: Move) async {
    await onFinish(changes + [.move(move.placement(today: today))])
  }

  public func pickDayButtonTapped() async {
    await moveButtonTapped(.day(LocalDate(pickedDay, in: calendar)))
  }
}
