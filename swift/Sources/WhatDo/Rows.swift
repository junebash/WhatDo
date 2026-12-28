import SwiftUI
import WhatDoStyle
import WhatDoCore
import WhatDoFeatures

/// One task in a list: its sign, title, the first line of its notes, and its badges. Clicking it opens its sheet; its
/// moves are its row actions. It keeps only what it shows of the book, so a change elsewhere doesn't redraw it.
struct TaskRow: View {
  private let model: MainModel
  private let today: LocalDate
  private let task: Todo
  /// Where the task is or how long it has been there, for a row whose sign doesn't say so.
  private let meta: String?
  /// The header above names this row's one day, the Backlog or Done, so the row doesn't.
  private let stateInHeader: Bool
  /// On Today under the Now card, so its menu can put it on the card.
  private let upNow: Bool
  /// One of the day's three, marked with the journal's priority star.
  private let matters: Bool
  private let isNextAction: Bool
  private let projectBadge: String?
  @State private var pickingDay = false

  /// With `inProject` it's listed under its project, so the project isn't named again.
  init(
    model: MainModel, book: Book, task: Todo, meta: String? = nil, inProject: Bool = false, stateInHeader: Bool = false,
    upNow: Bool = false, matters: Bool = false
  ) {
    self.model = model
    self.today = book.today
    self.task = task
    self.meta = meta
    self.stateInHeader = stateInHeader
    self.upNow = upNow
    self.matters = matters
    let project = book.projectSteps(task.project)
    let isNext = project?.steps.first?.id == task.id
    isNextAction = isNext
    projectBadge =
      inProject ? (isNext ? "Next action" : nil) : project.map { isNext ? "Next for \($0.project.name)" : $0.project.name }
  }

  var body: some View {
    let task = model.marked(task)
    let isOpen = task.placement.isOpen
    let sign = Signifier(task, today: today)
    HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
      if sign.kind.isCheckbox {
        SignButton(kind: sign.kind) { await model.checkboxTapped(self.task) }
      } else {
        SignifierBadge(kind: sign.kind).accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 2) {
        title.strikethrough(!isOpen).foregroundStyle(isOpen ? .primary : .secondary)
          .fixedSize(horizontal: false, vertical: true)
        if let line = task.notesPreview {
          Text(line).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        facts(sign)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
    .onTapGesture { model.taskTapped(self.task) }
    .accessibilityAction(named: "Details") { model.taskTapped(self.task) }
    .rowActions(
      self.task.actions(today: today), onSign: sign.kind.isCheckbox ? (isOpen ? .move(.done) : .reopen) : nil,
      perform: { await model.perform($0, on: self.task) }, more: { more })
    .dayPicker(isPresented: $pickingDay, today: today, selected: self.task.placement.scheduledDay) { day in
      Task { await model.decide(self.task, .scheduled(day)) }
    }
    .allowsHitTesting(!model.isMarked(self.task))
  }

  /// The state in words beside the sign, so the sign never has to be learned to be read, then the rest.
  @ViewBuilder
  private func facts(_ sign: Signifier) -> some View {
    let word = stateInHeader && sign.kind.isNamedByHeader && !model.isMarked(task) ? nil : sign.word
    let facts = [sign.kind.saysWhen && word != nil ? nil : meta, task.context.map { "@\($0)" }].compactMap { $0 }
    let badges = [projectBadge, task.placement.isOpen ? task.skippedLabel : nil].compactMap { $0 }
    if word != nil || !facts.isEmpty || !badges.isEmpty {
      FlowLayout(spacing: 6) {
        Group {
          if let word { Text(word).fontWeight(.semibold).foregroundStyle(sign.kind.color) }
          if !facts.isEmpty { Text(facts.joined(separator: " · ")) }
        }
        .padding(.vertical, Badge.inset)
        ForEach(badges, id: \.self) { Badge(text: $0, accent: $0 == projectBadge && isNextAction) }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  /// What its menu adds to the row's actions.
  @ViewBuilder private var more: some View {
    if task.placement.isOpen {
      Button("Pick Day…", systemImage: Move.day(today).symbol) { pickingDay = true }
      Menu("Waiting", systemImage: Move.waiting(days: 0).symbol) {
        Button("Check Back in 3 Days") { Task { await model.perform(.move(.waiting(days: 3)), on: task) } }
        Button("Check Back Next Week") { Task { await model.perform(.move(.waiting(days: 7)), on: task) } }
      }
      Divider()
      if upNow { Button("Up Now", systemImage: "arrow.up.to.line") { Task { await model.upNow(task) } } }
    }
    Button("Details…", systemImage: "info.circle") { model.taskTapped(task) }
  }

  private var title: Text { matters ? .starred(task.title) : Text(task.title) }
}

extension Text {
  /// A title behind the journal's priority star, which VoiceOver reads as what it means.
  static func starred(_ title: String) -> Text {
    (Text("* ").fontWeight(.bold).foregroundStyle(Palette.star) + Text(title)).accessibilityLabel("Priority: \(title)")
  }
}

/// A row's sign: what state the task is in, and the same state in words.
struct Signifier {
  enum Kind: Hashable {
    case open
    /// On today or in the Inbox, and put off for a week or more.
    case putOff
    case fromEarlier
    /// A routine that isn't back yet, which can still be done early.
    case resting
    case waiting(due: Bool)
    case ahead
    case backlog
    case done
    case dropped
  }

  let kind: Kind
  /// Nil when a plain open task needs no words.
  let word: String?

  init(_ task: Todo, today: LocalDate) {
    switch task.placement {
    case .done: (kind, word) = (.done, "Done")
    case .canceled: (kind, word) = (.dropped, "Dropped")
    case .waiting(let day): (kind, word) = (.waiting(due: day <= today), day.checkBack(today: today))
    case .scheduled(let day) where day < today: (kind, word) = (.fromEarlier, "From \(day.ago(today: today))")
    case .scheduled(let day) where day > today: (kind, word) = (.ahead, day.label(today: today))
    case .backlog: (kind, word) = (.backlog, "Backlog")
    case .inbox, .scheduled:
      let putOff = task.putOffLabel(today: today)
      (kind, word) = (putOff == nil ? .open : .putOff, putOff.map { $0.prefix(1).uppercased() + $0.dropFirst() })
    }
  }
}

extension Signifier.Kind {
  /// Drawn as something to tick or untick. Any other sign says where the task is, and pressing it does nothing of its
  /// own, so reading a sign can't finish a task.
  var isCheckbox: Bool {
    switch self {
    case .open, .putOff, .resting, .done, .dropped: true
    case .fromEarlier, .waiting, .ahead, .backlog: false
    }
  }

  /// Its words already say the day or the Backlog.
  var saysWhen: Bool { !isCheckbox }

  /// Its words only repeat a header that names one day, the Backlog or Done.
  var isNamedByHeader: Bool {
    switch self {
    case .ahead, .backlog, .done: true
    case .open, .putOff, .resting, .fromEarlier, .waiting, .dropped: false
    }
  }

  var color: Color {
    switch self {
    case .open: Palette.accent
    case .putOff, .fromEarlier, .waiting(due: true): Palette.attention
    case .waiting(due: false), .ahead: Palette.ahead
    case .backlog: Palette.backlog
    case .done: Palette.accent
    case .resting, .dropped: Palette.textMuted
    }
  }

  /// The symbol of the move that brings a task here, so a row and the button that sent it there match; nil for a ring.
  fileprivate var symbol: String? {
    switch self {
    case .open, .putOff, .resting: nil
    case .fromEarlier: "arrow.uturn.forward"
    case .waiting: Move.waiting(days: 0).symbol
    case .ahead: Move.tomorrow.symbol
    case .backlog: Move.backlog.symbol
    case .done: Move.done.symbol
    case .dropped: Move.drop.symbol
    }
  }
}

/// The sign drawn as a badge: an open task is an empty ring to tick, dashed once it's been put off for long, and a done
/// one is that ring filled in; every other state is its glyph on a tint of its color.
struct SignifierBadge: View {
  let kind: Signifier.Kind
  @ScaledMetric(relativeTo: .body) private var size = Self.size

  /// The column every list row starts with, at the default text size, and the space after it.
  #if os(macOS)
    static let size: CGFloat = 18
  #else
    static let size: CGFloat = 24
  #endif
  static let gap: CGFloat = 10

  var body: some View {
    let drop = size * 0.2
    ZStack {
      if kind.symbol == nil || kind == .done {
        // Stays under the fill, so a ticked ring fills in instead of blinking out.
        Circle().strokeBorder(
          kind.color, style: StrokeStyle(lineWidth: 2, dash: kind == .putOff ? [size * 0.18, size * 0.13] : []))
          .transition(.opacity)
        if kind == .done { Circle().fill(kind.color).transition(.scale(scale: 0.4).combined(with: .opacity)) }
      } else {
        RoundedRectangle(cornerRadius: size * 0.3).fill(kind.color.opacity(0.16)).transition(.opacity)
      }
      if let symbol = kind.symbol {
        Image(systemName: symbol).font(.system(size: size * 0.52, weight: .bold))
          .foregroundStyle(kind == .done ? Palette.accentText : kind.color)
          .transition(DrawnIn())
      }
    }
    .animation(Motion.mark, value: kind)
    .frame(width: size, height: size)
    // Lines its middle up with the title's first line, as a checkbox image does.
    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + drop }
  }
}

/// A sign that's the task's checkbox: pressing it marks the task done, or not done once it is.
struct SignButton: View {
  let kind: Signifier.Kind
  let action: @MainActor () async -> Void

  /// How far past the badge a press still counts, 44 points across on a phone.
  private static let reach: CGFloat = SignifierBadge.gap

  var body: some View {
    let label = kind == .done || kind == .dropped ? "Mark not done" : "Mark done"
    Button { Task { await action() } } label: {
      SignifierBadge(kind: kind).padding(Self.reach).contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .padding(-Self.reach)
    .help(label)
    .accessibilityLabel(label)
  }
}

extension Move {
  var title: String {
    switch self {
    case .today: "Today"
    case .tomorrow: "Tomorrow"
    case .backlog: "Backlog"
    case .day: "Pick Day"
    case .waiting: "Waiting"
    case .done: "Done"
    case .drop: "Drop"
    }
  }

  /// Each place's one glyph, wherever a task is sent there: rows, cards, the sheet and the Now card.
  var symbol: String {
    switch self {
    case .today: "sun.max"
    case .tomorrow: "arrow.right"
    case .backlog: "archivebox"
    case .day: "calendar"
    case .waiting: "hourglass"
    case .done: "checkmark"
    case .drop: "trash"
    }
  }
}

/// A button that sits in a list as a row: its icon in the column the signs use and its title where their titles
/// start, so it lines up with the rows around it. It takes a task row's height, and reads as quiet text unless it's
/// the way to add something or go somewhere, which reads as text.
struct ListRowButton: View {
  let title: String
  let systemImage: String
  var accent = false
  /// Its icon turned a quarter to the right, as an open fold's chevron is.
  var turned = false
  let action: () -> Void
  @ScaledMetric(relativeTo: .body) private var iconWidth = SignifierBadge.size

  var body: some View {
    Button(action: action) {
      HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
        Image(systemName: systemImage).imageScale(.small).rotationEffect(.degrees(turned ? 90 : 0)).frame(width: iconWidth)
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

/// The row that opens and closes a fold, the same on every screen.
struct FoldRow: View {
  let title: String
  let isOpen: Bool
  let toggle: () -> Void

  var body: some View {
    ListRowButton(title: title, systemImage: "chevron.right", turned: isOpen) { withAnimation(Motion.fold) { toggle() } }
  }
}

struct Badge: View {
  let text: String
  var accent = false
  /// Late or due, as the web's warning badge.
  var warn = false

  static let inset: CGFloat = 1

  var body: some View {
    Text(text)
      .padding(.horizontal, 6)
      .padding(.vertical, Self.inset)
      .background(warn ? Palette.review : Color.primary.opacity(0.07), in: Capsule())
      .overlay { if warn { Capsule().strokeBorder(Palette.reviewBorder) } }
      .foregroundStyle(warn || accent ? Palette.text : Palette.textMuted)
  }
}

/// A day's item: its task's row, or its routine's. `matters` and `upNow` are a task's.
struct DayItemRow: View {
  let model: MainModel
  let book: Book
  let item: DayItem
  var stateInHeader = false
  var upNow = false
  var matters = false

  var body: some View {
    switch item {
    case .task(let task):
      TaskRow(model: model, book: book, task: task, stateInHeader: stateInHeader, upNow: upNow, matters: matters)
    case .routine(let routine, let day): RoutineRow(model: model, routine: routine, today: book.today, day: day)
    }
  }
}

/// A day's tasks and planned routines, in one order that dragging changes.
struct DaySection<Footer: View>: View {
  let model: MainModel
  let book: Book
  let day: Book.Later.Day
  @ViewBuilder var footer: Footer

  var body: some View {
    let label = day.date.label(today: book.today)
    Section(day.items.isEmpty ? label : "\(label) · \(day.items.count)") {
      ForEach(day.items) { DayItemRow(model: model, book: book, item: $0, stateInHeader: true) }
        .onMove(perform: model.rowsMove ? { from, to in
          guard let first = from.first else { return }
          Task { await model.reorder(in: day.items, from: first, to: to) }
        } : nil)
      footer
    }
  }
}

/// A list of tasks that keeps an order of its own, so dragging doesn't change it.
struct TaskSection<Header: View, Footer: View>: View {
  let model: MainModel
  let book: Book
  let tasks: [Todo]
  /// Said in place of the tasks when there are none.
  var empty: String? = nil
  var meta: (Todo) -> String? = { _ in nil }
  var stateInHeader = false
  @ViewBuilder var header: Header
  @ViewBuilder var footer: Footer

  var body: some View {
    Section {
      ForEach(tasks) { task in
        TaskRow(model: model, book: book, task: task, meta: meta(task), stateInHeader: stateInHeader)
      }
      if tasks.isEmpty, let empty { Text(empty).foregroundStyle(.secondary) }
      footer
    } header: {
      header
    }
  }
}

/// "+ Add Task" that opens a field right where the task will be; the field stays for the next one.
struct AddHere: View {
  let prompt: String
  var label = "Add Task"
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
    choice("In 3 Days", today.adding(days: 3))
    choice("Next Week", today.adding(days: 7))
    let soon = [today.adding(days: 3), today.adding(days: 7)]
    DayPickerButton(
      title: current.flatMap { soon.contains($0) ? nil : $0.label(today: today) } ?? "Pick Day",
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

  var body: some View {
    Button(title) { showing = true }
      .marked(marked)
      .dayPicker(isPresented: $showing, today: today, min: min, max: max, selected: selected, pick: pick)
  }
}

private struct DayPicker: ViewModifier {
  @Binding var isPresented: Bool
  let today: LocalDate
  let min: LocalDate?
  let max: LocalDate?
  let selected: LocalDate?
  let pick: (LocalDate) -> Void
  @Environment(\.calendar) private var calendar

  func body(content: Content) -> some View {
    content
      .popover(isPresented: $isPresented) {
        let first = min ?? today.adding(days: 1)
        let last = max ?? today.adding(days: 3650)
        month(first, last)
          .labelsHidden()
          // Its own, since a popover takes the tint of the button it's on.
          .tint(Palette.accent)
          .padding()
          .presentationDetents([.medium])
      }
  }

  #if os(iOS)
    /// `DatePicker` always has a day picked and ignores a tap on it, so this starts with none unless there's one to show,
    /// and a tap on that one counts too.
    private func month(_ first: LocalDate, _ last: LocalDate) -> some View {
      let shown = selected.flatMap { (first...last).contains($0) ? $0 : nil }
      return MultiDatePicker(
        "Pick a day",
        selection: Binding(
          get: { Set([shown].compactMap { $0 }.map { calendar.dateComponents([.era, .year, .month, .day], from: $0.date(in: calendar)) }) },
          set: { days in
            let days = days.compactMap { calendar.date(from: $0) }.map { LocalDate($0, in: calendar) }
            if let day = days.first(where: { $0 != shown }) ?? shown { picked(day) }
          }),
        // The day the range ends on can be picked too, so it ends within the last one.
        in: first.date(in: calendar)..<last.date(in: calendar).addingTimeInterval(1))
    }
  #else
    private func month(_ first: LocalDate, _ last: LocalDate) -> some View {
      // Opens on the day nearest today when there's none to show: a leftover's own day is gone by.
      let shown = Swift.min(Swift.max(selected ?? today, first), last)
      return DatePicker(
        "Pick a day",
        selection: Binding(get: { shown.date(in: calendar) }, set: { picked(LocalDate($0, in: calendar)) }),
        in: first.date(in: calendar)...last.date(in: calendar), displayedComponents: .date
      )
      .datePickerStyle(.graphical)
    }
  #endif

  private func picked(_ day: LocalDate) {
    isPresented = false
    pick(day)
  }
}

extension View {
  /// A month calendar over the view; days from tomorrow on can be picked, or from `min` to `max`.
  func dayPicker(
    isPresented: Binding<Bool>, today: LocalDate, min: LocalDate? = nil, max: LocalDate? = nil,
    selected: LocalDate? = nil, pick: @escaping (LocalDate) -> Void
  ) -> some View {
    modifier(DayPicker(isPresented: isPresented, today: today, min: min, max: max, selected: selected, pick: pick))
  }

  /// A choice among several; the one that says where things are now stands out in the accent.
  func marked(_ on: Bool) -> some View {
    tint(on ? Palette.accent : Palette.text).buttonStyle(.bordered).fontWeight(on ? .semibold : .regular)
  }

  /// A few exclusive views of one place, as segments. The Mac draws white on the selected one in the tint.
  func segments() -> some View {
    pickerStyle(.segmented).labelsHidden().tint(Palette.Fill.accent)
  }

  /// The segments a place is divided into, at the same spot above every place's list.
  func placeSegments() -> some View {
    segments().frame(maxWidth: 420).padding(.horizontal, 16).padding(.vertical, 8)
  }
}
