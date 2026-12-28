import CasePaths
import Dependencies
import Foundation
import Observation
import Sharing
import SwiftNavigation
import WhatDoClient
import WhatDoCore

/// The signed-in app: the places in the sidebar, the capture field under them, the line above it that offers Undo,
/// and what they present. Every change is one or more events written through `whatDo`; the book follows from the
/// device's next snapshot. What the web keeps per device (the Inbox as a list, Today's line, the Now timer, Welcome
/// back) is kept in this Mac's defaults.
@MainActor
@Observable
public final class MainModel {
  public enum Place: String, CaseIterable, Hashable, Identifiable, Sendable {
    case inbox, today, later
    public var id: Self { self }
  }

  /// Later's segments: the days ahead, projects, the backlog and what's waiting, and routines.
  public enum Grouping: Hashable, CaseIterable, Sendable {
    case day, project, backlog, routines
  }

  @CasePathable
  public enum Destination {
    case alert(AlertState<AlertAction>)
    case taskDetail(TaskDetailModel)
    case routineDetail(RoutineDetailModel)
  }

  public enum AlertAction: Equatable, Sendable {
    case confirmSignOut
  }

  /// The line above the capture field: what was just captured, or the decision just made with a way to take it back.
  /// It leaves by itself after a few seconds.
  public enum Line: Equatable {
    case captured(id: Todo.ID, title: String, onToday: Bool)
    case offer(Offer)
  }

  public struct Offer: Equatable {
    public var text: String
    var undo: [TaskEvent] = []
    /// What else Undo puts back, kept on this Mac rather than in the book.
    var local: Local? = nil

    enum Local: Equatable {
      case timer(NowTimer?)
      case todayLine(TodayLine)
      case context(String?)
    }
  }

  /// What Today's "which three matter" has been told on this Mac today. Each day starts with neither.
  public struct TodayLine: Equatable, Sendable {
    public enum Answer: String, Sendable {
      case unasked, picked, skipped
    }

    /// Anything but unasked isn't asked again today.
    public var answer = Answer.unasked
    /// What comes after the three is folded away.
    public var folded = false
  }

  /// The timer started from Today's Now card: which task, and when its time is up.
  public struct NowTimer: Equatable, Sendable {
    public var id: Todo.ID
    public var endsAt: Date
  }

  /// What Start gives a task: long enough to get going, short enough to say yes to.
  public static let startDuration: TimeInterval = 10 * 60
  /// Days without opening the app on this Mac before "Welcome back" offers to clear what piled up.
  public static let welcomeBackAfterDays = 7
  /// From this hour on this Mac's clock, Today wraps up the day.
  public static let wrapUpFromHour = 18
  /// Days the done log adds each time it's asked for more.
  public static let doneLogPage = 7
  /// How long the line above the capture field stays.
  static let lineLingers: Duration = .seconds(8)
  /// How long a decided row shows its mark before the lists follow.
  static let markLingers: Duration = .milliseconds(380)

  public var place: Place? = .today
  public var destination: Destination?
  public var captureText = ""
  /// Bound to the capture field's focus, so the model can put the cursor there.
  public var isCaptureFocused = false
  public var grouping = Grouping.day
  public private(set) var line: Line?
  /// The most recent failure, until it's dismissed.
  public var notice: String?
  /// Why changes aren't reaching the server, shown while it lasts.
  public private(set) var connectionProblem: String?
  /// Today's "Pick three": the picks so far, in order.
  public private(set) var picks: [Todo.ID] = []
  /// While the Now timer runs, whether the rest of Today shows under the card.
  public var restShown = false
  /// How many days of the done log show; none while it's folded.
  public var doneLogShown = 0
  /// Where rows just decided about are going. The change is already written; the lists wait a moment to follow it, so
  /// each row shows its mark before it leaves.
  private var marks: [Todo.ID: Placement] = [:]
  /// The same for routines, each as it'll be.
  private var routineMarks: [Routine.ID: Routine] = [:]
  /// Counts up with every mark, for the tap that goes with it.
  public private(set) var marksMade = 0
  @ObservationIgnored private var markTimer: Task<Void, Never>?
  /// The iPhone's Reorder was turned on. It holds only where rows can be reordered.
  private var reorderChosen = false
  public internal(set) var queue = SortQueue()
  public internal(set) var nowCard = NowCard()

  /// What this Mac has, read on its own today. Nil until the device has loaded.
  public var book: Book? {
    contents.map { contents in
      var book = Book(today: today)
      book.contents = contents
      return book
    }
  }

  private var contents: TaskBook?
  private var today = LocalDate(year: 1970, month: 1, day: 1)
  private var chosenContext: String?
  private var welcomeAnswered = false
  /// Past `wrapUpFromHour` on this Mac's clock, kept in step by the minute.
  private var evening = false
  @ObservationIgnored private var lineTimer: Task<Void, Never>?

  @ObservationIgnored @Shared(.appStorage("sortAsList")) public var sortAsList = false
  @ObservationIgnored @Shared(.appStorage("todayLine")) private var storedTodayLine = ""
  @ObservationIgnored @Shared(.appStorage("nowTimer")) private var storedNowTimer = ""
  @ObservationIgnored @Shared(.appStorage("lastOpened")) private var lastOpened = ""
  @ObservationIgnored @Shared(.appStorage("welcomeBack")) private var welcomeBackDay = ""
  @ObservationIgnored @Shared(.appStorage("dayPhase")) private var storedPhase = ""

  @ObservationIgnored public var onSignedOut: @MainActor () -> Void = unimplemented("MainModel.onSignedOut")
  @ObservationIgnored @Dependency(\.calendar) public var calendar
  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored @Dependency(\.date) private var date
  @ObservationIgnored @Dependency(\.uuid) private var uuid
  @ObservationIgnored @Dependency(\.whatDo) private var whatDo

  public init() {}

  // MARK: Running

  /// Shows what this Mac has and keeps up with it as changes arrive from here and from other devices, and with the
  /// day as it turns.
  public func task() async {
    dayTurned(to: LocalDate(date.now, in: calendar))
    let dayTurns = Task { [weak self] in
      while !Task.isCancelled {
        try? await self?.clock.sleep(for: .seconds(60))
        guard let self else { return }
        let day = LocalDate(date.now, in: calendar)
        if day != today { dayTurned(to: day) }
        clockTicked()
      }
    }
    defer { dayTurns.cancel() }
    let updates = await whatDo.updates()
    for await snapshot in updates {
      guard snapshot.sync != .signedOut else { return onSignedOut() }
      await markTimer?.value
      contents = snapshot.book
      marks = marks.filter { id, mark in snapshot.book.tasks.contains { $0.id == id && $0.placement != mark } }
      routineMarks = routineMarks.filter { id, mark in snapshot.book.routines.contains {
        $0.id == id && ($0.days, $0.putOff, $0.plannedDays) != (mark.days, mark.putOff, mark.plannedDays)
      } }
      connectionProblem =
        snapshot.sync == .offline ? "Can't reach the server. Changes are kept on this device and sync once it's back." : nil
      bookChanged()
    }
  }

  private func dayTurned(to day: LocalDate) {
    today = day
    // Welcome back is offered on the day of the return, which is stored so it survives a relaunch.
    if let last = LocalDate(lastOpened), last.days(until: day) >= Self.welcomeBackAfterDays {
      $welcomeBackDay.withLock { $0 = day.description }
    }
    $lastOpened.withLock { $0 = day.description }
    clockTicked()
    bookChanged()
  }

  private func clockTicked() {
    let isEvening = calendar.component(.hour, from: date.now) >= Self.wrapUpFromHour
    if evening != isEvening { evening = isEvening }
  }

  /// Keeps what's derived from the book in step with it: the Now timer stops once its task is no longer on today,
  /// and the Inbox's round and card follow the queue.
  private func bookChanged() {
    guard let book else { return }
    if let timer = storedTimer, !book.tasks.contains(where: { $0.id == timer.id && $0.placement == .scheduled(today) }) {
      setTimer(nil)
    }
    if chosenContext != nil, contextFilter == nil { chosenContext = nil }
    queue.follow(book.inbox(in: contextFilter), book: book, calendar: calendar)
  }

  // MARK: Places

  public func badge(for place: Place) -> Int {
    switch place {
    case .inbox: book?.inbox.count ?? 0
    case .today, .later: 0
    }
  }

  public func go(to place: Place) {
    self.place = place
    reorderChosen = false
  }

  /// Whether rows are being put in order by their handles, as the iPhone does it, apart from swipes and menus.
  public var isReordering: Bool { reorderChosen && canReorder }

  /// Where the order of rows is the user's own: Today while it's being done, the days ahead and projects.
  public var canReorder: Bool {
    switch place {
    case .today: phase == .doing && todayScreen.map { $0.running == nil && $0.shown.count > 1 } ?? false
    case .later: grouping == .day || grouping == .project
    case .inbox, nil: false
    }
  }

  public func reorderButtonTapped() {
    reorderChosen = !isReordering
  }

  /// The context every place is narrowed to. Falls back to none once nothing open has it.
  public var contextFilter: String? {
    get { chosenContext.flatMap { book?.contents.contexts().contains($0) == true ? $0 : nil } }
    set {
      chosenContext = newValue
      bookChanged()
    }
  }

  /// Contexts with something left to do, the ones worth filtering by.
  public var activeContexts: [String] { book?.contents.contexts() ?? [] }

  /// Contexts offered when tagging: any used lately, so finishing the last errand doesn't forget @errands.
  public var recentContexts: [String] { book.map { $0.contents.contexts(since: $0.today.adding(days: -30)) } ?? [] }

  // MARK: Capture and the line

  public func captureCommandTapped() {
    isCaptureFocused = true
  }

  public func captureSubmitted() async {
    // The field keeps focus, so a brain dump is type, Return, type, Return.
    isCaptureFocused = true
    let typed = captureText
    if narrow(to: typed.trimmingCharacters(in: .whitespacesAndNewlines)) { return }
    let (title, context) = Context.extract(typed.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !title.isEmpty else { return }
    captureText = ""
    let id = newID(Todo.self)
    if await perform([.taskCreated(id: id, title: title, placement: .inbox, context: context)]) {
      show(.captured(id: id, title: title, onToday: false))
    } else if captureText.isEmpty {
      captureText = typed
    }
  }

  /// A lone "@errands" typed into the capture field narrows every place to that context, and "@" or "@all" shows
  /// everything again, with Undo. Anything else is a task to capture.
  private func narrow(to typed: String) -> Bool {
    guard typed.hasPrefix("@"), !typed.contains(where: \.isWhitespace) else { return false }
    let name = Context.normalize(String(typed.dropFirst()))
    let before = contextFilter
    if name == nil || name == "all" {
      contextFilter = nil
      captureText = ""
      if before != nil { show(.offer(Offer(text: "Showing everything", local: .context(before)))) }
      return true
    }
    guard let name, activeContexts.contains(name) else {
      notice = "Nothing open is at @\(name ?? "")."
      return true
    }
    contextFilter = name
    captureText = ""
    show(.offer(Offer(text: "Showing only @\(name)", local: .context(before))))
    return true
  }

  /// The task captured last, offered "Do today" while it's still in the Inbox.
  public var capturedTask: Todo? {
    guard case .captured(let id, _, false) = line else { return nil }
    return book?.tasks.first { $0.id == id && $0.placement == .inbox }
  }

  public func doTodayButtonTapped() async {
    guard let task = capturedTask else { return }
    if await perform([.taskMoved(id: task.id, to: .scheduled(today))]) {
      show(.captured(id: task.id, title: task.title, onToday: true))
    }
  }

  public func undoButtonTapped() async {
    guard case .offer(let offer) = line else { return }
    show(nil)
    if !offer.undo.isEmpty { await perform(offer.undo) }
    switch offer.local {
    case .timer(let timer): setTimer(timer)
    case .todayLine(let line): todayLine = line
    case .context(let context): contextFilter = context
    case nil: break
    }
  }

  private func show(_ next: Line?) {
    line = next
    lineTimer?.cancel()
    guard next != nil else { return }
    lineTimer = Task { [weak self, clock] in
      guard (try? await clock.sleep(for: Self.lineLingers)) != nil else { return }
      self?.line = nil
    }
  }

  // MARK: Writing

  /// Makes a decision and offers to take it back.
  @discardableResult
  public func perform(_ decision: Decision) async -> Bool {
    guard await perform(decision.events) else { return false }
    show(.offer(Offer(text: decision.summary.text(today: today), undo: decision.undo)))
    return true
  }

  /// Writes events. A failure shows a notice; being signed out goes back to sign-in.
  @discardableResult
  public func perform(_ events: [TaskEvent]) async -> Bool {
    do {
      try await whatDo.write(events)
      return true
    } catch WhatDoError.signedOut {
      onSignedOut()
    } catch is CancellationError {
    } catch {
      notice = error.localizedDescription
    }
    return false
  }

  func newID<Owner>(_: Owner.Type) -> Identifier<Owner> {
    Identifier(rawValue: uuid().uuidString.lowercased())
  }

  // MARK: Tasks

  /// Moves a task, with Undo. Moving it where it already is changes nothing.
  public func move(_ task: Todo, to placement: Placement) async {
    guard task.placement != placement else { return }
    await perform(.move(task, to: placement))
  }

  public func move(_ task: Todo, _ move: Move) async {
    await self.move(task, to: move.placement(today: today))
  }

  /// Moves a task from its row, which shows where it went before it leaves.
  public func decide(_ task: Todo, _ placement: Placement) async {
    guard marks[task.id] == nil, task.placement != placement else { return }
    marks[task.id] = placement
    markMade()
    if !(await perform(.move(task, to: placement))) { marks[task.id] = nil }
  }

  private func markMade() {
    marksMade += 1
    markTimer = Task { [clock] in try? await clock.sleep(for: Self.markLingers) }
  }

  public func isMarked(_ task: Todo) -> Bool { marks[task.id] != nil }

  /// The task as its row shows it: where it was, or where it was just sent.
  public func marked(_ task: Todo) -> Todo {
    guard let mark = marks[task.id] else { return task }
    var task = task
    task.placement = mark
    return task
  }

  /// Finishing a task, or reopening one, takes it out of the list in front of the user, so either can be undone. One
  /// finished today goes back on today; one finished on a day gone by goes to the Backlog, not back on that day where
  /// it would wait as a leftover, and so does a dropped one.
  public func checkboxTapped(_ task: Todo) async {
    switch task.placement {
    case .done(let day) where day < today: await decide(task, .backlog)
    case .done(let day): await decide(task, .scheduled(day))
    case .canceled: await decide(task, .backlog)
    case .inbox, .scheduled, .waiting, .backlog: await decide(task, .done(today))
    }
  }

  /// Adds a task where it'll be. Ending it with "@errands" gives it that context; otherwise it takes the context
  /// the places are narrowed to, so it stays in view. With `before`, it goes right before that task.
  @discardableResult
  public func add(
    _ text: String, to placement: Placement, project: Project.ID? = nil, before: Todo.ID? = nil
  ) async -> Bool {
    let (title, context) = Context.extract(text.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !title.isEmpty else { return false }
    let id = newID(Todo.self)
    var events: [TaskEvent] = [
      .taskCreated(id: id, title: title, placement: placement, context: context ?? contextFilter, project: project)
    ]
    if let before { events.append(.reordered(.task(id), anchor: .task(before), side: .before)) }
    return await perform(events)
  }

  /// Puts a task or a planned routine right before or after `anchor`.
  public func reorder(_ item: DayItem.ID, _ side: TaskEvent.Side, _ anchor: DayItem.ID) async {
    guard item != anchor else { return }
    await perform([.reordered(item, anchor: anchor, side: side)])
  }

  /// Moves the item at `from` in `list` so it lands at `to` (as `List.onMove` counts: before the item there now).
  public func reorder(in list: [DayItem], from: Int, to: Int) async {
    guard list.indices.contains(from), to != from, to != from + 1 else { return }
    if to >= list.count {
      await reorder(list[from].id, .after, list[list.count - 1].id)
    } else {
      await reorder(list[from].id, .before, list[to].id)
    }
  }

  public func setContext(_ task: Todo, _ context: String?) async {
    guard task.context != context else { return }
    await perform([.taskContextSet(id: task.id, context: context)])
  }

  public func setProject(_ task: Todo, _ project: Project.ID?) async {
    guard task.project != project else { return }
    await perform([.taskProjectSet(id: task.id, project: project)])
  }

  /// Creates a project, and makes `task` its first step when given.
  public func startProject(_ name: String, with task: Todo? = nil) async {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    let id = newID(Project.self)
    await perform([.projectCreated(id: id, name: name)] + (task.map { [.taskProjectSet(id: $0.id, project: id)] } ?? []))
  }

  public func closeProject(_ project: Project) async {
    await perform([.projectClosed(id: project.id)])
  }

  /// Puts a task ahead of its project's next action, so it becomes the next action.
  public func makeNextAction(_ task: Todo) async {
    guard let first = book?.projectSteps(task.project)?.steps.first, first.id != task.id else { return }
    await reorder(.task(task.id), .before, .task(first.id))
  }

  public func allToBacklog(_ tasks: [Todo]) async { await allToBacklog(tasks.map(DayItem.task)) }

  /// Tasks go to the Backlog; routines come off the day they were planned for.
  public func allToBacklog(_ pile: [DayItem]) async {
    guard !pile.isEmpty else { return }
    await perform(.allToBacklog(pile, today: today))
  }

  public func taskTapped(_ task: Todo) {
    let model = withDependencies(from: self) { TaskDetailModel(task: task) }
    model.main = self
    destination = .taskDetail(model)
  }

  // MARK: Routines

  public func log(_ routine: Routine, on day: LocalDate? = nil, done: Bool = true) async {
    await decide(routine, .log(routine, on: day ?? today, done: done))
  }

  public func putOff(_ routine: Routine, days: Int) async {
    await decide(routine, .putOff(routine, days: days, today: today))
  }

  /// Plans a routine for `day`. One listed on another day it's planned for (`from`) moves from there with its notes,
  /// and so does one whose plan was missed.
  public func plan(_ routine: Routine, on day: LocalDate, from: LocalDate? = nil) async {
    let from = from ?? routine.missedDays(today: today).first
    guard !routine.isPlanned(on: day) || from != nil && from != day else { return }
    await decide(routine, from.map { .movePlan(routine, from: $0, to: day, today: today) } ?? .plan(routine, on: day))
  }

  /// Makes a decision about a routine, whose row shows it before the lists follow, as a task's does.
  func decide(_ routine: Routine, _ decision: Decision) async {
    guard routineMarks[routine.id] == nil else { return }
    var after = TaskBook(routines: [routine])
    for event in decision.events { after.apply(Recorded(event, at: 0)) }
    routineMarks[routine.id] = after.routines[0]
    markMade()
    if !(await perform(decision)) { routineMarks[routine.id] = nil }
  }

  public func isMarked(_ routine: Routine) -> Bool { routineMarks[routine.id] != nil }

  /// The routine as its row shows it: as it was, or as it was just decided.
  public func marked(_ routine: Routine) -> Routine { routineMarks[routine.id] ?? routine }

  public func routineTapped(_ routine: Routine) {
    let model = withDependencies(from: self) { RoutineDetailModel(routine: routine) }
    model.main = self
    destination = .routineDetail(model)
  }

  /// Starts tracking a routine and opens its sheet, where its rhythm is set.
  @discardableResult
  public func addRoutine(_ name: String) async -> Bool {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return false }
    let id = newID(Routine.self)
    guard await perform([.routineCreated(id: id, name: name)]) else { return false }
    routineTapped(Routine(id: id, name: name))
    return true
  }

  public func routinesDueButtonTapped() {
    place = .later
    grouping = .routines
  }

  // MARK: Signing out

  public func signOutButtonTapped() {
    destination = .alert(.signOut)
  }

  public func alertButtonTapped(_ action: AlertAction?) async {
    switch action {
    case .confirmSignOut:
      await whatDo.signOut()
      onSignedOut()
    case nil:
      break
    }
  }
}

// MARK: Today

extension MainModel {
  /// Today as it's shown: the plan, its line, the Now card and what's asked.
  public struct TodayScreen: Equatable {
    public var plan: Book.TodayPlan
    public var line: TodayLine
    /// The task whose timer runs, still on today.
    public var running: Todo?
    /// With a context chosen and nothing of it on Today, the first of its tasks from Later, offered as Now.
    public var fromLater: Todo?

    public var folded: Bool { line.folded && plan.split && !threeDone && underTheLine > 0 }
    /// All of the day's three are done and something else is still open.
    public var threeDone: Bool { plan.split && plan.places == 0 && !plan.planned.isEmpty }
    /// "N on Today. Which three matter?"
    public var asking: Bool { plan.split && plan.places > 0 && line.answer == .unasked && running == nil }
    /// The first of the day's three. Once all three are done, Today is back to a list.
    public var now: Todo? { threeDone ? nil : plan.planned.first }
    /// What's listed: the whole day, or while the rest is folded away only the three and the planned routines, which
    /// aren't there only if there's time.
    public var shown: [DayItem] {
      guard folded else { return plan.items }
      let three = Set(plan.three.map(\.id))
      return plan.items.filter { $0.task.map { three.contains($0.id) } ?? true }
    }
    /// Where the line goes in `shown`, before the item at this index; nil without one.
    public var lineAt: Int? { folded || threeDone ? nil : plan.lineIndex }
    /// Where Later today puts the Now card's task among the rest: after the third of the three, so it stays among
    /// them; with fewer tasks, last. Nil when nothing else is there to come first.
    public var laterAt: Int? {
      plan.planned.count < 2 ? nil : min(max(plan.places, 2), plan.planned.count) - 1
    }
    /// "1 of 3".
    public var position: String { "1 of \(plan.split ? plan.three.count : plan.planned.count)" }
    public var underTheLine: Int { plan.ifThereIsTime.count }
  }

  public var todayScreen: TodayScreen? {
    guard let book else { return nil }
    let plan = book.todayPlan(in: contextFilter, keepsThree: todayLine.answer == .picked)
    return TodayScreen(
      plan: plan, line: todayLine, running: runningTask,
      fromLater: contextFilter.flatMap { plan.planned.isEmpty ? book.fromLater($0) : nil })
  }

  public internal(set) var todayLine: TodayLine {
    get {
      let parts = storedTodayLine.split(separator: " ")
      guard parts.count == 3, parts[0] == today.description[...], let answer = TodayLine.Answer(rawValue: String(parts[1]))
      else { return TodayLine() }
      return TodayLine(answer: answer, folded: parts[2] == "1")
    }
    set {
      $storedTodayLine.withLock { $0 = "\(today) \(newValue.answer.rawValue) \(newValue.folded ? 1 : 0)" }
    }
  }

  public func foldButtonTapped() {
    todayLine.folded.toggle()
  }

  /// Picks or unpicks a task. Picking the last of the three puts the picks first, folds the rest away, and offers
  /// Undo, which asks again.
  public func pickTapped(_ task: Todo) async {
    guard let screen = todayScreen else { return }
    var picked = picks
    if let i = picked.firstIndex(of: task.id) { picked.remove(at: i) } else { picked.append(task.id) }
    guard picked.count >= screen.plan.places else { return picks = picked }
    picks = []
    todayLine = TodayLine(answer: .picked, folded: true)
    let tasks = picked.compactMap { id in screen.plan.planned.first { $0.id == id } }
    let decision = Decision.putFirst(tasks, in: screen.plan.items)
    guard await perform(decision.events) else { return }
    show(.offer(Offer(text: decision.summary.text(today: today), undo: decision.undo, local: .todayLine(TodayLine()))))
  }

  public func skipPickingTapped() {
    let before = todayLine
    todayLine.answer = .skipped
    show(.offer(Offer(text: "Asks again tomorrow.", local: .todayLine(before))))
  }

  /// Unfolds what's under the line, where a task added to Today lands.
  public func addedToToday() {
    todayLine.folded = false
    restShown = true
  }

  public func showEarlierDaysTapped() {
    doneLogShown = doneLogShown > 0 ? 0 : Self.doneLogPage
  }

  public func showMoreDaysTapped() {
    doneLogShown += Self.doneLogPage
  }

  // MARK: Phases

  /// Today's three layouts. Plan decides what's left from earlier, what's due and which three matter; Do is the Now
  /// card and the list; Wrap up shows what got done and asks about the rest.
  public enum DayPhase: String, CaseIterable, Hashable, Identifiable, Sendable {
    case plan, doing, wrapUp
    public var id: Self { self }
  }

  /// The phase the day is in by itself: Do while a timer runs, Wrap up in the evening, Plan while something is left
  /// to decide before the day can start, and Do otherwise.
  public var automaticPhase: DayPhase {
    guard let book, let screen = todayScreen else { return .doing }
    if screen.running != nil { return .doing }
    if evening { return .wrapUp }
    if welcomeBack != nil || !book.inbox(in: contextFilter).fromEarlier.isEmpty || screen.asking { return .plan }
    return .doing
  }

  /// The phase Today shows: the one chosen by hand, until the day moves on to another phase by itself.
  public var phase: DayPhase {
    let automatic = automaticPhase
    let parts = storedPhase.split(separator: " ")
    guard parts.count == 3, parts[0] == today.description[...], parts[1] == automatic.rawValue[...],
      let chosen = DayPhase(rawValue: String(parts[2]))
    else { return automatic }
    return chosen
  }

  public func phaseTapped(_ phase: DayPhase) {
    $storedPhase.withLock { $0 = "\(today) \(automaticPhase.rawValue) \(phase.rawValue)" }
  }

  /// Wrap up's "All to tomorrow", with Undo.
  public func allToTomorrow(_ tasks: [Todo]) async {
    guard !tasks.isEmpty else { return }
    let moves = tasks.map { Decision.move($0, to: .scheduled(today.adding(days: 1))) }
    guard await perform(moves.flatMap(\.events)) else { return }
    show(.offer(Offer(text: "\(tasks.count) moved to Tomorrow", undo: moves.flatMap(\.undo))))
  }

  // MARK: Welcome back

  /// On the day the app is opened again after a while away, offered in place of a pile to face first.
  public var welcomeBack: [DayItem]? {
    guard !welcomeAnswered, welcomeBackDay == today.description, let leftovers = book?.inbox.fromEarlier,
      !leftovers.isEmpty
    else { return nil }
    return leftovers
  }

  public func goThroughThemTapped() {
    place = .inbox
    welcomeAnswered = true
    $welcomeBackDay.withLock { $0 = "" }
  }
}

// MARK: Now

extension MainModel {
  /// The Now card's own state: which of its questions is up, for which task.
  public struct NowCard: Equatable, Sendable {
    public enum Mode: Equatable, Sendable {
      case quick, tooBig, putOff, stuck, wait
    }

    var taskID: Todo.ID?
    public var mode = Mode.quick
    public var firstStep = ""
  }

  public func nowMode(for task: Todo) -> NowCard.Mode {
    nowCard.taskID == task.id ? nowCard.mode : .quick
  }

  public func setNowMode(_ mode: NowCard.Mode, for task: Todo) {
    if nowCard.taskID != task.id { nowCard = NowCard(taskID: task.id) }
    nowCard.mode = mode
  }

  public var firstStepText: String {
    get { nowCard.firstStep }
    set { nowCard.firstStep = newValue }
  }

  public var timer: NowTimer? { runningTask == nil ? nil : storedTimer }

  /// Put Off asks what's in the way once the task has been put off a week or more.
  public func putOffButtonTapped(_ task: Todo) {
    setNowMode(task.daysPutOff(today: today) >= Todo.putOffFromDays ? .stuck : .putOff, for: task)
  }

  /// Starts ten minutes on a task. One offered from Later comes onto Today first.
  public func startButtonTapped(_ task: Todo) async {
    if task.placement != .scheduled(today) {
      guard await perform(.move(task, to: .scheduled(today))) else { return }
    }
    setTimer(NowTimer(id: task.id, endsAt: date.now.addingTimeInterval(Self.startDuration)))
  }

  /// Stops the timer, which Undo starts again with the time it had.
  public func stopButtonTapped() {
    let stopped = storedTimer
    setTimer(nil)
    show(.offer(Offer(text: "Stopped. It stays up next.", local: .timer(stopped))))
  }

  public func laterTodayButtonTapped() async {
    guard let screen = todayScreen, let at = screen.laterAt, let decision = Decision.putLaterToday(screen.plan.items, at: at)
    else { return }
    await perform(decision)
  }

  /// Puts a task of Today first, where the Now card takes it from.
  public func upNow(_ task: Todo) async {
    guard let day = todayScreen?.plan.items else { return }
    await perform(.putUpNow(task, in: day))
  }

  /// The row at `from` of `shown` moved to `to`, as `List.onMove` counts: before the row there now. The Now card's
  /// task is the first of the day, so a task moved above it is up now, and moving it below another puts that one up.
  /// A task moved past where the rest is folded away goes right before it, so it stays one of the three.
  public func dropped(from: Int, to: Int) async {
    guard let screen = todayScreen, screen.shown.indices.contains(from) else { return }
    let shown = screen.shown
    let item = shown[from]
    let day = screen.plan.items
    var anchor = to < shown.count ? shown[to] : nil
    if screen.folded, item.task != nil, let fold = screen.plan.lineIndex,
      day.firstIndex(where: { $0.id == anchor?.id }) ?? day.count > fold
    {
      anchor = day[fold]
    }
    guard let decision = Decision.put(item, before: anchor, in: day) else { return }
    await perform(decision)
  }

  public func saveStepButtonTapped(_ task: Todo) async {
    guard let decision = Decision.addFirstStep(task, step: nowCard.firstStep) else { return }
    if await perform(decision) {
      nowCard = NowCard(taskID: task.id)
    }
  }

  private var runningTask: Todo? {
    guard let timer = storedTimer else { return nil }
    return book?.tasks.first { $0.id == timer.id && $0.placement == .scheduled(today) }
  }

  private var storedTimer: NowTimer? {
    let parts = storedNowTimer.split(separator: " ")
    guard parts.count == 2, let millis = Double(parts[1]) else { return nil }
    return NowTimer(id: Todo.ID(rawValue: String(parts[0])), endsAt: Date(timeIntervalSince1970: millis / 1000))
  }

  private func setTimer(_ timer: NowTimer?) {
    $storedNowTimer.withLock {
      $0 = timer.map { "\($0.id) \(Int64($0.endsAt.timeIntervalSince1970 * 1000))" } ?? ""
    }
  }
}

extension AlertState where Action == MainModel.AlertAction {
  static var signOut: Self {
    AlertState {
      TextState("Sign out of WhatDo?")
    } actions: {
      ButtonState(role: .destructive, action: .confirmSignOut) { TextState("Sign Out") }
      ButtonState(role: .cancel) { TextState("Cancel") }
    } message: {
      TextState("Your tasks stay on the server and your other devices, and come back when you sign in again.")
    }
  }
}
