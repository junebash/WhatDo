import Foundation
import Observation
import WhatDoCore

/// A task's sheet. Like the web's, it saves as it goes: the title when it's committed, notes when they're left, and
/// every chip at once. A move closes the sheet and can be undone from the line above the capture field.
@MainActor
@Observable
public final class TaskDetailModel: Identifiable {
  public let id: Todo.ID
  public var title: String
  public var notes: String
  /// Waiting asks when to check back before it moves anything.
  public var holding: Bool
  public var newContext = ""
  public var newProject = ""
  @ObservationIgnored public internal(set) weak var main: MainModel?

  public init(task: Todo) {
    id = task.id
    title = task.title
    notes = task.notes ?? ""
    holding = task.placement.waitingDay != nil
  }

  /// The task as the book has it now, so the sheet follows changes from anywhere.
  public var task: Todo? { main?.book?.tasks.first { $0.id == id } }
  public var today: LocalDate? { main?.book?.today }

  /// The project's next action, when this task could take its place.
  public var canBeNextAction: Bool {
    guard let task, let first = main?.book?.projectSteps(task.project)?.steps.first else { return false }
    return first.id != task.id
  }

  public func titleCommitted() async {
    guard let task else { return }
    let typed = title.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
    guard !typed.isEmpty, typed != task.title else { return title = task.title }
    await main?.perform([.taskRenamed(id: id, title: typed)])
  }

  public func notesCommitted() async {
    guard let task else { return }
    let typed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    guard typed != (task.notes ?? "") else { return }
    await main?.perform([.taskNotesSet(id: id, notes: typed.isEmpty ? nil : typed)])
  }

  /// Moves the task and closes the sheet, after saving what's being typed.
  public func move(to placement: Placement) async {
    guard let task, let main else { return }
    await titleCommitted()
    await notesCommitted()
    main.destination = nil
    await main.move(task, to: placement)
  }

  public func contextTapped(_ context: String) async {
    guard let task else { return }
    await main?.setContext(task, task.context == context ? nil : context)
  }

  public func newContextSubmitted() async {
    guard let task, let context = Context.normalize(newContext) else { return }
    newContext = ""
    await main?.setContext(task, context)
  }

  public func projectTapped(_ project: Project.ID?) async {
    guard let task else { return }
    await main?.setProject(task, project)
  }

  public func newProjectSubmitted() async {
    guard let task else { return }
    let name = newProject
    newProject = ""
    await main?.startProject(name, with: task)
  }

  public func makeNextActionTapped() async {
    guard let task else { return }
    await main?.makeNextAction(task)
  }

  public func closeTapped() async {
    await titleCommitted()
    await notesCommitted()
    main?.destination = nil
  }
}
