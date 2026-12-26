import SwiftUI
import WhatDoStyle
import WhatDoCore
import WhatDoFeatures

// MARK: Today

struct TodayView: View {
  @Bindable var model: MainModel
  let book: Book

  var body: some View {
    let screen = model.todayScreen!
    let phase = model.phase
    List {
      PhasePicker(model: model, phase: phase)
      switch phase {
      case .plan: PlanPhase(model: model, book: book, screen: screen)
      case .doing: doing(screen)
      case .wrapUp: WrapUpPhase(model: model, book: book, plan: screen.plan)
      }
    }
  }

  /// Do: the Now card and the list, and nothing that asks for a decision.
  @ViewBuilder
  private func doing(_ screen: MainModel.TodayScreen) -> some View {
    let plan = screen.plan
    let three = Set(plan.split ? plan.three.map(\.id) : [])
    if screen.threeDone, screen.running == nil {
      Section {
        VStack(alignment: .leading, spacing: 2) {
          Text("Your three are done.")
          Text("Stopping here is fine.").font(.callout).foregroundStyle(.secondary)
        }
      }
    }
    Section {
      if let running = screen.running {
        NowCardView(model: model, book: book, screen: screen, task: running, position: "", matters: three.contains(running.id))
        let rest = plan.planned.filter { $0.id != running.id }
        if !rest.isEmpty {
          ListRowButton(title: "\(rest.count) more", systemImage: model.restShown ? "chevron.down" : "chevron.right") {
            model.restShown.toggle()
          }
          if model.restShown {
            ForEach(rest) { TaskRow(model: model, book: book, task: $0, matters: three.contains($0.id)) }
          }
        }
      } else if let now = screen.now {
        // The card and the rows are one reorderable list, on the Mac and the iPhone alike: a task moved to the
        // card's place goes up now, and the card's own task moved down goes there. The list's own reordering
        // leaves the rows' swipes working, which `.draggable` doesn't on iOS.
        let rows = TodayRow.rows(screen)
        ForEach(rows) { row in
          switch row {
          case .task(let task) where task.id == now.id:
            NowCardView(
              model: model, book: book, screen: screen, task: task, position: screen.position,
              matters: three.contains(task.id))
          case .task(let task):
            TaskRow(model: model, book: book, task: task, upNow: true, matters: three.contains(task.id))
          case .line:
            FoldToggle(model: model, screen: screen).moveDisabled(true)
          }
        }
        .onMove { from, to in
          guard let from = from.first else { return }
          Task { await moved(from: from, to: to, in: rows, screen) }
        }
        if screen.folded { FoldToggle(model: model, screen: screen) }
      } else if screen.threeDone {
        ForEach(plan.planned) { TaskRow(model: model, book: book, task: $0) }
          .onMove { from, to in
            guard let from = from.first else { return }
            Task { await model.reorder(in: plan.planned, from: from, to: to) }
          }
      } else if let task = screen.fromLater {
        NowCardView(model: model, book: book, screen: screen, task: task, position: "From Later", fromLater: true)
      }
      if plan.planned.isEmpty, screen.fromLater == nil {
        if let context = model.contextFilter {
          Text("Nothing for @\(context) today.").foregroundStyle(.secondary)
        } else if !plan.done.isEmpty {
          Text("All done for today.").foregroundStyle(.secondary)
        } else {
          nothingPlanned
        }
      }
      AddToToday(model: model, book: book, plan: plan)
    } header: {
      if screen.threeDone, screen.running == nil { Text("If there's time · \(plan.planned.count)") }
    }
    if !plan.routines.isEmpty {
      Section("Routines · \(plan.routines.count)") {
        ForEach(plan.routines) { RoutineRow(model: model, routine: $0, today: book.today) }
      }
    }
    let done = plan.done.count + plan.routinesDone.count
    if done > 0 {
      ListRowButton(title: "\(done) done today", systemImage: "checkmark.circle") { model.phaseTapped(.wrapUp) }
    }
  }

  @ViewBuilder private var nothingPlanned: some View {
    // One line where it fits, as on a Mac; on a phone the links go on their own line.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 4) {
        Text("Nothing planned yet. Pick something from").foregroundStyle(.secondary)
        pickFrom
      }
      VStack(alignment: .leading, spacing: 2) {
        Text("Nothing planned yet.").foregroundStyle(.secondary)
        HStack(spacing: 4) {
          Text("Pick something from").foregroundStyle(.secondary)
          pickFrom
        }
      }
    }
  }
}

/// Plan, Do and Wrap up, at the top of Today. The day moves through them by itself; choosing one holds until it does.
struct PhasePicker: View {
  let model: MainModel
  let phase: MainModel.DayPhase

  var body: some View {
    Picker("Phase of the day", selection: Binding(get: { phase }, set: { model.phaseTapped($0) })) {
      ForEach(MainModel.DayPhase.allCases) { Text($0.title).tag($0) }
    }
    .segments()
    .listRowSeparator(.hidden)
    .listRowBackground(Color.clear)
    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
  }
}

extension MainModel.DayPhase {
  var title: String {
    switch self {
    case .plan: "Plan"
    case .doing: "Do"
    case .wrapUp: "Wrap Up"
    }
  }
}

/// "Add to Today", where a task added lands: first under the line.
struct AddToToday: View {
  let model: MainModel
  let book: Book
  let plan: Book.TodayPlan

  var body: some View {
    AddHere(prompt: "Add to Today") { text in
      let added = await model.add(text, to: .scheduled(book.today), before: plan.landing)
      if added { model.addedToToday() }
      return added
    }
  }
}

/// Plan: what's left from earlier, what's due, and which three matter, then on with the day.
struct PlanPhase: View {
  let model: MainModel
  let book: Book
  let screen: MainModel.TodayScreen

  var body: some View {
    let plan = screen.plan
    let leftovers = book.inbox(in: model.contextFilter).leftovers
    // Those on Today are listed there.
    let routinesDue = book.routineGroups.due.filter { !$0.isPlanned(today: book.today) }
    if let pile = model.welcomeBack {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Text("Welcome back.").font(.title3.bold())
          Text("\(pile.count) \(pile.count == 1 ? "thing" : "things") piled up while you were away. Nothing is lost: send them all to the Backlog and start fresh, or go through them now.")
            .foregroundStyle(.secondary)
          ChoiceRow {
            Button("All to Backlog") { Task { await model.allToBacklog(pile) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
              .foregroundStyle(Palette.accentText)
            Button("Go Through Them") { model.goThroughThemTapped() }
          }
        }
        .padding(.vertical, 4)
      }
    } else if !leftovers.isEmpty {
      // Migration, as the journal does it each morning: each leftover comes into today, goes to another day, or is
      // dropped, from its own row here or one at a time in the Inbox, which asks about each.
      Section {
        ForEach(leftovers) { TaskRow(model: model, book: book, task: $0) }
        ListRowButton(title: "Go Through Them", systemImage: "rectangle.stack", accent: true) { model.go(to: .inbox) }
        ListRowButton(title: "All to Backlog", systemImage: Move.backlog.symbol) { Task { await model.allToBacklog(leftovers) } }
      } header: {
        Text("From earlier · \(leftovers.count)")
      } footer: {
        #if os(iOS)
          Text("Swipe right to bring one into today, left to put it off or drop it. Hold it for more.")
        #endif
      }
    }
    if !routinesDue.isEmpty {
      Section("Routines due · \(routinesDue.count)") {
        ForEach(routinesDue) { RoutineRow(model: model, routine: $0, today: book.today) }
      }
    }
    Section(screen.asking ? "Which \(matter(plan.places))?" : "Today · \(plan.planned.count)") {
      if screen.asking {
        PickList(model: model, plan: plan, picks: model.picks)
      } else if plan.planned.isEmpty {
        Text("Nothing planned yet.").foregroundStyle(.secondary)
      } else {
        ForEach(plan.three) { TaskRow(model: model, book: book, task: $0, matters: plan.split) }
        if !plan.ifThereIsTime.isEmpty {
          Text("If there's time").font(.callout).foregroundStyle(.secondary)
          ForEach(plan.ifThereIsTime) { TaskRow(model: model, book: book, task: $0) }
        }
      }
      AddToToday(model: model, book: book, plan: plan)
    }
    Section {
      Button { model.phaseTapped(.doing) } label: {
        Text("Start the Day").frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent).tint(Palette.accent)
      .foregroundStyle(Palette.accentText)
      .listRowSeparator(.hidden)
    }
  }
}

/// Wrap up: what got done today first, then what didn't, which the morning asks about unless it's moved now.
struct WrapUpPhase: View {
  let model: MainModel
  let book: Book
  let plan: Book.TodayPlan

  var body: some View {
    let done = plan.done.count + plan.routinesDone.count
    Section("Done today · \(done)") {
      ForEach(plan.done) { TaskRow(model: model, book: book, task: $0, stateInHeader: true) }
      ForEach(plan.routinesDone) { RoutineDoneRow(model: model, routine: $0, date: book.today) }
    }
    if !plan.planned.isEmpty {
      Section("Unfinished · \(plan.planned.count)") {
        ForEach(plan.planned) { TaskRow(model: model, book: book, task: $0) }
        ChoiceRow {
          Button("All to Tomorrow") { Task { await model.allToTomorrow(plan.planned) } }
          Button("All to Backlog") { Task { await model.allToBacklog(plan.planned) } }
        }
      }
    }
    DoneLog(model: model, book: book)
  }
}

extension TodayView {
  /// The task at `from` in `rows` moved to `to`, counted as `onMove` counts: before the row there now. Moved to the
  /// card's place, it goes up now; anywhere else, before the next task, which may be one folded away.
  private func moved(from: Int, to: Int, in rows: [TodayRow], _ screen: MainModel.TodayScreen) async {
    guard let task = rows[from].task, to != from, to != from + 1 else { return }
    let planned = screen.plan.planned
    let anchor = rows[min(to, rows.count)...].lazy.compactMap(\.task).first ?? planned.dropFirst(screen.shown.count).first
    if anchor?.id == planned.first?.id {
      await model.droppedOnNowCard(task)
    } else {
      await model.dropped(task, before: anchor)
    }
  }

  @ViewBuilder private var pickFrom: some View {
    Button("Inbox") { model.go(to: .inbox) }.buttonStyle(.textLink)
    Text("or").foregroundStyle(.secondary)
    Button("Later") { model.go(to: .later) }.buttonStyle(.textLink)
  }
}

private func counted(_ n: Int) -> String { ["", "one", "two", "three"][min(n, 3)] }
private func matter(_ n: Int) -> String { "\(counted(n)) \(n == 1 ? "matters" : "matter")" }

/// What Today lists under the Now card's place: its tasks, the card's first, with the line before what comes after
/// the three.
enum TodayRow: Identifiable {
  case task(Todo)
  case line

  var id: String {
    switch self {
    case .task(let task): task.id.rawValue
    case .line: "line"
    }
  }

  var task: Todo? {
    if case .task(let task) = self { task } else { nil }
  }

  static func rows(_ screen: MainModel.TodayScreen) -> [TodayRow] {
    screen.shown.enumerated().flatMap { i, task in screen.lineAt == i ? [.line, .task(task)] : [.task(task)] }
  }
}

struct FoldToggle: View {
  let model: MainModel
  let screen: MainModel.TodayScreen

  var body: some View {
    ListRowButton(title: "\(screen.underTheLine) more", systemImage: screen.folded ? "chevron.right" : "chevron.down") {
      model.foldButtonTapped()
    }
  }
}

/// Picking the day's three: tap them in the order they matter.
struct PickList: View {
  let model: MainModel
  let plan: Book.TodayPlan
  let picks: [Todo.ID]

  var body: some View {
    HStack {
      Text("Tap \(counted(plan.places)) in order. The rest wait under them.").foregroundStyle(.secondary)
      Spacer()
      Text("\(picks.count) of \(plan.places)").foregroundStyle(.secondary).monospacedDigit()
    }
    ForEach(plan.planned) { task in
      let at = picks.firstIndex(of: task.id)
      Button { Task { await model.pickTapped(task) } } label: {
        HStack {
          Text(task.title)
          Spacer()
          Text(at.map { "\($0 + 1)" } ?? "Pick").foregroundStyle(at == nil ? Color.secondary : Palette.text)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
    Button("Not Today") { model.notNowPickingButtonTapped() }.buttonStyle(.textLink)
  }
}

/// Today's first task as a card that helps finish it: its checkbox marks it done, Start runs ten minutes, Too big asks
/// for the first step, Not now asks when instead. Put off a week or more, Not now asks what's in the way.
struct NowCardView: View {
  @Bindable var model: MainModel
  let book: Book
  let screen: MainModel.TodayScreen
  let task: Todo
  let position: String
  var fromLater = false
  /// One of the day's three, which carries the journal's priority star as its row would.
  var matters = false

  var body: some View {
    let today = book.today
    let running = model.timer?.id == task.id ? model.timer : nil
    let ended = running.map { $0.endsAt <= .now } ?? false
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
        // Done is the card's main action: the rows' checkbox, in the accent color so it outranks Start.
        if running == nil, !fromLater {
          SignButton(kind: Signifier(task, today: today).kind) { await model.nowMove(task, to: .done(today)) }
        }
        (matters ? Text.starred(task.title) : Text(task.title))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture { model.taskTapped(task) }
          .accessibilityAction(named: "Details") { model.taskTapped(task) }
      }
      .font(.title2.bold())
      if let notes = task.notes { Text(notes).foregroundStyle(.secondary).lineLimit(3) }
      let meta = [task.context.map { "@\($0)" }, task.putOffLabel(today: today)].compactMap { $0 }
      if running == nil, !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary) }
      if let running {
        TimerText(endsAt: running.endsAt).font(.system(size: 40, weight: .semibold).monospacedDigit())
        if ended { Text("Ten minutes. Keep going? Stopping is fine. It stays up next.").foregroundStyle(.secondary) }
        ChoiceRow {
          Button("Done", systemImage: "checkmark") { Task { await model.nowMove(task, to: .done(today)) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
            .foregroundStyle(Palette.accentText)
          if ended { Button("10 More", systemImage: "goforward.10") { Task { await model.startButtonTapped(task) } } }
          Button("Stop", systemImage: "stop.fill") { model.stopButtonTapped() }
        }
      } else if fromLater {
        Label("From Later", systemImage: "calendar").font(.callout).foregroundStyle(.secondary)
        Button("Start", systemImage: "play.fill") { Task { await model.startButtonTapped(task) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
          .foregroundStyle(Palette.accentText)
      } else {
        modeView(today)
      }
    }
    .padding(.vertical, 8)
    // Washed in the accent, so the card stands apart from the rows it shares a reorderable list with.
    .listRowBackground(Color.rowBackground.overlay(Palette.accent.opacity(0.08)))
    .contextMenu {
      if running == nil, !fromLater {
        Button("Done", systemImage: "checkmark") { Task { await model.nowMove(task, to: .done(today)) } }
        Button("Too Big…", systemImage: "square.split.2x2") { model.setNowMode(.tooBig, for: task) }
        Button("Not Now…", systemImage: "clock.arrow.circlepath") { model.notNowButtonTapped(task) }
        Divider()
      }
      Button("Details…", systemImage: "info.circle") { model.taskTapped(task) }
    }
    #if os(iOS)
    // Right moves the task along, left sets it aside; a full swipe takes the first button.
    .swipeActions(edge: .leading) {
      if running == nil, !fromLater {
        Button("Done", systemImage: "checkmark") { Task { await model.nowMove(task, to: .done(today)) } }
          .tint(Palette.Fill.accent)
        Button("Start", systemImage: "play.fill") { Task { await model.startButtonTapped(task) } }.tint(Palette.Fill.ahead)
      }
    }
    .swipeActions(edge: .trailing) {
      if running == nil, !fromLater {
        Button("Not Now…", systemImage: "clock.arrow.circlepath") { model.notNowButtonTapped(task) }.tint(Palette.Fill.neutral)
        Button("Too Big…", systemImage: "square.split.2x2") { model.setNowMode(.tooBig, for: task) }.tint(Palette.Fill.attention)
      }
    }
    #endif
    .help(position)
  }

  @ViewBuilder
  private func modeView(_ today: LocalDate) -> some View {
    switch model.nowMode(for: task) {
    case .quick:
      // The checkbox by the title is Done and Start comes second; the ways out of the task wait behind More.
      HStack {
        Button("Start", systemImage: "play.fill") { Task { await model.startButtonTapped(task) } }.buttonStyle(.bordered)
          .foregroundStyle(Palette.accent).layoutPriority(1)
        Spacer()
        Menu("More") {
          Button("Not Now…", systemImage: "clock.arrow.circlepath") { model.notNowButtonTapped(task) }
          Button("Too Big…", systemImage: "square.split.2x2") { model.setNowMode(.tooBig, for: task) }
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .fixedSize()
      }
    case .tooBig:
      ChoiceRow {
        Text("Under two minutes? Just do it.").foregroundStyle(.secondary)
        Button("Done") { Task { await model.nowMove(task, to: .done(today)) } }
      }
      Text("What's the first thing you'd physically do?").font(.headline)
      TextField("First step", text: $model.firstStepText)
        .textFieldStyle(.roundedBorder)
        .onSubmit { Task { await model.saveStepButtonTapped(task) } }
      Text("It goes first in the task's notes.").font(.callout).foregroundStyle(.secondary)
      ChoiceRow {
        Button("Back") { model.setNowMode(.quick, for: task) }
        Button("Save step") { Task { await model.saveStepButtonTapped(task) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
      }
    case .notNow:
      Text("When, then?").font(.headline)
      ChoiceRow {
        laterToday
        Button("Tomorrow", systemImage: Move.tomorrow.symbol) { Task { await model.nowMove(task, to: .scheduled(today.adding(days: 1))) } }
        DayPickerButton(title: "Pick day", today: today) { day in Task { await model.nowMove(task, to: .scheduled(day)) } }
        Button("Backlog", systemImage: Move.backlog.symbol) { Task { await model.nowMove(task, to: .backlog) } }
        Button("Waiting…", systemImage: Move.waiting(days: 0).symbol) { model.setNowMode(.wait, for: task) }
      }
      back
    case .stuck:
      Text("Put off \(task.daysPutOff(today: today)) days. What's in the way?").font(.headline)
      ChoiceRow {
        Button("Too big") { model.setNowMode(.tooBig, for: task) }
        DayPickerButton(title: "Wrong day", today: today) { day in Task { await model.nowMove(task, to: .scheduled(day)) } }
        Button("Not happening", role: .destructive) { Task { await model.nowMove(task, to: .canceled) } }
        laterToday
      }
      back
    case .wait:
      Text("Check back when?").font(.headline)
      ChoiceRow {
        CheckBackButtons(today: today, current: task.placement.waitingDay) { day in
          Task { await model.nowMove(task, to: .waiting(day)) }
        }
      }
      back
    }
  }

  @ViewBuilder private var laterToday: some View {
    if screen.laterAt != nil {
      Button("Later today") { Task { await model.laterTodayButtonTapped() } }
    }
  }

  private var back: some View {
    Button("Back") { model.setNowMode(.quick, for: task) }.buttonStyle(.textLink)
  }
}

/// What got done on the days before today, latest first, folded away until asked for.
struct DoneLog: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let days = book.contents.doneBefore(book.today)
    if !days.isEmpty {
      ListRowButton(
        title: model.doneLogShown > 0 ? "Hide earlier days" : "Show earlier days",
        systemImage: model.doneLogShown > 0 ? "chevron.down" : "chevron.right"
      ) { model.showEarlierDaysTapped() }
      ForEach(days.prefix(model.doneLogShown), id: \.date) { day in
        Section("\(day.date.past(today: book.today)) · \(day.tasks.count + day.routines.count)") {
          ForEach(day.tasks) { TaskRow(model: model, book: book, task: $0, stateInHeader: true) }
          ForEach(day.routines) { RoutineDoneRow(model: model, routine: $0, date: day.date) }
        }
      }
      if model.doneLogShown > 0, days.count > model.doneLogShown {
        ListRowButton(title: "Show more days", systemImage: "chevron.down") { model.showMoreDaysTapped() }
      }
    }
  }
}

/// A routine done on `date`; its mark takes the day back off.
struct RoutineDoneRow: View {
  let model: MainModel
  let routine: Routine
  let date: LocalDate

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
      SignButton(kind: .done) { await model.log(routine, on: date, done: false) }
      VStack(alignment: .leading, spacing: 2) {
        Text(routine.name)
        Text((["Routine", routine.rhythmLabel] as [String?]).compactMap { $0 }.joined(separator: " · "))
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
    }
    .contentShape(Rectangle())
    .onTapGesture { model.routineTapped(routine) }
    .accessibilityAction(named: "Details") { model.routineTapped(routine) }
  }
}

// MARK: Inbox

struct InboxView: View {
  @Bindable var model: MainModel
  let book: Book

  var body: some View {
    let inbox = book.inbox(in: model.contextFilter)
    let queue = model.sortQueue
    VStack(spacing: 0) {
      // What the ⋯ menu held: the Inbox as a list or one card at a time, and clearing all of it.
      if queue.current != .empty {
        HStack {
          Picker("Show", selection: Binding(model.$sortAsList)) {
            Text("One at a Time").tag(false)
            Text("List").tag(true)
          }
          .segments()
          .fixedSize()
          Spacer()
          if queue.queued.count > 1 {
            Button("All \(queue.queued.count) to Backlog") { Task { await model.allToBacklog(queue.queued) } }
              .buttonStyle(.textLink)
          }
        }
        .padding(.horizontal)
        .padding(.top, 8)
      }
      if model.sortAsList || queue.current == .empty {
        List {
          ForEach(inbox.tasks) { task in
            TaskRow(model: model, book: book, task: task, meta: task.since(today: book.today, calendar: model.calendar))
          }
          ForEach(inbox.stalled) { ProjectSection(model: model, book: book, entry: TaskBook.ProjectSteps(project: $0, steps: [])) }
        }
        .overlay {
          if queue.current == .empty {
            ContentUnavailableView(
              "All clear", systemImage: "tray",
              description: Text(model.contextFilter.map { "Nothing for @\($0) to sort." } ?? "Anything you capture lands here."))
          }
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            switch queue.current {
            case .task(let task): SortCard(model: model, book: book, task: task)
            case .project(let project): ProjectCard(model: model, project: project, progress: queue.progress)
            case .allSkipped(let count):
              HStack {
                Text("\(count) skipped, still here")
                Button("Go through again") { model.goThroughAgainTapped() }
              }
            case .empty: EmptyView()
            }
          }
          .frame(maxWidth: 560)
          .padding()
          .frame(maxWidth: .infinity)
        }
      }
    }
  }

}

struct SortCard: View {
  @Bindable var model: MainModel
  let book: Book
  let task: Todo

  var body: some View {
    let today = book.today
    let queue = model.sortQueue
    let decided = queue.isDecided(task, today: today)
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(queue.progress)
        Spacer()
        Text(queue.origin)
      }
      .font(.caption).foregroundStyle(.secondary)
      // The card leads with its question; a stuck card asks its own below.
      if !decided, !queue.isStuck(task, today: today), queue.mode == .quick {
        Text(queue.question).font(.headline)
      }
      Text(task.title).font(.title2.bold())
      NotesEditor(model: model, task: task)
      Text(meta(today, decided: decided)).font(.callout).foregroundStyle(.secondary)
      if queue.isStuck(task, today: today) {
        Text("Skipped \(task.skips) times. What’s in the way?").font(.headline)
        ChoiceRow {
          Button("Too big") { model.sortQueue.mode = .firstStep }
          DayPickerButton(title: "Wrong day", today: today) { day in move(.scheduled(day)) }
          Button("Backlog") { move(.backlog) }
          Button("Not happening", role: .destructive) { move(.canceled) }
        }
        Button("Show all options") { model.sortQueue.showAllOptions = true }.buttonStyle(.textLink)
      } else {
        steps(today)
      }
      if decided || queue.mode != .quick { Divider() }
      if decided {
        Button("Next", systemImage: "arrow.right") { model.nextCardTapped() }.buttonStyle(.borderedProminent).tint(Palette.accent).foregroundStyle(Palette.accentText).keyboardShortcut(.defaultAction)
      } else {
        if queue.mode != .quick {
          HStack {
            Button("Back", systemImage: "chevron.left") {
              model.sortQueue.mode = .quick
              model.sortQueue.showAllOptions = false
            }
            .buttonStyle(.textLink)
            Spacer()
            Button("Skip", systemImage: "arrow.uturn.forward") { Task { await model.cardSkipped(task) } }.buttonStyle(.textLink)
          }
        }
      }
    }
    .padding(16)
    .background(Color.rowBackground, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    // The choices are quiet, so the one already made and the way on stand out.
    .tint(Palette.text)
  }

  @ViewBuilder
  private func steps(_ today: LocalDate) -> some View {
    let queue = model.sortQueue
    switch queue.mode {
    case .quick:
      // Wraps on the Mac too: six placements don't fit one line of a narrow window.
      FlowLayout(spacing: 8) {
        when(today)
        Button(queue.wasWaiting ? "Still Waiting…" : "Waiting…", systemImage: Move.waiting(days: 0).symbol) { model.sortQueue.mode = .wait }
          .buttonStyle(.bordered)
        Menu("More") {
          Button("Done", systemImage: Move.done.symbol) { move(.done(today)) }
          Button("Think It Through", systemImage: "lightbulb") { model.sortQueue.mode = .want }
          Button("Skip", systemImage: "arrow.uturn.forward") { Task { await model.cardSkipped(task) } }
          Divider()
          Button("Drop", systemImage: "trash", role: .destructive) { move(.canceled) }
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
      }
      WhereChips(model: model, task: task)
    case .wait:
      Text("Check back when?").font(.headline)
      HStack { CheckBackButtons(today: today, current: task.placement.waitingDay) { move(.waiting($0)) } }
      WhereChips(model: model, task: task)
    case .want:
      Text("Step 1 of 3: Still want to do this?").font(.headline)
      ChoiceRow {
        Button("Yes") { model.sortQueue.mode = .firstStep }
        Button("No, drop it", role: .destructive) { move(.canceled) }
      }
    case .firstStep:
      ChoiceRow {
        Text("Under two minutes? Do it now.").foregroundStyle(.secondary)
        Button("Done") { move(.done(today)) }
      }
      Text("Step 2 of 3: What’s the first thing you’d physically do?").font(.headline)
      TextField("First step", text: $model.sortQueue.firstStep)
        .textFieldStyle(.roundedBorder)
        .onSubmit { Task { await model.takeFirstStepTapped(task) } }
      if task.project == nil {
        Toggle("If that changes the title, keep “\(task.title)” as a project", isOn: $model.sortQueue.keepAsProject)
      }
      Button("Next") { Task { await model.takeFirstStepTapped(task) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
    case .when:
      Text("Step 3 of 3: When will you do it?").font(.headline)
      ChoiceRow {
        when(today)
        Button("Waiting") { model.sortQueue.mode = .wait }
      }
      WhereChips(model: model, task: task)
    }
  }

  @ViewBuilder
  private func when(_ today: LocalDate) -> some View {
    let tomorrow = today.adding(days: 1)
    let day = task.placement.scheduledDay
    Button("Today", systemImage: Move.today.symbol) { move(.scheduled(today)) }.marked(day == today)
    Button("Tomorrow", systemImage: Move.tomorrow.symbol) { move(.scheduled(tomorrow)) }.marked(day == tomorrow)
    let picked = day.flatMap { $0 > tomorrow ? $0 : nil }
    DayPickerButton(title: picked?.label(today: today) ?? "Pick day", today: today, selected: day, marked: picked != nil) {
      move(.scheduled($0))
    }
    Button("Backlog", systemImage: Move.backlog.symbol) { move(.backlog) }.marked(task.placement == .backlog)
  }

  private func meta(_ today: LocalDate, decided: Bool) -> String {
    let project = book.projectSteps(task.project).map { book.isNextAction(task) ? "Next for \($0.project.name)" : $0.project.name }
    return [decided ? nil : task.since(today: today, calendar: model.calendar), project, task.putOffLabel(today: today), task.skippedLabel]
      .compactMap { $0 }.joined(separator: " · ")
  }

  private func move(_ placement: Placement) {
    Task { await model.cardMove(task, to: placement) }
  }
}

/// A project with nothing to do next: it gets a next action, is finished, or waits.
struct ProjectCard: View {
  let model: MainModel
  let project: Project
  let progress: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(progress)
        Spacer()
        Text("Project")
      }
      .font(.caption).foregroundStyle(.secondary)
      Text(project.name).font(.title2.bold())
      Text("No next action").foregroundStyle(.secondary)
      AddHere(prompt: "What's the next action?", label: "Next action") { await model.add($0, to: .backlog, project: project.id) }
      ChoiceRow {
        Button("Project is finished") { Task { await model.closeProject(project) } }
        Spacer()
        Button("Skip for now") { model.projectSkipped(project) }
      }
    }
    .padding(16)
    .background(Color.rowBackground, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    // The choices are quiet, so the one already made and the way on stand out.
    .tint(Palette.text)
  }
}

/// A task's notes, saved when the field is left.
struct NotesEditor: View {
  let model: MainModel
  let task: Todo
  @State private var text = ""
  @FocusState private var focused: Bool

  var body: some View {
    TextField("Add notes", text: $text, axis: .vertical)
      .lineLimit(1...6)
      .textFieldStyle(.plain)
      .foregroundStyle(.secondary)
      .focused($focused)
      .onAppear { text = task.notes ?? "" }
      .onChange(of: task.notes) { if !focused { text = task.notes ?? "" } }
      .onChange(of: focused) {
        guard !focused else { return }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed != (task.notes ?? "") else { return }
        Task { await model.perform([.taskNotesSet(id: task.id, notes: typed.isEmpty ? nil : typed)]) }
      }
  }
}

/// The contexts a task could have, and a new one. Clicking the one it has takes it off.
struct WhereChips: View {
  let model: MainModel
  let task: Todo
  @State private var naming = false
  @State private var typed = ""

  var body: some View {
    WhereMenu(contexts: model.recentContexts, current: task.context, naming: $naming) { context in
      Task { await model.setContext(task, context) }
    }
    .menuStyle(.button)
    .buttonStyle(.bordered)
    .alert("New Context", isPresented: $naming) {
      TextField("Name", text: $typed)
      Button("Add") {
        if let context = Context.normalize(typed) { Task { await model.setContext(task, context) } }
        typed = ""
      }
      Button("Cancel", role: .cancel) { typed = "" }
    }
  }
}

/// Where a task gets done, as one menu that shows the one it has.
struct WhereMenu: View {
  let contexts: [String]
  let current: String?
  @Binding var naming: Bool
  /// On a card it stands alone, so it shows a symbol; a form row already says "Where".
  var icon = true
  let pick: (String?) -> Void

  var body: some View {
    Menu {
      Picker("Where", selection: Binding(get: { current }, set: pick)) {
        Text("Anywhere").tag(String?.none)
        ForEach(contexts, id: \.self) { Text("@\($0)").tag(String?.some($0)) }
      }
      .pickerStyle(.inline)
      Divider()
      Button("New Context…", systemImage: "plus") { naming = true }
    } label: {
      if icon {
        Label(current.map { "@\($0)" } ?? "Where", systemImage: "mappin.and.ellipse")
      } else {
        Text(current.map { "@\($0)" } ?? "anywhere")
      }
    }
    .fixedSize()
  }
}

// MARK: Later

struct LaterView: View {
  @Bindable var model: MainModel
  let book: Book

  var body: some View {
    VStack(spacing: 0) {
      Picker("List", selection: $model.grouping) {
        ForEach(MainModel.Grouping.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      .segments()
      .frame(maxWidth: 420)
      .padding(8)
      switch model.grouping {
      case .project: ProjectsView(model: model, book: book)
      case .someday: SomedayView(model: model, book: book)
      case .routines: RoutinesView(model: model, book: book)
      case .day:
        GeometryReader { geometry in
          if geometry.size.width >= 960 {
            BoardView(model: model, book: book)
          } else {
            ByDayView(model: model, book: book)
          }
        }
      }
    }
  }
}

extension MainModel.Grouping {
  var title: String {
    switch self {
    case .day: "Days"
    case .project: "Projects"
    case .someday: "Someday"
    case .routines: "Routines"
    }
  }
}

/// The coming week as a strip of counts, then only the days with something planned, then later months folded to a
/// line each, so distant time takes less room.
struct ByDayView: View {
  let model: MainModel
  let book: Book
  /// The day tapped in the strip, listed even with nothing on it so it can be added to.
  @State private var selected: LocalDate?
  @State private var openMonths: Set<String> = []

  var body: some View {
    let later = book.later(in: model.contextFilter)
    let week = Array(later.listed.prefix(Book.emptyDaysListed))
    let weekEnd = book.today.adding(days: Book.emptyDaysListed)
    let months = MonthGroup.groups(later.days.filter { $0.date > weekEnd }, today: book.today)
    let shown = week.filter { !$0.tasks.isEmpty || $0.date == selected }
    ScrollViewReader { proxy in
      List {
        WeekStrip(days: week, today: book.today, selected: $selected)
          .listRowSeparator(.hidden)
          .listRowBackground(Color.clear)
        if shown.isEmpty, months.isEmpty {
          Text("Nothing planned this week. Tap a day to add to it.").foregroundStyle(.secondary)
        }
        ForEach(shown) { day in
          TaskSection(model: model, book: book, tasks: day.tasks, stateInHeader: true) {
            Text("\(day.date.label(today: book.today)) \(day.tasks.isEmpty ? "" : "· \(day.tasks.count)")")
          } footer: {
            AddHere(prompt: "Add to \(day.date.label(today: book.today))") { await model.add($0, to: .scheduled(day.date)) }
          }
        }
        ForEach(months) { month in
          let open = openMonths.contains(month.id)
          Section {
            ListRowButton(title: "\(month.title) · \(month.tasks.count)", systemImage: open ? "chevron.down" : "chevron.right") {
              if open { openMonths.remove(month.id) } else { openMonths.insert(month.id) }
            }
            if open {
              ForEach(month.tasks) { task in
                TaskRow(model: model, book: book, task: task)
              }
            }
          }
        }
      }
      .onChange(of: selected) {
        guard let selected else { return }
        withAnimation { proxy.scrollTo(selected, anchor: .top) }
      }
    }
  }
}

/// Tasks planned in one month past the coming week.
struct MonthGroup: Identifiable {
  let id: String
  let title: String
  var tasks: [Todo]

  static func groups(_ days: [Book.Later.Day], today: LocalDate) -> [MonthGroup] {
    var groups: [MonthGroup] = []
    for day in days {
      let id = "\(day.date.year)-\(day.date.month)"
      if groups.last?.id == id {
        groups[groups.count - 1].tasks += day.tasks
      } else {
        let format: Date.FormatStyle = day.date.year == today.year ? .dateTime.month(.wide) : .dateTime.month(.wide).year()
        groups.append(MonthGroup(id: id, title: day.date.formatted(format), tasks: day.tasks))
      }
    }
    return groups
  }
}

/// Seven days, each a weekday and how many tasks are planned on it; a dot for none. Tapping one goes to it.
struct WeekStrip: View {
  let days: [Book.Later.Day]
  let today: LocalDate
  @Binding var selected: LocalDate?

  var body: some View {
    HStack(spacing: 4) {
      ForEach(days) { day in
        let on = selected == day.date
        Button { selected = day.date } label: {
          VStack(spacing: 2) {
            Text(day.date.formatted(.dateTime.weekday(.abbreviated))).font(.caption2).foregroundStyle(.secondary)
            Text(day.tasks.isEmpty ? "·" : "\(day.tasks.count)").font(.headline).monospacedDigit()
              .foregroundStyle(day.tasks.isEmpty ? Color.secondary : Color.primary)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 6)
          .background(Color.rowBackground, in: RoundedRectangle(cornerRadius: 8))
          .overlay {
            RoundedRectangle(cornerRadius: 8)
              .strokeBorder(on ? AnyShapeStyle(Palette.text) : AnyShapeStyle(.separator), lineWidth: on ? 1.5 : 1)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.date.label(today: today)), \(day.tasks.count) planned")
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }
}

/// The backlog, the oldest first so the longest-sitting tasks come up, and what's waiting.
struct SomedayView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let later = book.later(in: model.contextFilter)
    let oldest = later.backlog.sorted { $0.createdAt < $1.createdAt }
    List {
      TaskSection(
        model: model, book: book, tasks: oldest, stateInHeader: true, reorderable: false
      ) {
        Text("Backlog, oldest first \(oldest.isEmpty ? "" : "· \(oldest.count)")")
      } footer: {
        AddHere(prompt: "Add to Backlog") { await model.add($0, to: .backlog) }
      }
      TaskSection(model: model, book: book, tasks: later.waiting, reorderable: false) {
        Text("Waiting \(later.waiting.isEmpty ? "" : "· \(later.waiting.count)")")
      } footer: {
        AddWaiting(model: model, today: book.today)
      }
    }
  }
}

/// Adds tasks straight to Waiting; each asks when to check back before it's saved.
struct AddWaiting: View {
  let model: MainModel
  let today: LocalDate
  @State private var asking: String?

  var body: some View {
    if let title = asking {
      VStack(alignment: .leading, spacing: 6) {
        Text("Check back when?").font(.headline)
        Text("“\(title)” stays off every day until then.").foregroundStyle(.secondary)
        ChoiceRow {
          CheckBackButtons(today: today) { day in
            asking = nil
            Task { await model.add(title, to: .waiting(day)) }
          }
          Button("Cancel") { asking = nil }
        }
      }
    } else {
      AddHere(prompt: "Waiting on…") { text in
        asking = text
        return true
      }
    }
  }
}

/// Later's days side by side, then the backlog and what's waiting. Tasks are dragged between columns.
struct BoardView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let later = book.later(in: model.contextFilter)
    let screen = model.todayScreen!
    HStack(alignment: .top, spacing: 0) {
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 8) {
          ForEach(book.boardDays, id: \.self) { day in
            let tasks = day == book.today ? screen.shown : later.days.first { $0.date == day }?.tasks ?? []
            column(day.label(today: book.today), tasks: tasks, to: .scheduled(day)) {
              AddHere(prompt: "Add to \(day.label(today: book.today))") { text in
                await model.add(text, to: .scheduled(day), before: day == book.today ? screen.plan.landing : nil)
              }
            }
          }
        }
        .padding(8)
      }
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        column("Backlog", tasks: later.backlog, to: .backlog) {
          AddHere(prompt: "Add to Backlog") { await model.add($0, to: .backlog) }
        }
        column("Waiting", tasks: later.waiting, to: nil) { AddWaiting(model: model, today: book.today) }
      }
      .frame(width: 280)
      .padding(8)
    }
  }

  private func column<Footer: View>(
    _ title: String, tasks: [Todo], to placement: Placement?, @ViewBuilder footer: () -> Footer
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("\(title) \(tasks.isEmpty ? "" : "· \(tasks.count)")").font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(tasks) { task in
            TaskRow(model: model, book: book, task: task, stateInHeader: true)
              .draggable(task.id.rawValue)
              .dropDestination(for: String.self) { ids, _ in drop(ids, onto: task, in: placement) }
          }
          if tasks.isEmpty { Text("Nothing planned").font(.callout).foregroundStyle(.tertiary) }
          footer()
        }
      }
    }
    .frame(width: 240, alignment: .topLeading)
    .frame(maxHeight: .infinity, alignment: .top)
    .padding(8)
    .background(Color.rowBackground, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    .dropDestination(for: String.self) { ids, _ in drop(ids, onto: nil, in: placement) }
  }

  /// Moves the dropped task to the column, before `anchor` when it's dropped on a task. Dropped on Waiting, it opens
  /// the sheet, which asks when to check back.
  private func drop(_ ids: [String], onto anchor: Todo?, in placement: Placement?) -> Bool {
    guard let id = ids.first, let task = book.tasks.first(where: { $0.id.rawValue == id }) else { return false }
    guard let placement else {
      model.taskTapped(task)
      if case .taskDetail(let detail) = model.destination { detail.holding = true }
      return true
    }
    Task {
      if task.placement != placement { await model.move(task, to: placement) }
      if let anchor, anchor.id != task.id { await model.reorder(task, .before, anchor) }
    }
    return true
  }
}

struct ProjectsView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let projects = book.projects(in: model.contextFilter)
    List {
      ForEach(projects, id: \.project.id) { ProjectSection(model: model, book: book, entry: $0) }
      if model.contextFilter == nil {
        AddHere(prompt: "New project", label: "New project") { name in
          await model.startProject(name)
          return true
        }
      }
    }
    .overlay {
      if projects.isEmpty {
        ContentUnavailableView(
          "No projects yet", systemImage: "folder",
          description: Text(model.contextFilter.map { "No project has a step for @\($0)." } ?? "Start one below."))
      }
    }
  }
}

/// A project shows its next action and keeps the rest folded away, or asks for one when it has none.
struct ProjectSection: View {
  let model: MainModel
  let book: Book
  let entry: TaskBook.ProjectSteps
  @State private var unfolded = false

  var body: some View {
    let steps = entry.steps
    let shown = model.contextFilter.map { c in steps.filter { $0.context == c } } ?? (unfolded ? steps : Array(steps.prefix(1)))
    TaskSection(model: model, book: book, tasks: shown, meta: { $0.whenLabel(today: book.today) }, inProject: true) {
      HStack {
        Text(entry.project.name)
        if steps.isEmpty {
          Badge(text: "No next action", warn: true)
        } else if model.contextFilter == nil {
          Button(unfolded ? "Hide later steps" : steps.count == 1 ? "Add a step" : "\(steps.count - 1) later \(steps.count == 2 ? "step" : "steps")") {
            unfolded.toggle()
          }
          .buttonStyle(.textLink)
        }
      }
    } footer: {
      if steps.isEmpty {
        AddHere(prompt: "What's the next action?", label: "Next action") { await model.add($0, to: .backlog, project: entry.project.id) }
        Button("Project is finished") { Task { await model.closeProject(entry.project) } }
      } else if unfolded, model.contextFilter == nil {
        AddHere(prompt: "Add a step", label: "Add a step") { await model.add($0, to: .backlog, project: entry.project.id) }
      }
    }
  }
}

// MARK: Routines

struct RoutinesView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let groups = book.routineGroups
    List {
      if groups.isEmpty {
        Text("Things you do now and then, to see when you last did them. Give one a rhythm and it says when it's due.")
          .foregroundStyle(.secondary)
      }
      section("Due", groups.due)
      section("Ready", groups.ready)
      section("Coming up", groups.comingUp)
      section("Whenever", groups.whenever)
      AddHere(prompt: "New routine", label: "New routine") { await model.addRoutine($0) }
    }
  }

  @ViewBuilder
  private func section(_ title: String, _ routines: [Routine]) -> some View {
    if !routines.isEmpty {
      Section("\(title) · \(routines.count)") {
        ForEach(routines) { RoutineRow(model: model, routine: $0, today: book.today) }
      }
    }
  }
}

struct RoutineRow: View {
  let model: MainModel
  let routine: Routine
  let today: LocalDate
  @State private var asking = false
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let status = routine.status(today: today)
    VStack(alignment: .leading, spacing: 4) {
      // At accessibility sizes the button goes under the name: beside it it'd leave the facts no width.
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 6) {
          info(status)
          buttons(status)
        }
      } else {
        HStack {
          info(status)
          Spacer()
          buttons(status)
        }
      }
      if asking, status.isDue {
        ChoiceRow {
          Text("Ask again in").font(.caption).foregroundStyle(.secondary)
          NotYetPicker(controlSize: .small) { days in
            asking = false
            Task { await model.notYet(routine, days: days) }
          }
        }
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { model.routineTapped(routine) }
    .accessibilityAction(named: "Details") { model.routineTapped(routine) }
    .contextMenu {
      if !routine.days.contains(today) {
        if routine.isPlanned(today: today) {
          Button("Not Today", systemImage: "sun.min") {
            Task { await model.planToday(routine, false) }
          }
        } else if status.backOn == nil {
          Button("Do Today", systemImage: "sun.max") { Task { await model.planToday(routine, true) } }
        }
        if status.isDue, !routine.isPlanned(today: today) {
          Button("Not Yet…", systemImage: "clock") { asking = true }
        }
      }
      Button("Details…", systemImage: "info.circle") { model.routineTapped(routine) }
    }
  }

  private func info(_ status: Routine.Status) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(routine.name)
      // One fact to a line, as on the web: side by side they wrap mid-word in the width the buttons leave.
      VStack(alignment: .leading, spacing: 2) {
        if let label = status.label(today: today) {
          if status.isDue { Badge(text: label, warn: true) } else { Label(label, systemImage: "calendar") }
        }
        Text(routine.lastDone(today: today))
        if routine.isPlanned(today: today), !routine.days.contains(today) { Label("On Today", systemImage: "sun.max") }
      }
      .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func buttons(_ status: Routine.Status) -> some View {
    let doneToday = routine.days.contains(today)
    return Button {
      Task { await model.log(routine, done: !doneToday) }
    } label: {
      Image(systemName: doneToday ? "checkmark.circle.fill" : "checkmark.circle").font(.title3)
        .foregroundStyle(.secondary)
    }
    .buttonStyle(.borderless)
    .help(doneToday ? "Undo today" : "Did it")
    .accessibilityLabel(doneToday ? "Undo today" : "Did it")
  }
}
