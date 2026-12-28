import CustomDump
import Foundation
import Testing
import WhatDoCore

struct ContextTests {
  // The same cases as src/domain/Context.test.ts, so the app reads a capture the way the PWA does.
  @Test func normalizesHoweverANameWasTyped() {
    #expect(Context.normalize("  @@Phone Calls! ") == "phone-calls")
    #expect(Context.normalize("Café_2") == "café_2")
    #expect(Context.normalize(String(repeating: "a", count: 19) + "bc") == String(repeating: "a", count: 19) + "b")
    #expect(Context.normalize("@ !?") == nil)
  }

  @Test func splitsATypedTaskIntoTitleAndContext() {
    expectNoDifference(extract("Buy milk @Errands"), ["Buy milk", "errands"])
    expectNoDifference(extract("@home fix the  sink"), ["fix the sink", "home"])
    expectNoDifference(extract("Ask @dana about lunch @calls"), ["Ask @dana about lunch", "calls"])
  }

  @Test func leavesTextWithoutATagAloneAndNeverEmptiesTheTitle() {
    expectNoDifference(extract("Email bob@example.com"), ["Email bob@example.com", nil])
    expectNoDifference(extract("Costs 5 @ most"), ["Costs 5 @ most", nil])
    expectNoDifference(extract("@errands"), ["@errands", "errands"])
  }

  private func extract(_ text: String) -> [String?] {
    let (title, context) = Context.extract(text)
    return [title, context]
  }
}

struct BookTests {
  let today = LocalDate(year: 2026, month: 3, day: 10)

  private func tasks(_ count: Int, _ placement: Placement, from first: Int = 0) -> [Todo] {
    (first..<first + count).map { Todo(id: Todo.ID(rawValue: "t\($0)"), title: "Task \($0)", placement: placement) }
  }

  @Test func drawsTodaysLineOnlyPastFiveTasksCountingWhatsDone() {
    // Five in all: one list, no line.
    let five = Book(today: today, tasks: tasks(4, .scheduled(today)) + tasks(1, .done(today), from: 4)).todayPlan
    #expect(five.three.count == 4)
    #expect(five.ifThereIsTime.isEmpty)

    // Six in all, one done: the done one took a place, so two of the three are left.
    let six = Book(today: today, tasks: tasks(5, .scheduled(today)) + tasks(1, .done(today), from: 5)).todayPlan
    expectNoDifference(six.three.map(\.id), ["t0", "t1"])
    expectNoDifference(six.ifThereIsTime.map(\.id), ["t2", "t3", "t4"])
  }

  @Test func asksAboutLeftoversEarliestFirstAndKeepsListOrderOnTies() {
    let monday = today.adding(days: -8)
    let book = Book(
      today: today,
      tasks: [
        Todo(id: "yesterday", title: "a", placement: .scheduled(today.adding(days: -1))),
        Todo(id: "monday-1", title: "b", placement: .scheduled(monday)),
        Todo(id: "captured", title: "c", placement: .inbox),
        Todo(id: "monday-2", title: "d", placement: .scheduled(monday)),
        Todo(id: "checks-back-today", title: "e", placement: .waiting(today)),
        Todo(id: "still-waiting", title: "f", placement: .waiting(today.adding(days: 1))),
        Todo(id: "today", title: "g", placement: .scheduled(today)),
      ])
    expectNoDifference(book.inbox.leftovers.map(\.id), ["monday-1", "monday-2", "yesterday"])
    expectNoDifference(book.inbox.checkBack.map(\.id), ["checks-back-today"])
    expectNoDifference(book.inbox.captured.map(\.id), ["captured"])
    expectNoDifference(book.later.waiting.map(\.id), ["still-waiting"])
  }

  @Test func ranksDueRoutinesByLatenessAgainstTheirRhythmNotByDays() {
    // README: dishes every other day 9 days late come before a filter every other month two weeks late.
    let filter = Routine(id: "filter", name: "Filter", rhythm: .init(min: 60, max: 60), days: [today.adding(days: -74)])
    let dishes = Routine(id: "dishes", name: "Dishes", rhythm: .init(min: 2, max: 2), days: [today.adding(days: -11)])
    let due = Routine(id: "laundry", name: "Laundry", rhythm: .init(min: 7, max: 7), days: [today.adding(days: -7)])
    let groups = Book(today: today, routines: [filter, due, dishes]).routineGroups
    expectNoDifference(groups.today.map(\.id), ["dishes", "filter", "laundry"])
  }

  @Test func todaysRoutinesAreDueLateOrPutThereAndKeepTheirPlaceOnceDone() {
    func routine(_ id: String, every days: Int?, max: Int? = nil, last: Int?, _ change: (inout Routine) -> Void = { _ in }) -> Routine {
      var routine = Routine(
        id: Routine.ID(rawValue: id), name: id, rhythm: days.map { .init(min: $0, max: max ?? $0) },
        days: last.map { [today.adding(days: -$0)] } ?? [])
      change(&routine)
      return routine
    }
    let routines = [
      routine("back tomorrow", every: 7, last: 6),
      routine("due", every: 7, last: 7),
      routine("late", every: 7, last: 8),
      routine("never done", every: 7, last: nil),
      routine("ready until tomorrow", every: 3, max: 7, last: 6),
      routine("ready, put on today", every: 3, max: 7, last: 5) { $0.plannedDays = [today] },
      routine("whenever", every: nil, last: 40),
      routine("whenever, put on today", every: nil, last: 40) { $0.plannedDays = [today] },
      routine("put on yesterday", every: nil, last: 30) { $0.plannedDays = [today.adding(days: -1)] },
      routine("late, planned for tomorrow", every: 7, last: 12) { $0.plannedDays = [today.adding(days: 1)] },
      routine("put off", every: 7, last: 9) { $0.putOff = .init(until: today.adding(days: 1), on: today) },
      routine("put off until today", every: 7, last: 10) { $0.putOff = .init(until: today, on: today.adding(days: -1)) },
      routine("stopped", every: 7, last: 9) { $0.archived = true },
    ]
    let book = Book(today: today, routines: routines)
    let listed = ["put off until today", "late", "due", "never done", "ready, put on today", "whenever, put on today"]
    expectNoDifference(book.routinesToday.map(\.id.rawValue), listed)
    expectNoDifference(
      book.routineGroups.soon.map(\.id.rawValue), ["late, planned for tomorrow", "ready until tomorrow", "back tomorrow", "put off"])
    // The two planned for today are in the day's own list instead of among those due with no plan.
    expectNoDifference(book.routinesNotPlanned.map(\.id.rawValue), ["put off until today", "late", "due", "never done"])
    expectNoDifference(
      book.todayPlan.items.map(\.id),
      [.routine("ready, put on today", on: today), .routine("whenever, put on today", on: today)])
    expectNoDifference(book.later.days.map(\.date), [today.adding(days: 1)])
    expectNoDifference(book.inbox.missed.map(\.title), ["put on yesterday"])
    expectNoDifference(book.routineGroups.whenever.map(\.id.rawValue), ["whenever", "put on yesterday"])

    // Done today, each keeps its place; one done early joins where its lateness puts it.
    var done = book
    for id in ["late", "whenever, put on today", "ready until tomorrow"] {
      done.contents.apply(Recorded(.routineLogged(id: Routine.ID(rawValue: id), date: today), at: 0))
    }
    expectNoDifference(
      done.routinesToday.map(\.id.rawValue),
      ["put off until today", "late", "due", "never done", "ready until tomorrow", "ready, put on today", "whenever, put on today"])
  }
}

struct TodayLineTests {
  let today = LocalDate(year: 2026, month: 3, day: 10)

  private func book(_ planned: Int, done: Int = 0, context: String? = nil) -> Book {
    Book(
      today: today,
      tasks: (0..<planned).map { Todo(id: Todo.ID(rawValue: "t\($0)"), title: "\($0)", placement: .scheduled(today)) }
        + (0..<done).map { Todo(id: Todo.ID(rawValue: "d\($0)"), title: "d", placement: .done(today), context: context) })
  }

  @Test func landsAnAddedTaskFirstUnderTheLineCountingTheOneBeingAdded() {
    // Five in all: the sixth draws the line, so it goes after the three and before the fourth.
    #expect(book(4, done: 1).todayPlan.landing == "t2")
    #expect(book(3).todayPlan.landing == nil)
    // All three done: first of all.
    #expect(book(2, done: 3).todayPlan.landing == "t0")
  }

  @Test func narrowedToAContextThereIsNoLine() {
    var narrowed = book(6)
    narrowed.tasks[4].context = "calls"
    let plan = narrowed.todayPlan(in: "calls")
    expectNoDifference(plan.planned.map(\.id), ["t4"])
    #expect(!plan.split && plan.landing == nil)
    #expect(narrowed.todayPlan.split)
  }
}

struct DecisionTests {
  let today = LocalDate(year: 2026, month: 3, day: 10)

  private func replay(_ book: TaskBook, _ events: [TaskEvent]) -> TaskBook {
    var book = book
    for event in events { book.apply(Recorded(event, at: 1)) }
    return book
  }

  @Test func undoingAMoveLeavesNoTraceInHowLongItWasPutOff() {
    var task = Todo(id: "t", title: "Taxes", placement: .scheduled(today), deferrals: 1, firstPlanned: today.adding(days: -3))
    let book = TaskBook(tasks: [task])
    let decision = Decision.move(task, to: .scheduled(today.adding(days: 2)))
    let moved = replay(book, decision.events)
    #expect(moved.tasks[0].deferrals == 2)
    // A plain move back would keep the deferral it counted.
    let undone = replay(moved, decision.undo)
    task.placement = .scheduled(today)
    #expect(undone.tasks[0] == task)
  }

  @Test func laterTodayMovesTheFirstTaskDownAndUndoPutsTheOrderBack() throws {
    let tasks = ["a", "b", "c", "d"].map { Todo(id: Todo.ID(rawValue: $0), title: $0, placement: .scheduled(today)) }
    let book = TaskBook(tasks: tasks)
    let decision = try #require(Decision.putLaterToday(tasks.map(DayItem.task), at: 2))
    #expect(decision.summary == .movedDown(title: "a", upNow: "b"))
    let moved = replay(book, decision.events)
    expectNoDifference(moved.tasks.map(\.id), ["b", "c", "a", "d"])
    expectNoDifference(replay(moved, decision.undo).tasks.map(\.id), ["a", "b", "c", "d"])
  }

  @Test func putsThePicksFirstInTheOrderPicked() {
    let tasks = ["a", "b", "c", "d", "e"].map { Todo(id: Todo.ID(rawValue: $0), title: $0, placement: .scheduled(today)) }
    let decision = Decision.putFirst([tasks[3], tasks[1]], in: tasks.map(DayItem.task))
    expectNoDifference(replay(TaskBook(tasks: tasks), decision.events).tasks.map(\.id), ["d", "b", "a", "c", "e"])
  }

  @Test func undoingALogPutsBackTheNotYetItCleared() {
    let putOff = Routine.PutOff(until: today.adding(days: 3), on: today.adding(days: -1))
    let routine = Routine(id: "h", name: "Run", rhythm: .init(min: 2, max: 2), putOff: putOff)
    let book = TaskBook(routines: [routine])
    let decision = Decision.log(routine, on: today, done: true)
    let logged = replay(book, decision.events)
    #expect(logged.routines[0].days == [today])
    #expect(replay(logged, decision.undo).routines[0] == routine)
  }

  @Test func movingAPlannedDayTakesItsNotesAlongAndUndoPutsBothBack() {
    let tomorrow = today.adding(days: 1)
    let routine = Routine(
      id: "h", name: "Run", days: [today.adding(days: -4)], plannedDays: [today, tomorrow],
      notes: [today: "Easy 5k", tomorrow: "New shoes"])
    // Between two tasks, so putting it back has a place to miss.
    let tasks = ["a", "b"].map { Todo(id: Todo.ID(rawValue: $0), title: $0, placement: .scheduled(today)) }
    let book = replay(
      TaskBook(tasks: tasks, routines: [routine]),
      [.reordered(.routine("h", on: today), anchor: .task("b"), side: .before)])

    let moved = replay(book, Decision.movePlan(routine, from: today, to: tomorrow, today: today).events)
    #expect(moved.routines[0].plannedDays == [tomorrow])
    #expect(moved.routines[0].notes == [tomorrow: "New shoes\nEasy 5k"])
    #expect(replay(moved, Decision.movePlan(routine, from: today, to: tomorrow, today: today).undo) == book)

    let early = Decision.doEarly(routine, plannedFor: tomorrow, today: today)
    let done = replay(book, early.events)
    #expect(done.routines[0].plannedDays == [today] && done.routines[0].days.first == today)
    #expect(replay(done, early.undo) == book)
  }

  @Test func decidingAboutAMissedDaySettlesTheOnesBeforeItButNotThePlansAhead() {
    let day = { (offset: Int) in today.adding(days: offset) }
    let routine = Routine(
      id: "h", name: "Run", days: [day(-5)], plannedDays: [day(-6), day(-3), day(-1), day(2)], notes: [day(-1): "Hills"])
    let book = TaskBook(routines: [routine])
    #expect(routine.missedDays(today: today) == [day(-1), day(-3)])
    #expect(Book(today: today, routines: [routine]).inbox.count == 1)

    for (to, planned) in [(day(0), [day(-6), day(0), day(2)]), (day(4), [day(-6), day(2), day(4)]), (nil, [day(-6), day(2)])] {
      let decision = Decision.movePlan(routine, from: day(-1), to: to, today: today)
      let decided = replay(book, decision.events)
      #expect(decided.routines[0].plannedDays == planned)
      #expect(decided.missedRoutines(today: today).isEmpty)
      #expect(replay(decided, decision.undo).routines == book.routines)
    }
    // Moving a day ahead decides nothing about the missed ones.
    let ahead = replay(book, Decision.movePlan(routine, from: day(2), to: day(4), today: today).events)
    #expect(ahead.routines[0].missedDays(today: today) == [day(-1), day(-3)])
    // Done since, even on the missed day itself, there's nothing left to ask.
    #expect(replay(book, [.routineLogged(id: "h", date: day(-1))]).missedRoutines(today: today).isEmpty)
  }

  @Test func rearrangingTasksLeavesPlannedRoutinesWhereTheyAreInTheDay() throws {
    let tasks = ["a", "b", "c", "d"].map { Todo(id: Todo.ID(rawValue: $0), title: $0, placement: .scheduled(today)) }
    var book = TaskBook(tasks: tasks, routines: [Routine(id: "h", name: "Run", plannedDays: [today])])
    let run = DayItem.ID.routine("h", on: today)
    book = replay(book, [.reordered(run, anchor: .task("a"), side: .after)])
    func order(_ book: TaskBook) -> [String] { book.items(on: today).map(\.title) }
    #expect(order(book) == ["a", "Run", "b", "c", "d"])

    let day = book.items(on: today)
    for (decision, expected) in [
      (Decision.putFirst([tasks[3], tasks[1]], in: day), ["d", "Run", "b", "a", "c"]),
      (Decision.putUpNow(tasks[2], in: day), ["c", "Run", "a", "b", "d"]),
      (try #require(Decision.putLaterToday(day, at: 2)), ["b", "Run", "c", "a", "d"]),
      (try #require(Decision.put(day[1], before: nil, in: day)), ["a", "b", "c", "d", "Run"]),
      (try #require(Decision.put(day[4], before: day[1], in: day)), ["a", "d", "Run", "b", "c"]),
    ] {
      let changed = replay(book, decision.events)
      #expect(order(changed) == expected)
      #expect(order(replay(changed, decision.undo)) == order(book))
    }
    #expect(Decision.put(day[1], before: day[2], in: day) == nil)
  }

  @Test func aFirstStepGoesAboveTheNotesAndUndoPutsThemBack() throws {
    let task = Todo(id: "t", title: "Taxes", placement: .scheduled(today), notes: "Due April 15")
    let decision = try #require(Decision.addFirstStep(task, step: "  Find the 1099s "))
    #expect(decision.events == [.taskNotesSet(id: "t", notes: "Find the 1099s\nDue April 15")])
    #expect(decision.undo == [.taskNotesSet(id: "t", notes: "Due April 15")])
    #expect(Decision.addFirstStep(task, step: "  ") == nil)
  }

  @Test func theInboxCountsProjectsWithNoNextActionAndLaterListsTheWeek() {
    let book = Book(
      today: today,
      tasks: [Todo(id: "far", title: "Far", placement: .scheduled(today.adding(days: 20)))],
      projects: [Project(id: "p", name: "Garden"), Project(id: "closed", name: "Old", closed: true)])
    #expect(book.inbox.count == 1)
    #expect(book.inbox(in: "calls").stalled.isEmpty)
    let listed = book.later.listed.map(\.date)
    #expect(listed.count == 8)
    #expect(listed.first == today.adding(days: 1) && listed.last == today.adding(days: 20))
    #expect(book.boardDays.count == 21)
  }
}
