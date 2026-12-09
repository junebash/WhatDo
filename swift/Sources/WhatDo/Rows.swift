import SwiftUI
import WhatDoStyle
import WhatDoCore
import WhatDoFeatures

/// One task in a list: its checkbox, title, the first line of its notes, and its badges. Clicking it opens its sheet.
struct TaskRow<Actions: View>: View {
  let model: MainModel
  let book: Book
  let task: Todo
  var meta: String? = nil
  /// Listed under its project, so the project isn't named again.
  var inProject = false
  /// Listed among what comes after today, so it offers to pull the task in.
  var pull = false
  /// On Today under the Now card, so its menu can put it on the card.
  var upNow = false
  @ViewBuilder var actions: Actions

  var body: some View {
    let isOpen = task.placement.isOpen
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Button { Task { await model.checkboxTapped(task) } } label: {
        let mark = task.mark(today: book.today)
        Image(systemName: mark.symbol)
          .foregroundStyle(mark == .putOff || mark == .fromEarlier ? Palette.text : Color.secondary)
          .accessibilityLabel(mark.label)
      }
      .buttonStyle(.borderless)
      .help(isOpen ? "Mark done" : "Mark not done")
      VStack(alignment: .leading, spacing: 2) {
        Text(task.title).strikethrough(!isOpen).foregroundStyle(isOpen ? .primary : .secondary)
        if let line = task.notesPreview {
          Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        let facts = [meta, task.context.map { "@\($0)" }].compactMap { $0 }
        // Being put off shows in the checkbox; the count comes back once it has gone on for weeks.
        let longPutOff = task.daysPutOff(today: book.today) >= 3 * Todo.putOffFromDays ? task.putOffLabel(today: book.today) : nil
        let badges = [projectBadge, longPutOff, isOpen ? task.skippedLabel : nil].compactMap { $0 }
        if !facts.isEmpty || !badges.isEmpty {
          HStack(spacing: 6) {
            if !facts.isEmpty { Text(facts.joined(separator: " · ")) }
            ForEach(badges, id: \.self) { Badge(text: $0, accent: $0 == projectBadge && book.isNextAction(task)) }
          }
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
      }
      Spacer()
      actions.controlSize(.small)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture { model.taskTapped(task) }
    .accessibilityAction(named: "Details") { model.taskTapped(task) }
    .contextMenu {
      if isOpen {
        if upNow { Button("Up Now", systemImage: "arrow.up.to.line") { Task { await model.upNow(task) } } }
        if task.placement != .scheduled(book.today) {
          Button("Today", systemImage: Move.today.symbol) { Task { await model.move(task, .today) } }
        }
        Button("Tomorrow", systemImage: Move.tomorrow.symbol) { Task { await model.move(task, .tomorrow) } }
        Button("Backlog", systemImage: Move.backlog.symbol) { Task { await model.move(task, .backlog) } }
        Divider()
      }
      Button("Details…", systemImage: "info.circle") { model.taskTapped(task) }
      if isOpen {
        Button("Drop", systemImage: "trash", role: .destructive) { Task { await model.move(task, .drop) } }
      }
    }
    .swipeActions(edge: .leading) {
      if isOpen, task.placement != .scheduled(book.today) {
        Button("Today", systemImage: "sun.max") { Task { await model.move(task, .today) } }.tint(Palette.accent)
      }
    }
    .swipeActions(edge: .trailing) {
      if isOpen {
        Button("Drop", systemImage: "trash", role: .destructive) { Task { await model.move(task, .drop) } }
        Button("Tomorrow", systemImage: "arrow.right") { Task { await model.move(task, .tomorrow) } }
      }
    }
  }

  private var projectBadge: String? {
    guard let entry = book.projectSteps(task.project) else { return nil }
    let next = entry.steps.first?.id == task.id
    if inProject { return next ? "Next action" : nil }
    return next ? "Next for \(entry.project.name)" : entry.project.name
  }
}

extension Todo.Mark {
  var symbol: String {
    switch self {
    case .open: "circle"
    case .done: "checkmark.circle.fill"
    case .waiting: "hourglass.circle"
    case .fromEarlier: "arrow.uturn.backward.circle"
    case .putOff: "circle.dashed"
    }
  }

  var label: String {
    switch self {
    case .open: "Not done"
    case .done: "Done"
    case .waiting: "Waiting"
    case .fromEarlier: "From earlier"
    case .putOff: "Put off a week or more"
    }
  }
}

extension Move {
  /// Each place's one glyph, wherever a task is sent there: rows, cards, the sheet and the Now card.
  var symbol: String {
    switch self {
    case .today: "sun.max"
    case .tomorrow: "arrow.right"
    case .backlog: "tray"
    case .day: "calendar"
    case .waiting: "hourglass"
    case .done: "checkmark"
    case .drop: "trash"
    }
  }
}

extension TaskRow where Actions == EmptyView {
  init(model: MainModel, book: Book, task: Todo, meta: String? = nil, inProject: Bool = false, pull: Bool = false, upNow: Bool = false) {
    self.init(model: model, book: book, task: task, meta: meta, inProject: inProject, pull: pull, upNow: upNow) { EmptyView() }
  }
}

/// A button that sits in a list as a row: its icon in the column the checkboxes use and its title where their titles
/// start, so it lines up with the rows around it. It takes a task row's height, and reads as quiet text unless it's
/// the way to add something or go somewhere, which reads as text.
struct ListRowButton: View {
  let title: String
  let systemImage: String
  var accent = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        // The checkbox's own image, unseen, so the icon is centered in exactly the space it takes.
        Image(systemName: "circle").hidden().overlay { Image(systemName: systemImage).imageScale(.small) }
          .accessibilityHidden(true)
        Text(title)
        Spacer()
      }
      .foregroundStyle(accent ? Palette.text : Color.secondary)
      .padding(.vertical, 2)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

struct Badge: View {
  let text: String
  var accent = false
  /// Late or due, as the web's warning badge.
  var warn = false

  var body: some View {
    Text(text)
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .background(warn ? Palette.review : Palette.surfaceMuted, in: Capsule())
      .overlay { if warn { Capsule().strokeBorder(Palette.reviewBorder) } }
      .foregroundStyle(warn || accent ? Palette.text : Palette.textMuted)
  }
}

/// A list's tasks, reorderable by dragging.
struct TaskSection<Header: View, Footer: View>: View {
  let model: MainModel
  let book: Book
  let tasks: [Todo]
  var meta: (Todo) -> String? = { _ in nil }
  var inProject = false
  var pull = false
  var reorderable = true
  @ViewBuilder var header: Header
  @ViewBuilder var footer: Footer

  var body: some View {
    Section {
      ForEach(tasks) { task in
        TaskRow(model: model, book: book, task: task, meta: meta(task), inProject: inProject, pull: pull)
      }
      .onMove(perform: reorderable ? { from, to in
        guard let first = from.first else { return }
        Task { await model.reorder(in: tasks, from: first, to: to) }
      } : nil)
      footer
    } header: {
      header
    }
  }
}

/// "+ Add task" that opens a field right where the task will be; the field stays for the next one.
struct AddHere: View {
  let prompt: String
  var label = "Add task"
  let add: (String) async -> Bool
  @State private var open = false
  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    if open {
      TextField(prompt, text: $text)
        .textFieldStyle(.roundedBorder)
        .focused($focused)
        .onAppear { focused = true }
        .onSubmit {
          let typed = text
          text = ""
          Task { if !(await add(typed)), text.isEmpty { text = typed } }
          focused = true
        }
        .onKeyPress(.escape) {
          open = false
          return .handled
        }
        .onChange(of: focused) { if !focused, text.isEmpty { open = false } }
    } else {
      ListRowButton(title: label, systemImage: "plus", accent: true) { open = true }
    }
  }
}

/// Days a task can wait until: a few days, a week, or any day after today. The one it has is marked.
struct CheckBackButtons: View {
  let today: LocalDate
  var current: LocalDate? = nil
  let pick: (LocalDate) -> Void

  var body: some View {
    choice("In 3 days", today.adding(days: 3))
    choice("Next week", today.adding(days: 7))
    let soon = [today.adding(days: 3), today.adding(days: 7)]
    DayPickerButton(
      title: current.flatMap { soon.contains($0) ? nil : $0.label(today: today) } ?? "Pick day",
      today: today, selected: current, pick: pick)
  }

  private func choice(_ title: String, _ day: LocalDate) -> some View {
    Button(title) { pick(day) }.marked(current == day)
  }
}

/// A button that opens a month calendar; days from tomorrow on can be picked, as on the web.
struct DayPickerButton: View {
  let title: String
  let today: LocalDate
  var min: LocalDate? = nil
  var max: LocalDate? = nil
  var selected: LocalDate? = nil
  var marked = false
  let pick: (LocalDate) -> Void
  @State private var showing = false
  @Environment(\.calendar) private var calendar

  var body: some View {
    Button(title) { showing = true }
      .marked(marked)
      .popover(isPresented: $showing) {
        let low = (min ?? today.adding(days: 1)).date(in: calendar)
        let high = (max ?? today.adding(days: 3650)).date(in: calendar)
        DatePicker(
          "Pick a day",
          selection: Binding(
            get: { (selected ?? min ?? today.adding(days: 1)).date(in: calendar) },
            set: { date in
              showing = false
              pick(LocalDate(date, in: calendar))
            }),
          in: low...high, displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .labelsHidden()
        .padding()
      }
  }
}

extension View {
  /// Marks the choice that says where things are now.
  func marked(_ on: Bool) -> some View {
    tint(on ? Palette.text : nil).buttonStyle(.bordered).fontWeight(on ? .semibold : .regular)
  }
}
