import SwiftUI
import WhatDoStyle
import SwiftUINavigation
import WhatDoCore
import WhatDoFeatures

extension View {
  /// What both apps put around all the places, once: the sheets and alerts, and the model's task.
  func mainChrome(_ model: MainModel) -> some View {
    modifier(MainChrome(model: model))
  }

  /// What went wrong, above one place's content and under its bar.
  func problemBanners(_ model: MainModel) -> some View {
    safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 0) {
        if let problem = model.connectionProblem {
          Banner(text: problem, systemImage: "wifi.slash")
        }
        if let notice = model.notice {
          Banner(text: notice, systemImage: "exclamationmark.triangle") {
            Button("Dismiss") { model.notice = nil }.buttonStyle(.textLink)
          }
        }
      }
    }
  }
}

private struct MainChrome: ViewModifier {
  @Bindable var model: MainModel

  func body(content: Content) -> some View {
    content
      .task { await model.task() }
      .sheet(item: $model.destination.taskDetail) { TaskDetailView(model: $0) }
      .sheet(item: $model.destination.routineDetail) { RoutineDetailView(model: $0) }
      .alert($model.destination.alert) { action in
        await model.alertButtonTapped(action)
      }
      .sensoryFeedback(.impact(weight: .light), trigger: model.marksMade)
  }
}

/// A place, the one open now unless named, or a spinner until the device has loaded.
struct PlaceView: View {
  let model: MainModel
  var place: MainModel.Place? = nil

  var body: some View {
    Group {
      if let book = model.book {
        switch place ?? model.place ?? .today {
        case .inbox: InboxView(model: model, book: book)
        case .today: TodayView(model: model, book: book)
        case .later: LaterView(model: model, book: book)
        }
      } else {
        ProgressView()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.groupedBackground)
    // Rows arrive, leave and change places the same way everywhere, whichever device the change came from.
    .animation(Motion.list, value: model.book)
    .animation(Motion.list, value: model.phase)
    .rowHandles(model)
  }
}

extension MainModel {
  /// Whether dragging a row reorders it. On an iPhone it would fight with the row's swipes and menu, so it's a mode.
  var rowsMove: Bool {
    #if os(iOS)
      isReordering
    #else
      true
    #endif
  }
}

extension View {
  /// The iPhone's handles to drag rows by while they're being reordered.
  @ViewBuilder
  fileprivate func rowHandles(_ model: MainModel) -> some View {
    #if os(iOS)
      environment(\.editMode, .constant(model.isReordering ? .active : .inactive))
    #else
      self
    #endif
  }
}

extension Color {
  /// The system's grouped background, which Today's lists already sit on, for every place, so no screen changes color.
  static var groupedBackground: Color {
    #if os(iOS)
      Color(uiColor: .systemGroupedBackground)
    #else
      Color(nsColor: .windowBackgroundColor)
    #endif
  }

  /// What a list's rows sit on, for a card or a column that isn't in a list.
  static var rowBackground: Color {
    #if os(iOS)
      Color(uiColor: .secondarySystemGroupedBackground)
    #else
      Color(nsColor: .controlBackgroundColor)
    #endif
  }
}

struct Banner<Accessory: View>: View {
  let text: String
  let systemImage: String
  @ViewBuilder var accessory: Accessory

  var body: some View {
    HStack {
      Label(text, systemImage: systemImage)
      accessory
    }
    .font(.callout)
    .foregroundStyle(Palette.text)
    .frame(maxWidth: .infinity)
    .padding(8)
    .background(Palette.review)
    .overlay(alignment: .bottom) { Palette.reviewBorder.frame(height: 1) }
  }
}

extension Banner where Accessory == EmptyView {
  init(text: String, systemImage: String) {
    self.init(text: text, systemImage: systemImage) { EmptyView() }
  }
}

extension MainModel {
  /// Today's date beside its title, as the web's header shows it.
  var dateSubtitle: String {
    guard let book else { return "" }
    return book.today.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
  }
}

/// The context every place is narrowed to, shown above the capture field that narrowed it, with a way back to all.
struct NarrowedChip: View {
  let model: MainModel

  var body: some View {
    if let context = model.contextFilter {
      Button { model.contextFilter = nil } label: {
        Label("@\(context)", systemImage: "xmark.circle.fill").font(.callout)
      }
      .buttonStyle(.bordered)
      .help("Show every context")
      .accessibilityLabel("Showing only @\(context). Show everything")
    }
  }
}

extension MainModel.Place {
  var title: String {
    switch self {
    case .inbox: "Inbox"
    case .today: "Today"
    case .later: "Later"
    }
  }

  var systemImage: String {
    switch self {
    case .inbox: "tray"
    case .today: "sun.max"
    case .later: "calendar"
    }
  }

  var shortcut: KeyEquivalent {
    switch self {
    case .inbox: "1"
    case .today: "2"
    case .later: "3"
    }
  }
}

/// The one place to add a task. It asks nothing and files to the Inbox; the field keeps focus. The line above it
/// says what was captured or decided, with Do today or Undo, and leaves by itself.
struct CaptureBar: View {
  @Bindable var model: MainModel
  /// An iPhone's keyboard is up, for this field or another, so the bar offers Done to put it away.
  var typing = false
  var done: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      CaptureStatus(model: model)
      NarrowedChip(model: model)
      HStack(spacing: 12) {
        CaptureField(model: model).textFieldStyle(.roundedBorder)
        if typing { Button("Done", action: done).fontWeight(.semibold) }
      }
    }
    .padding(12)
    .background(Color.groupedBackground)
    .animation(Motion.list, value: model.line)
  }
}

/// Above the capture field: the running Now task from other places, and the line saying what was just captured or
/// decided. Put away while the iPhone's keyboard is up.
struct CaptureStatus: View {
  @Bindable var model: MainModel
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    // Side by side at accessibility sizes, each part would be left a few letters.
    let large = typeSize.isAccessibilitySize
    let parts = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
    if !typing {
      if model.place != .today, let timer = model.timer, let task = model.book?.tasks.first(where: { $0.id == timer.id }) {
        Button { model.go(to: .today) } label: {
          HStack {
            TimerText(endsAt: timer.endsAt).font(.callout.monospacedDigit().bold()).foregroundStyle(.tint)
            Text(task.title).lineLimit(1)
            Spacer()
            Text("Open").foregroundStyle(.tint)
          }
        }
        .buttonStyle(.plain)
        .help("Now: \(task.title). Open Today.")
      }
    }
    switch model.line {
    case .captured(_, let title, let onToday):
      parts {
        Text(onToday ? "On Today" : "Added to Inbox").bold()
        Text(title).foregroundStyle(.secondary).lineLimit(large ? 2 : 1)
        if !onToday, model.capturedTask != nil {
          Button("Do Today") { Task { await model.doTodayButtonTapped() } }.buttonStyle(.textLink)
        }
      }
      .font(.callout)
    case .offer(let offer):
      parts {
        // Two lines, so a long title doesn't push the "→ Tomorrow" it ends with out of view.
        Text(offer.text).lineLimit(large ? 4 : 2)
        Button("Undo") { Task { await model.undoButtonTapped() } }
          .buttonStyle(.textLink)
          .keyboardShortcut("z")
      }
      .font(.callout)
    case nil:
      EmptyView()
    }
  }

  var isEmpty: Bool { model.line == nil && (typing || model.place == .today || model.timer == nil) }

  /// The iPhone's keyboard is up for the field. A Mac's field keeps focus and has no keyboard to make room for.
  private var typing: Bool {
    #if os(iOS)
      model.isCaptureFocused
    #else
      false
    #endif
  }
}

/// The capture field itself; its style is the window's to choose.
struct CaptureField: View {
  @Bindable var model: MainModel
  @FocusState private var focused: Bool

  var body: some View {
    TextField("Capture", text: $model.captureText, prompt: Text(model.activeContexts.isEmpty ? "Capture" : "Capture, or @ to narrow"))
      .focused($focused)
      .onSubmit {
        Task { await model.captureSubmitted() }
        // Return puts the keyboard away on the iPhone; the next entry should find it still up.
        focused = true
      }
      .bind($model.isCaptureFocused, to: $focused)
  }
}

/// "9:41" counting down to `endsAt`, then "Time's up".
struct TimerText: View {
  let endsAt: Date

  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.5)) { context in
      let left = max(0, endsAt.timeIntervalSince(context.date))
      let seconds = Int(left.rounded(.up))
      Text(left > 0 ? "\(seconds / 60):\(String(format: "%02d", seconds % 60))" : "Time's up")
    }
  }
}
