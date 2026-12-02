import SwiftUI
import WhatDoCore
import WhatDoFeatures

/// A task's sheet. It saves as it goes, like the web's: the title on Return or leaving it, notes when they're left,
/// chips at once. A move closes the sheet with Undo.
struct TaskDetailView: View {
  @Bindable var model: TaskDetailModel
  @FocusState private var focus: Field?

  enum Field { case title, notes }

  var body: some View {
    Form {
      if let task = model.task, let today = model.today {
        TextField("Title", text: $model.title, axis: .vertical)
          .font(.title3.bold())
          .labelsHidden()
          .focused($focus, equals: .title)
          .onSubmit { Task { await model.titleCommitted() } }
        Section("Notes") {
          TextEditor(text: $model.notes)
            .font(.body)
            .frame(minHeight: 80)
            .focused($focus, equals: .notes)
        }
        if task.placement.isOpen {
          Section("When") {
            let tomorrow = today.adding(days: 1)
            let day = task.placement.scheduledDay
            let picked = day.flatMap { $0 > tomorrow ? $0 : nil }
            ChoiceRow {
              Button("Today") { move(.scheduled(today)) }.marked(day == today)
              Button("Tomorrow") { move(.scheduled(tomorrow)) }.marked(day == tomorrow)
              DayPickerButton(title: picked?.label(today: today) ?? "Pick day", today: today, selected: day, marked: picked != nil) {
                move(.scheduled($0))
              }
              Button("Backlog") { move(.backlog) }.marked(task.placement == .backlog)
              Button("Waiting") { model.holding.toggle() }.marked(task.placement.waitingDay != nil)
            }
            if model.holding {
              ChoiceRow {
                Text("Check back").foregroundStyle(.secondary)
                CheckBackButtons(today: today, current: task.placement.waitingDay) { move(.waiting($0)) }
              }
            }
          }
          Section("Where") {
            FlowChips {
              ForEach(model.main?.recentContexts ?? [], id: \.self) { context in
                Button("@\(context)") { Task { await model.contextTapped(context) } }.marked(task.context == context)
              }
              TextField("+ New context", text: $model.newContext)
                .frame(width: 120)
                .onSubmit { Task { await model.newContextSubmitted() } }
            }
          }
          Section("Project") {
            FlowChips {
              Button("No project") { Task { await model.projectTapped(nil) } }.marked(task.project == nil)
              ForEach(model.main?.book?.contents.openProjects ?? [], id: \.project.id) { entry in
                Button(entry.project.name) { Task { await model.projectTapped(entry.project.id) } }
                  .marked(task.project == entry.project.id)
              }
              TextField("+ New project", text: $model.newProject)
                .frame(width: 120)
                .onSubmit { Task { await model.newProjectSubmitted() } }
            }
          }
          HStack {
            if model.canBeNextAction {
              Button("Make next action") { Task { await model.makeNextActionTapped() } }
            }
            Spacer()
            Button("Mark done") { move(.done(today)) }
            Button("Drop", role: .destructive) { move(.canceled) }
          }
        }
      }
    }
    .formStyle(.grouped)
    .onChange(of: focus) { old, _ in
      if old == .title { Task { await model.titleCommitted() } }
      if old == .notes { Task { await model.notesCommitted() } }
    }
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Close") { Task { await model.closeTapped() } }.keyboardShortcut(.cancelAction)
      }
    }
    .detailSheet()
  }

  private func move(_ placement: Placement) {
    Task { await model.move(to: placement) }
  }
}

extension View {
  /// A task's or habit's sheet: a fixed width over a Mac window; on a phone, the whole screen with its bar for Close.
  func detailSheet() -> some View {
    #if os(macOS)
      frame(width: 520)
    #else
      NavigationStack { self.navigationBarTitleDisplayMode(.inline) }
    #endif
  }
}

/// Chips that wrap onto as many lines as they need.
struct FlowChips<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    FlowLayout(spacing: 6) { content }
  }
}

/// "Not yet": a day count, typed or stepped, and Put off, so a habit can wait any number of days.
struct NotYetPicker: View {
  var controlSize: ControlSize = .regular
  var putOff: (Int) -> Void
  @State private var days = 3

  var body: some View {
    HStack(spacing: 8) {
      TextField("Days", value: $days, format: .number)
        .frame(width: 56)
        .multilineTextAlignment(.trailing)
        .textFieldStyle(.roundedBorder)
        #if os(iOS)
          .keyboardType(.numberPad)
        #endif
        .onSubmit { if days >= 1 { putOff(days) } }
      Stepper("Days", value: $days, in: 1...3650)
      Text(days == 1 ? "day" : "days")
      Button("Put off") { putOff(days) }.disabled(days < 1)
    }
    .labelsHidden()
    .fixedSize()
    .controlSize(controlSize)
  }
}

/// A row of choices: one line on a Mac; on a phone they wrap onto as many lines as they need, each at its own width.
struct ChoiceRow<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    #if os(iOS)
      FlowLayout(spacing: 8) { content }
    #else
      HStack { content }
    #endif
  }
}

struct FlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(proposal.width ?? .infinity, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let arranged = arrange(bounds.width, subviews)
    for (i, subview) in subviews.enumerated() {
      let point = arranged.points[i]
      subview.place(
        at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: ProposedViewSize(arranged.sizes[i]))
    }
  }

  /// Each subview at its own width, or the line's when it's wider than that, such as a long sentence.
  private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], sizes: [CGSize], size: CGSize) {
    var points: [CGPoint] = []
    var sizes: [CGSize] = []
    var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
    for subview in subviews {
      var size = subview.sizeThatFits(.unspecified)
      if size.width > width { size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
      sizes.append(size)
      if x > 0, x + size.width > width {
        x = 0
        y += line + spacing
        line = 0
      }
      points.append(CGPoint(x: x, y: y))
      x += size.width + spacing
      line = max(line, size.height)
      widest = max(widest, x - spacing)
    }
    return (points, sizes, CGSize(width: widest, height: y + line))
  }
}
