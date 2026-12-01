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

  @Test func ranksDueHabitsByLatenessAgainstTheirRhythmNotByDays() {
    // README: dishes every other day 9 days late come before a filter every other month two weeks late.
    let filter = Habit(id: "filter", name: "Filter", rhythm: .init(min: 60, max: 60), days: [today.adding(days: -74)])
    let dishes = Habit(id: "dishes", name: "Dishes", rhythm: .init(min: 2, max: 2), days: [today.adding(days: -11)])
    let due = Habit(id: "laundry", name: "Laundry", rhythm: .init(min: 7, max: 7), days: [today.adding(days: -7)])
    let groups = Book(today: today, habits: [filter, due, dishes]).habitGroups
    expectNoDifference(groups.due.map(\.id), ["dishes", "filter", "laundry"])
  }
}
