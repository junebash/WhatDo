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
            HStack {
              Button("Today") { move(.scheduled(today)) }.marked(day == today)
              Button("Tomorrow") { move(.scheduled(tomorrow)) }.marked(day == tomorrow)
              DayPickerButton(title: picked?.label(today: today) ?? "Pick day", today: today, selected: day, marked: picked != nil) {
                move(.scheduled($0))
              }
              Button("Backlog") { move(.backlog) }.marked(task.placement == .backlog)
              Button("Waiting") { model.holding.toggle() }.marked(task.placement.waitingDay != nil)
            }
            if model.holding {
              HStack {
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
    .frame(width: 520)
    .onChange(of: focus) { old, _ in
      if old == .title { Task { await model.titleCommitted() } }
      if old == .notes { Task { await model.notesCommitted() } }
    }
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Close") { Task { await model.closeTapped() } }.keyboardShortcut(.cancelAction)
      }
    }
  }

  private func move(_ placement: Placement) {
    Task { await model.move(to: placement) }
  }
}

/// Chips that wrap onto as many lines as they need.
struct FlowChips<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    FlowLayout(spacing: 6) { content }
  }
}

struct FlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(proposal.width ?? .infinity, subviews).size
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (point, subview) in zip(arrange(bounds.width, subviews).points, subviews) {
      subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
    }
  }

  private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
    var points: [CGPoint] = []
    var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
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
    return (points, CGSize(width: widest, height: y + line))
  }
}
