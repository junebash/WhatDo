import SwiftUI
import WhatDoStyle
import WhatDoCore
import WhatDoFeatures

/// One task in a list: its signifier, title, the first line of its notes, and its badges. Clicking it opens its
/// sheet; its moves are its swipe actions, right to keep it and left to send it away, and on a Mac the buttons that
/// show while the pointer is on it.
struct TaskRow: View {
  let model: MainModel
  let book: Book
  let task: Todo
  /// Where the task is or how long it has been there, for a row whose sign doesn't say so.
  var meta: String? = nil
  /// Listed under its project, so the project isn't named again.
  var inProject = false
  /// The header above names this row's one day, the Backlog or Done, so the row doesn't.
  var stateInHeader = false
  /// On Today under the Now card, so its menu can put it on the card.
  var upNow = false
  /// One of the day's three, marked with the journal's priority star.
  var matters = false
  @State private var pickingDay = false
  #if os(macOS)
    @State private var hovering = false
  #endif

  var body: some View {
    let isOpen = task.placement.isOpen
    let sign = Signifier(task, today: book.today)
    HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
      if sign.kind.isCheckbox {
        SignButton(kind: sign.kind) { await model.checkboxTapped(task) }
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
    .onTapGesture { model.taskTapped(task) }
    .accessibilityAction(named: "Details") { model.taskTapped(task) }
    #if os(macOS)
      .overlay(alignment: .trailing) { if hovering, isOpen { hoverMoves(sign) } }
      .onHover { hovering = $0 }
    #endif
    .contextMenu { menu(sign) }
    .dayPicker(isPresented: $pickingDay, today: book.today, selected: task.placement.scheduledDay) { day in
      Task { await model.move(task, .day(day)) }
    }
    // A full swipe takes the first button. Right brings the task into today, and once it's there finishes it, so a
    // task that isn't up yet is never finished by a careless swipe.
    .swipeActions(edge: .leading) {
      if !isOpen {
        Button("Reopen", systemImage: "circle") { Task { await model.checkboxTapped(task) } }.tint(Palette.Fill.accent)
      } else if offers(.today) {
        button(.today).tint(Palette.Fill.accent)
        button(.done).tint(Palette.Fill.neutral)
      } else {
        button(.done).tint(Palette.Fill.accent)
      }
    }
    // Left sends it away, the gentlest first; Drop is never first.
    .swipeActions(edge: .trailing) {
      if isOpen {
        if offers(.tomorrow) { button(.tomorrow).tint(Palette.Fill.ahead) }
        if offers(.backlog) { button(.backlog).tint(Palette.Fill.backlog) }
        button(.drop).tint(Palette.Fill.danger)
      }
    }
  }

  /// The state in words beside the sign, so the sign never has to be learned to be read, then the rest.
  @ViewBuilder
  private func facts(_ sign: Signifier) -> some View {
    let word = stateInHeader && sign.kind.isNamedByHeader ? nil : sign.word
    let facts = [sign.kind.saysWhen ? nil : meta, task.context.map { "@\($0)" }].compactMap { $0 }
    let badges = [projectBadge, task.placement.isOpen ? task.skippedLabel : nil].compactMap { $0 }
    if word != nil || !facts.isEmpty || !badges.isEmpty {
      FlowLayout(spacing: 6) {
        Group {
          if let word { Text(word).fontWeight(.semibold).foregroundStyle(sign.kind.color) }
          if !facts.isEmpty { Text(facts.joined(separator: " · ")) }
        }
        .padding(.vertical, Badge.inset)
        ForEach(badges, id: \.self) { Badge(text: $0, accent: $0 == projectBadge && book.isNextAction(task)) }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private func menu(_ sign: Signifier) -> some View {
    if task.placement.isOpen {
      if upNow { Button("Up Now", systemImage: "arrow.up.to.line") { Task { await model.upNow(task) } } }
      button(.done)
      Divider()
      if offers(.today) { button(.today) }
      if offers(.tomorrow) { button(.tomorrow) }
      Button("Pick Day…", systemImage: Move.day(book.today).symbol) { pickingDay = true }
      if offers(.backlog) { button(.backlog) }
      Menu("Waiting", systemImage: Move.waiting(days: 0).symbol) {
        Button("Check Back in 3 Days") { Task { await model.move(task, .waiting(days: 3)) } }
        Button("Check Back Next Week") { Task { await model.move(task, .waiting(days: 7)) } }
      }
      Divider()
    } else {
      Button("Reopen", systemImage: "circle") { Task { await model.checkboxTapped(task) } }
    }
    Button("Details…", systemImage: "info.circle") { model.taskTapped(task) }
    if task.placement.isOpen { button(.drop) }
  }

  #if os(macOS)
    /// The swipes' moves for a mouse, over the row's end, so a row at rest gives them no room.
    private func hoverMoves(_ sign: Signifier) -> some View {
      HStack(spacing: 0) {
        if !sign.kind.isCheckbox { button(.done).help("Mark done") }
        ForEach([Move.today, .tomorrow, .backlog].filter(offers), id: \.self) { button($0).help("Move to \($0.title)") }
      }
      .labelStyle(HoverMoveLabelStyle())
      .buttonStyle(.borderless)
      .padding(.horizontal, 4)
      .background(.regularMaterial, in: Capsule())
    }
  #endif

  /// Whether `move` would take the task anywhere else than where it is.
  private func offers(_ move: Move) -> Bool { move.placement(today: book.today) != task.placement }

  private func button(_ move: Move) -> some View {
    Button(move.title, systemImage: move.symbol, role: move == .drop ? .destructive : nil) {
      Task { await model.move(task, move) }
    }
  }

  private var title: Text { matters ? .starred(task.title) : Text(task.title) }

  private var projectBadge: String? {
    guard let entry = book.projectSteps(task.project) else { return nil }
    let next = entry.steps.first?.id == task.id
    if inProject { return next ? "Next action" : nil }
    return next ? "Next for \(entry.project.name)" : entry.project.name
  }
}

#if os(macOS)
  /// An icon with room around it that counts as the button, so the buttons meet with no dead gap between them.
  private struct HoverMoveLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.icon.frame(width: 28, height: 26).contentShape(Rectangle())
    }
  }
#endif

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
    case .open, .putOff, .done, .dropped: true
    case .fromEarlier, .waiting, .ahead, .backlog: false
    }
  }

  /// Its words already say the day or the Backlog.
  var saysWhen: Bool { !isCheckbox }

  /// Its words only repeat a header that names one day, the Backlog or Done.
  var isNamedByHeader: Bool {
    switch self {
    case .ahead, .backlog, .done: true
    case .open, .putOff, .fromEarlier, .waiting, .dropped: false
    }
  }

  var color: Color {
    switch self {
    case .open: Palette.accent
    case .putOff, .fromEarlier, .waiting(due: true): Palette.attention
    case .waiting(due: false), .ahead: Palette.ahead
    case .backlog: Palette.backlog
    case .done: Palette.accent
    case .dropped: Palette.textMuted
    }
  }

  /// The symbol of the move that brings a task here, so a row and the button that sent it there match; nil for a ring.
  fileprivate var symbol: String? {
    switch self {
    case .open, .putOff: nil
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
    Group {
      if kind == .done, let symbol = kind.symbol {
        Circle().fill(kind.color)
          .overlay { Image(systemName: symbol).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(Palette.accentText) }
      } else if let symbol = kind.symbol {
        RoundedRectangle(cornerRadius: size * 0.3)
          .fill(kind.color.opacity(0.16))
          .overlay { Image(systemName: symbol).font(.system(size: size * 0.55, weight: .bold)).foregroundStyle(kind.color) }
      } else {
        Circle().strokeBorder(
          kind.color, style: StrokeStyle(lineWidth: 2, dash: kind == .putOff ? [size * 0.18, size * 0.13] : []))
      }
    }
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
  let action: () -> Void
  @ScaledMetric(relativeTo: .body) private var iconWidth = SignifierBadge.size

  var body: some View {
    Button(action: action) {
      HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
        Image(systemName: systemImage).imageScale(.small).frame(width: iconWidth).accessibilityHidden(true)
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

/// A list's tasks, reorderable by dragging.
struct TaskSection<Header: View, Footer: View>: View {
  let model: MainModel
  let book: Book
  let tasks: [Todo]
  var meta: (Todo) -> String? = { _ in nil }
  var inProject = false
  var stateInHeader = false
  var reorderable = true
  @ViewBuilder var header: Header
  @ViewBuilder var footer: Footer

  var body: some View {
    Section {
      ForEach(tasks) { task in
        TaskRow(
          model: model, book: book, task: task, meta: meta(task), inProject: inProject, stateInHeader: stateInHeader)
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
        // A leftover's own day is gone by, so the calendar opens on the first that can be picked.
        let shown = selected.map { $0 < first ? first : $0 } ?? first
        let high = (max ?? today.adding(days: 3650)).date(in: calendar)
        DatePicker(
          "Pick a day",
          selection: Binding(
            get: { shown.date(in: calendar) },
            set: { date in
              isPresented = false
              pick(LocalDate(date, in: calendar))
            }),
          in: first.date(in: calendar)...high, displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .labelsHidden()
        .padding()
      }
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
}
