import Foundation
import WhatDoCore

/// The Inbox gone through one card at a time, ported from the web's src/ui/SortQueue.tsx: tasks left over from
/// earlier days, then waiting tasks whose day to check back has come, then the inbox, then routines whose planned day
/// went by without them, then projects with no next action. Skipping sets a card aside until the others are through. A card given a day, the backlog or a day to check
/// back stays up until Next, so its context can still be set.
public struct SortQueue: Equatable, Sendable {
  public enum Current: Equatable, Sendable {
    case task(Todo)
    /// Planned for a day gone by and not done since.
    case routine(Routine, on: LocalDate)
    case project(Project)
    /// Everything left was skipped.
    case allSkipped(count: Int)
    case empty
  }

  /// The guided path's steps, after the quick buttons.
  public enum Mode: Equatable, Sendable {
    case quick, want, firstStep, when, wait
  }

  /// The skip count that set each task aside this round. Read against the task's own count, so a skip that didn't
  /// save sets nothing aside, and taking one back with Undo brings its card back.
  var aside: [Todo.ID: Int] = [:]
  var passed: Set<Project.ID> = []
  var passedRoutines: Set<DayItem.ID> = []
  /// The card that was decided and stays up until Next.
  public internal(set) var kept: Todo.ID?
  /// Everything that has been part of this round, so "3 of 10" counts up as cards leave.
  var round: Set<String> = []
  public internal(set) var current = Current.empty
  public internal(set) var progress = ""
  /// How many the round went through, once nothing is left.
  public var sorted: Int { current == .empty ? round.count : 0 }
  /// The tasks still in the queue.
  var queued: [Todo] = []
  /// What "All N to Backlog" clears: the tasks, and the routines still planned for a day gone by.
  public internal(set) var pile: [DayItem] = []
  public var mode = Mode.quick
  public var showAllOptions = false
  public var firstStep = ""
  public var keepAsProject = true
  /// Read when the card came up: a card stays with its task after it's decided.
  public internal(set) var origin = ""
  /// The card's headline: what it asks, by why the task is in the Inbox.
  public internal(set) var question = ""
  public internal(set) var wasWaiting = false
  var taskCardID: Todo.ID?
  /// Which card is up, so the views can tell one from the next.
  public var cardID: String? {
    switch current {
    case .task(let task): task.id.rawValue
    case .routine(let routine, let day): DayItem.ID.routine(routine.id, on: day).description
    case .project(let project): project.id.rawValue
    case .allSkipped, .empty: nil
    }
  }

  mutating func follow(_ inbox: Book.Inbox, book: Book, calendar: Calendar) {
    let keptTask = kept.flatMap { id in book.tasks.first { $0.id == id && $0.placement.isOpen } }
    if keptTask == nil { kept = nil }
    queued = inbox.tasks.filter { $0.id != keptTask?.id }
    let aside = aside
    let isAside = { (task: Todo) in task.skips >= (aside[task.id] ?? .max) }
    let tasks = queued.filter { !isAside($0) }
    pile = queued.map(DayItem.task) + inbox.missed
    let routines = inbox.missed.filter { !passedRoutines.contains($0.id) }
    let projects = inbox.stalled.filter { !passed.contains($0.id) }
    let asked = Set(inbox.tasks.map(\.id.rawValue) + inbox.missed.map(\.id.description) + inbox.stalled.map(\.id.rawValue))
    // The last round is over once something new comes in after it, not when Undo brings one of its own back.
    if current == .empty, !asked.isSubset(of: round) { round = [] }
    round.formUnion(asked)
    let waiting = tasks.count + routines.count + projects.count + (keptTask == nil ? 0 : 1)
    let total = pile.count + inbox.stalled.count + (keptTask == nil ? 0 : 1)
    progress = "\(round.count - waiting + 1) of \(round.count)"
    let next: Current =
      if total == 0 { .empty } else if let task = keptTask ?? tasks.first { .task(task) } else if case .routine(
        let routine, let day)? = routines.first
      { .routine(routine, on: day) } else if let project = projects.first { .project(project) } else {
        .allSkipped(count: total)
      }
    if case .task(let task) = next, task.id != taskCardID {
      taskCardID = task.id
      mode = .quick
      showAllOptions = false
      firstStep = task.title
      keepAsProject = true
      origin = task.origin
      question = task.sortQuestion(today: book.today)
      wasWaiting = task.placement.waitingDay != nil
    }
    current = next
  }

  /// Given a day, the backlog or a later day to check back: the task has left the queue, and the card waits for Next.
  public func isDecided(_ task: Todo, today: LocalDate) -> Bool {
    switch task.placement {
    case .backlog: true
    case .scheduled(let day): day >= today
    case .waiting(let day): day > today
    default: false
    }
  }

  public func isStuck(_ task: Todo, today: LocalDate) -> Bool {
    task.skips >= Todo.stuckAfterSkips && mode == .quick && !showAllOptions && !isDecided(task, today: today)
  }
}

extension MainModel {
  public var sortQueue: SortQueue {
    get { queue }
    set { queue = newValue }
  }

  /// Decides about the card's task. A card given a day, the backlog or a day to check back stays up.
  public func cardMove(_ task: Todo, to placement: Placement) async {
    switch placement {
    case .scheduled, .backlog, .waiting: queue.kept = task.id
    default: queue.kept = nil
    }
    await move(task, to: placement)
    refreshQueue()
  }

  public func cardSkipped(_ task: Todo) async {
    queue.aside[task.id] = task.skips + 1
    await perform(.skip(task))
    refreshQueue()
  }

  public func routineSkipped(_ routine: Routine, on day: LocalDate) {
    queue.passedRoutines.insert(.routine(routine.id, on: day))
    refreshQueue()
  }

  public func projectSkipped(_ project: Project) {
    queue.passed.insert(project.id)
    refreshQueue()
  }

  public func nextCardTapped() {
    queue.kept = nil
    refreshQueue()
  }

  public func goThroughAgainTapped() {
    queue.aside = [:]
    queue.passed = []
    queue.passedRoutines = []
    queue.round = []
    refreshQueue()
  }

  /// Rewrites the card's task as its first step, then asks when.
  public func takeFirstStepTapped(_ task: Todo) async {
    let title = queue.firstStep.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty, title != task.title {
      // A task that already belongs to a project stays its step under the new title.
      let project = queue.keepAsProject && task.project == nil ? newID(Project.self) : nil
      guard await perform(Decision.rewriteAsFirstStep(task, title: title, project: project)) else { return }
    }
    queue.mode = .when
  }

  func refreshQueue() {
    guard let book else { return }
    queue.follow(book.inbox(in: contextFilter), book: book, calendar: calendar)
  }
}
