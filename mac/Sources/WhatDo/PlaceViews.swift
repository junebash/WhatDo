import SwiftUI
import WhatDoCore
import WhatDoFeatures

struct TodayView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let plan = book.todayPlan
    let habitsDue = book.habitGroups.due.count
    List {
      if habitsDue > 0 {
        Button(habitsDue == 1 ? "1 habit due" : "\(habitsDue) habits due") { model.habitsDueButtonTapped() }
          .buttonStyle(.link)
      }
      Section {
        ForEach(plan.three) { TaskRow(model: model, book: book, task: $0) }
      }
      if !plan.ifThereIsTime.isEmpty {
        Section("If there's time") {
          ForEach(plan.ifThereIsTime) { TaskRow(model: model, book: book, task: $0) }
        }
      }
      if !plan.done.isEmpty || !plan.habitsDone.isEmpty {
        Section("Done today") {
          ForEach(plan.done) { TaskRow(model: model, book: book, task: $0) }
          ForEach(plan.habitsDone) { habit in
            HStack {
              Button { Task { await model.habitUndoButtonTapped(habit) } } label: {
                Image(systemName: "arrow.uturn.backward.circle")
              }
              .buttonStyle(.borderless)
              .help("Take today back off")
              Text(habit.name).foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .overlay {
      if plan.three.isEmpty && plan.done.isEmpty {
        ContentUnavailableView(
          "Nothing planned", systemImage: "sun.max", description: Text("Pick what today is for from the Inbox or Later."))
      }
    }
  }
}

struct InboxView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let inbox = book.inbox
    List {
      if !inbox.leftovers.isEmpty {
        Section("From earlier") {
          ForEach(inbox.leftovers) { task in
            TaskRow(model: model, book: book, task: task, detail: task.placement[case: \.scheduled].map(book.dayTitle)) {
              TodayButton(model: model, task: task)
            }
          }
        }
      }
      if !inbox.checkBack.isEmpty {
        Section("Can you do it now?") {
          ForEach(inbox.checkBack) { task in
            TaskRow(model: model, book: book, task: task) {
              Button("Ready") { Task { await model.move(task, .today) } }
              Button("Still waiting") { Task { await model.move(task, .waiting(days: 7)) } }
                .help("Check back in a week")
            }
          }
        }
      }
      if !inbox.captured.isEmpty {
        Section("Captured") {
          ForEach(inbox.captured) { task in
            TaskRow(model: model, book: book, task: task) {
              TodayButton(model: model, task: task)
              Button("Backlog") { Task { await model.move(task, .backlog) } }
            }
          }
        }
      }
    }
    .overlay {
      if inbox.isEmpty {
        ContentUnavailableView("Inbox zero", systemImage: "tray", description: Text("Nothing is waiting for a decision."))
      }
    }
  }
}

struct LaterView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let later = book.later
    List {
      ForEach(later.days) { day in
        Section(book.dayTitle(day.date)) {
          ForEach(day.tasks) { task in
            TaskRow(model: model, book: book, task: task) { TodayButton(model: model, task: task) }
          }
        }
      }
      if !later.backlog.isEmpty {
        Section("Backlog") {
          ForEach(later.backlog) { task in
            TaskRow(model: model, book: book, task: task) { TodayButton(model: model, task: task) }
          }
        }
      }
      if !later.waiting.isEmpty {
        Section("Waiting") {
          ForEach(later.waiting) { task in
            TaskRow(
              model: model, book: book, task: task,
              detail: task.placement[case: \.waiting].map { "Check back \(book.dayTitle($0))" }
            ) {
              Button("Ready") { Task { await model.move(task, .today) } }
            }
          }
        }
      }
    }
    .overlay {
      if later.isEmpty {
        ContentUnavailableView("Nothing later", systemImage: "calendar", description: Text("Move tasks here to plan ahead."))
      }
    }
  }
}

struct HabitsView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let groups = book.habitGroups
    List {
      section("Due", groups.due)
      section("Ready", groups.ready)
      section("Coming up", groups.comingUp)
      section("Whenever", groups.whenever)
    }
    .overlay {
      if groups.isEmpty {
        ContentUnavailableView(
          "No habits", systemImage: "arrow.triangle.2.circlepath",
          description: Text("Start tracking one in the WhatDo web app."))
      }
    }
  }

  @ViewBuilder
  private func section(_ title: String, _ habits: [Habit]) -> some View {
    if !habits.isEmpty {
      Section(title) {
        ForEach(habits) { habit in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(habit.name)
              Text(book.lastDone(habit)).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if habit.days.first != book.today {
              Button("Did it") { Task { await model.didItButtonTapped(habit) } }
            }
          }
        }
      }
    }
  }
}

/// A task in a list: its checkbox, title, the first line of its notes, and what else applies. Clicking it opens
/// its sheet.
struct TaskRow<Actions: View>: View {
  let model: MainModel
  let book: Book
  let task: Todo
  var detail: String? = nil
  @ViewBuilder var actions: Actions

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Button { Task { await model.checkboxTapped(task) } } label: {
        Image(systemName: task.placement.isOpen ? "circle" : "checkmark.circle.fill")
          .foregroundStyle(task.placement.isOpen ? .secondary : Color.accentColor)
      }
      .buttonStyle(.borderless)
      VStack(alignment: .leading, spacing: 2) {
        Text(task.title)
          .strikethrough(!task.placement.isOpen)
          .foregroundStyle(task.placement.isOpen ? .primary : .secondary)
        let facts = [detail, task.notesPreview, task.context.map { "@\($0)" }, book.project(task.project)?.name]
          .compactMap { $0 }
        if !facts.isEmpty {
          Text(facts.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer()
      actions.controlSize(.small)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture { model.taskTapped(task) }
    .contextMenu {
      Button("Today") { Task { await model.move(task, .today) } }
      Button("Tomorrow") { Task { await model.move(task, .tomorrow) } }
      Button("Backlog") { Task { await model.move(task, .backlog) } }
      Divider()
      Button("Details…") { model.taskTapped(task) }
      Button("Drop", role: .destructive) { Task { await model.move(task, .drop) } }
    }
  }
}

extension TaskRow where Actions == EmptyView {
  init(model: MainModel, book: Book, task: Todo, detail: String? = nil) {
    self.init(model: model, book: book, task: task, detail: detail) { EmptyView() }
  }
}

struct TodayButton: View {
  let model: MainModel
  let task: Todo

  var body: some View {
    Button("Today") { Task { await model.move(task, .today) } }
  }
}

extension Book {
  /// "Tomorrow", "Yesterday", or the day written out, relative to the server's today.
  func dayTitle(_ day: LocalDate) -> String {
    switch today.days(until: day) {
    case 0: "Today"
    case 1: "Tomorrow"
    case -1: "Yesterday"
    default: day.date(in: .current).formatted(.dateTime.weekday(.wide).month().day())
    }
  }

  func lastDone(_ habit: Habit) -> String {
    guard let last = habit.days.first(where: { $0 <= today }) else { return "Never done" }
    let days = last.days(until: today)
    return switch days {
    case 0: "Done today"
    case 1: "Done yesterday"
    default: "Done \(days) days ago"
    }
  }
}
