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
    VStack(spacing: 0) {
      PhasePicker(model: model, phase: phase)
      List {
        switch phase {
        case .plan: PlanPhase(model: model, book: book, screen: screen)
        case .doing: doing(screen)
        case .wrapUp: WrapUpPhase(model: model, book: book, plan: screen.plan)
        }
      }
      // Each phase is its own page, so it opens at its top.
      .id(phase)
      .transition(.opacity)
    }
  }

  /// Do: the Now card and the list, and nothing that asks for a decision.
  @ViewBuilder
  private func doing(_ screen: MainModel.TodayScreen) -> some View {
    let plan = screen.plan
    let three = Set(plan.split ? plan.three.map(\.id) : [])
    let finished = screen.threeDone && screen.running == nil
    // One section whether the three are open or done, so its stars are the same ones and the third is seen landing.
    Section {
      if finished {
        VStack(alignment: .leading, spacing: 2) {
          Text("Your three are done.")
          Text("Stopping here is fine.").font(.callout).foregroundStyle(.secondary)
        }
      } else if let running = screen.running {
        NowCardView(model: model, book: book, screen: screen, task: running, position: "", matters: three.contains(running.id))
        let rest = plan.items.filter { $0.isOpen && $0.task?.id != running.id }
        if !rest.isEmpty {
          FoldRow(title: "\(rest.count) more", isOpen: model.restShown) { model.restShown.toggle() }
          if model.restShown {
            ForEach(rest) { DayItemRow(model: model, book: book, item: $0, matters: $0.task.map { three.contains($0.id) } ?? false) }
          }
        }
      } else {
        // The card and the rows are one reorderable list, on the Mac and the iPhone alike: a task moved above the
        // card goes up now, and the card's own task moved down goes there. Planned routines sit where the user put
        // them, above the card too. The list's own reordering leaves the rows' swipes working, which `.draggable`
        // doesn't on iOS.
        let lineAt = screen.lineAt
        ForEach(ListedRow.rows(screen.shown, lineAt: lineAt)) { row in
          switch row {
          case .item(.task(let task)) where task.id == screen.now?.id:
            NowCardView(
              model: model, book: book, screen: screen, task: task, position: screen.position,
              matters: three.contains(task.id))
          case .item(let item):
            DayItemRow(
              model: model, book: book, item: item, upNow: true, matters: item.task.map { three.contains($0.id) } ?? false)
          case .line:
            FoldToggle(model: model, screen: screen).moveDisabled(true)
          }
        }
        .onMove(perform: model.rowsMove ? { from, to in
          guard let from = from.first else { return }
          // The line isn't an item, so what's under it counts one less.
          let item = { (row: Int) in row > lineAt ?? .max ? row - 1 : row }
          Task { await model.dropped(from: item(from), to: item(to)) }
        } : nil)
        if screen.folded { FoldToggle(model: model, screen: screen) }
        if let task = screen.fromLater {
          NowCardView(model: model, book: book, screen: screen, task: task, position: "From Later", fromLater: true)
        }
      }
      if plan.planned.isEmpty, screen.fromLater == nil {
        if let context = model.contextFilter {
          Text("Nothing for @\(context) today.").foregroundStyle(.secondary)
        } else if plan.items.isEmpty, plan.done.isEmpty {
          nothingPlanned
        } else if !plan.items.contains(where: \.isOpen) {
          Text("All done for today.").foregroundStyle(.secondary)
        }
      }
      if !finished { AddToToday(model: model, book: book, plan: plan) }
    } header: {
      if plan.split {
        HStack {
          Text("Your three")
          Spacer()
          ThreeStars(filled: 3 - plan.places)
        }
      }
    }
    if finished {
      Section("If there's time · \(plan.planned.count)") {
        ForEach(plan.items) { DayItemRow(model: model, book: book, item: $0) }
          .onMove(perform: model.rowsMove ? { from, to in
            guard let from = from.first else { return }
            Task { await model.dropped(from: from, to: to) }
          } : nil)
        AddToToday(model: model, book: book, plan: plan)
      }
    }
    RoutinesToday(model: model, today: book.today, routines: book.routinesNotPlanned, title: "Routines due")
    if !plan.done.isEmpty {
      ListRowButton(title: "\(plan.done.count) done today", systemImage: Move.done.symbol) { model.phaseTapped(.wrapUp) }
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

/// The journal's priority stars for the day's three, one filled in for each that's done.
struct ThreeStars: View {
  let filled: Int

  var body: some View {
    HStack(spacing: 5) {
      ForEach(0..<3, id: \.self) { at in
        Image(systemName: "asterisk")
          .foregroundStyle(.quaternary)
          .overlay {
            if at < filled {
              Image(systemName: "asterisk").foregroundStyle(Palette.star)
                .transition(.scale(scale: 2.2).combined(with: .opacity))
            }
          }
      }
    }
    .font(.subheadline.weight(.heavy))
    .animation(Motion.stamp, value: filled)
    .sensoryFeedback(trigger: filled) { before, now in now == 3 && before < 3 ? .success : nil }
    .help("\(filled) of three done")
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
    .placeSegments()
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
    let leftovers = book.inbox(in: model.contextFilter).fromEarlier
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
        ForEach(leftovers) { DayItemRow(model: model, book: book, item: $0) }
        ListRowButton(title: "Go Through Them", systemImage: "rectangle.stack", accent: true) { model.go(to: .inbox) }
        ListRowButton(title: "All to Backlog", systemImage: Move.backlog.symbol) { Task { await model.allToBacklog(leftovers) } }
      } header: {
        Text("From earlier · \(leftovers.count)")
      } footer: {
        #if os(iOS)
          Text("Swipe right to finish one or bring it into today, left to put it off or drop it. Hold it for more.")
        #endif
      }
    }
    Section(screen.asking ? "Which \(matter(plan.places))?" : withCount("Today", plan.items.count(where: \.isOpen))) {
      if screen.asking {
        PickList(model: model, plan: plan, picks: model.picks)
        ForEach(plan.items.filter { $0.task == nil }) { DayItemRow(model: model, book: book, item: $0) }
      } else if plan.items.isEmpty {
        Text("Nothing planned yet.").foregroundStyle(.secondary)
      } else {
        let three = Set(plan.split ? plan.three.map(\.id) : [])
        ForEach(ListedRow.rows(plan.items, lineAt: plan.lineIndex)) { row in
          switch row {
          case .item(let item):
            DayItemRow(model: model, book: book, item: item, matters: item.task.map { three.contains($0.id) } ?? false)
          case .line: Text("If there's time").font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      AddToToday(model: model, book: book, plan: plan)
    }
    RoutinesToday(model: model, today: book.today, routines: book.routinesNotPlanned, title: "Routines due")
    Section {
      Button { model.phaseTapped(.doing) } label: {
        Text("Start the Day").frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent).tint(Palette.accent)
      .foregroundStyle(Palette.accentText)
      .listRowSeparator(.hidden)
      .listRowBackground(Color.clear)
      .listRowInsets(EdgeInsets())
    }
  }
}

/// Wrap up: what got done today first, then what didn't, which the morning asks about unless it's moved now.
struct WrapUpPhase: View {
  let model: MainModel
  let book: Book
  let plan: Book.TodayPlan

  var body: some View {
    if !plan.items.contains(where: \.isOpen), model.contextFilter == nil {
      let tasks = plan.done.count
      let routines = book.routinesToday.count { $0.days.contains(book.today) }
      let done = [
        tasks == 0 ? nil : tasks == 1 ? "1 task" : "\(tasks) tasks",
        routines == 0 ? nil : routines == 1 ? "1 routine" : "\(routines) routines",
      ].compactMap { $0 }.joined(separator: " and ")
      Section {
        VStack(alignment: .leading, spacing: 2) {
          Text("That's \(book.today.formatted(.dateTime.weekday(.wide))).").font(.title3.bold())
          Text(done.isEmpty ? "Nothing left to decide." : "\(done) done.").foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
      }
    }
    if !plan.done.isEmpty {
      Section("Done today · \(plan.done.count)") {
        ForEach(plan.done) { TaskRow(model: model, book: book, task: $0, stateInHeader: true) }
      }
    }
    if !plan.planned.isEmpty {
      Section("Unfinished · \(plan.planned.count)") {
        ForEach(plan.planned) { TaskRow(model: model, book: book, task: $0) }
        ListRowButton(title: "All to Tomorrow", systemImage: Move.tomorrow.symbol) { Task { await model.allToTomorrow(plan.planned) } }
        ListRowButton(title: "All to Backlog", systemImage: Move.backlog.symbol) { Task { await model.allToBacklog(plan.planned) } }
      }
    }
    RoutinesToday(model: model, today: book.today, routines: book.routinesToday, title: "Routines today")
    DoneLog(model: model, book: book)
  }
}

extension TodayView {
  @ViewBuilder private var pickFrom: some View {
    Button("Inbox") { model.go(to: .inbox) }.buttonStyle(.textLink)
    Text("or").foregroundStyle(.secondary)
    Button("Later") { model.go(to: .later) }.buttonStyle(.textLink)
  }
}

private func counted(_ n: Int) -> String { ["", "one", "two", "three"][min(n, 3)] }
/// A list's title with how many it has, once it has any.
private func withCount(_ title: String, _ count: Int) -> String { count == 0 ? title : "\(title) · \(count)" }
private func matter(_ n: Int) -> String { "\(counted(n)) \(n == 1 ? "matters" : "matter")" }

/// Items listed as one reorderable run with the line of a fold among them: Today's before what comes after the three, a
/// project's after its next action.
enum ListedRow: Identifiable {
  case item(DayItem)
  case line

  /// Nil for the line.
  var id: DayItem.ID? {
    if case .item(let item) = self { item.id } else { nil }
  }

  /// The line goes before the item at `lineAt`.
  static func rows(_ items: [DayItem], lineAt: Int?) -> [ListedRow] {
    items.enumerated().flatMap { i, item in lineAt == i ? [.line, .item(item)] : [.item(item)] }
  }
}

struct FoldToggle: View {
  let model: MainModel
  let screen: MainModel.TodayScreen

  var body: some View {
    FoldRow(title: "If there's time · \(screen.underTheLine)", isOpen: !screen.folded) { model.foldButtonTapped() }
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
        HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
          Image(systemName: at.map { "\($0 + 1).circle.fill" } ?? "circle.dotted")
            .font(.system(size: SignifierBadge.size * 0.9)).contentTransition(.symbolEffect(.replace))
            .foregroundStyle(at == nil ? Color.secondary : Palette.star)
            .frame(width: SignifierBadge.size)
          Text(task.title)
          Spacer()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .animation(Motion.mark, value: at)
      .sensoryFeedback(.selection, trigger: at)
    }
    ListRowButton(title: "Skip Picking", systemImage: "forward") { model.skipPickingTapped() }
  }
}

/// Today's first task as a card that helps finish it: its checkbox marks it done, Start runs ten minutes, Too Big asks
/// for the first step, Put Off asks when instead. Put off a week or more, it asks what's in the way first.
struct NowCardView: View {
  @Bindable var model: MainModel
  let book: Book
  let screen: MainModel.TodayScreen
  let task: Todo
  let position: String
  var fromLater = false
  /// One of the day's three, which carries the journal's priority star as its row would.
  var matters = false
  /// The timer whose time is up.
  @State private var ended: MainModel.NowTimer?
  /// Counts the timers that ran out while the card was up.
  @State private var rung = 0

  var body: some View {
    let today = book.today
    let shown = model.marked(task)
    let running = model.timer?.id == task.id ? model.timer : nil
    let ended = running != nil && ended == running
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: SignifierBadge.gap) {
        // Done is the card's main action: the rows' checkbox, in the accent color so it outranks Start.
        if running == nil, !fromLater {
          let sign = Signifier(shown, today: today).kind
          if sign.isCheckbox {
            SignButton(kind: sign) { await model.checkboxTapped(task) }
          } else {
            SignifierBadge(kind: sign).accessibilityHidden(true)
          }
        }
        (matters ? Text.starred(task.title) : Text(task.title))
          .strikethrough(!shown.placement.isOpen)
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
          Button("Done", systemImage: "checkmark") { Task { await model.decide(task, .done(today)) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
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
    .rowActions(
      // Its first step is being typed, so nothing swipes away from under the keyboard.
      model.nowMode(for: task) == .tooBig ? RowActions(leading: []) : screen.nowActions(task, today: today),
      onSign: .move(.done), perform: { await model.perform($0, on: task) }
    ) {
      if running == nil, !fromLater {
        Button("Put Off…", systemImage: "clock.arrow.circlepath") { model.putOffButtonTapped(task) }
      }
      Divider()
      Button("Details…", systemImage: "info.circle") { model.taskTapped(task) }
    }
    .allowsHitTesting(!model.isMarked(task))
    .animation(Motion.card, value: model.nowMode(for: task))
    .animation(Motion.card, value: running)
    .animation(Motion.card, value: ended)
    .task(id: running) {
      guard let running else { return }
      let left = running.endsAt.timeIntervalSinceNow
      if left > 0 {
        guard (try? await Task.sleep(for: .seconds(left))) != nil else { return }
        rung += 1
      }
      self.ended = running
    }
    .sensoryFeedback(.success, trigger: rung)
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
          Button("Put Off…", systemImage: "clock.arrow.circlepath") { model.putOffButtonTapped(task) }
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
        Button("Done") { Task { await model.decide(task, .done(today)) } }
      }
      Text("What's the first thing you'd physically do?").font(.headline)
      TextField("First step", text: $model.firstStepText)
        .textFieldStyle(.roundedBorder)
        .onSubmit { Task { await model.saveStepButtonTapped(task) } }
      Text("It goes first in the task's notes.").font(.callout).foregroundStyle(.secondary)
      ChoiceRow {
        Button("Back") { model.setNowMode(.quick, for: task) }
        Button("Save Step") { Task { await model.saveStepButtonTapped(task) } }.buttonStyle(.borderedProminent).tint(Palette.accent)
      }
    case .putOff:
      Text("When will you do it?").font(.headline)
      ChoiceRow {
        laterToday
        Button("Tomorrow", systemImage: Move.tomorrow.symbol) { Task { await model.decide(task, .scheduled(today.adding(days: 1))) } }
        DayPickerButton(title: "Pick Day", today: today) { day in Task { await model.decide(task, .scheduled(day)) } }
        Button("Backlog", systemImage: Move.backlog.symbol) { Task { await model.decide(task, .backlog) } }
        Button("Waiting…", systemImage: Move.waiting(days: 0).symbol) { model.setNowMode(.wait, for: task) }
      }
      back
    case .stuck:
      Text("Put off \(task.daysPutOff(today: today)) days. What's in the way?").font(.headline)
      ChoiceRow {
        Button("Too Big") { model.setNowMode(.tooBig, for: task) }
        DayPickerButton(title: "Wrong Day", today: today) { day in Task { await model.decide(task, .scheduled(day)) } }
        Button("Drop", role: .destructive) { Task { await model.decide(task, .canceled) } }
        laterToday
      }
      back
    case .wait:
      Text("Check back when?").font(.headline)
      ChoiceRow {
        CheckBackButtons(today: today, current: task.placement.waitingDay) { day in
          Task { await model.decide(task, .waiting(day)) }
        }
      }
      back
    }
  }

  @ViewBuilder private var laterToday: some View {
    if screen.laterAt != nil {
      Button("Later Today") { Task { await model.laterTodayButtonTapped() } }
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
      FoldRow(title: "Earlier days", isOpen: model.doneLogShown > 0) { model.showEarlierDaysTapped() }
      ForEach(days.prefix(model.doneLogShown), id: \.date) { day in
        Section("\(day.date.past(today: book.today)) · \(day.tasks.count + day.routines.count)") {
          ForEach(day.tasks) { TaskRow(model: model, book: book, task: $0, stateInHeader: true) }
          ForEach(day.routines) { RoutineDoneRow(model: model, routine: $0, date: day.date) }
        }
      }
      if model.doneLogShown > 0, days.count > model.doneLogShown {
        ListRowButton(title: "Show More Days", systemImage: "chevron.down") { withAnimation(Motion.fold) { model.showMoreDaysTapped() } }
      }
    }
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
          if queue.pile.count > 1 {
            Button("All \(queue.pile.count) to Backlog") { Task { await model.allToBacklog(queue.pile) } }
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
          ForEach(inbox.missed) { DayItemRow(model: model, book: book, item: $0) }
          ForEach(inbox.stalled) { ProjectSection(model: model, book: book, entry: TaskBook.ProjectSteps(project: $0, steps: [])) }
        }
        .scrollContentBackground(.hidden)
        .overlay {
          if queue.current == .empty {
            ContentUnavailableView(
              "All clear", systemImage: "tray",
              description: Text(
                model.contextFilter.map { "Nothing for @\($0) to sort." }
                  ?? (queue.sorted > 0 ? "\(queue.sorted) sorted." : "Anything you capture lands here.")))
          }
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            switch queue.current {
            case .task(let task): SortCard(model: model, book: book, task: task).id(task.id).transition(.nextCard)
            case .routine(let routine, let day):
              RoutineCard(model: model, routine: routine, day: day, today: book.today, progress: queue.progress)
                .id(queue.cardID).transition(.nextCard)
            case .project(let project):
              ProjectCard(model: model, project: project, progress: queue.progress).id(project.id).transition(.nextCard)
            case .allSkipped(let count):
              HStack {
                Text("\(count) skipped, still here")
                Button("Go Through Again") { model.goThroughAgainTapped() }
              }
            case .empty: EmptyView()
            }
          }
          .frame(maxWidth: 560)
          .padding()
          .frame(maxWidth: .infinity)
          .animation(Motion.card, value: queue.cardID)
          .animation(Motion.card, value: queue.mode)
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
        Text("Skipped \(task.skips) times. What's in the way?").font(.headline)
        ChoiceRow {
          Button("Too Big") { model.sortQueue.mode = .firstStep }
          DayPickerButton(title: "Wrong Day", today: today) { day in move(.scheduled(day)) }
          Button("Backlog") { move(.backlog) }
          Button("Drop", role: .destructive) { move(.canceled) }
        }
        Button("Show All Options") { model.sortQueue.showAllOptions = true }.buttonStyle(.textLink)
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
            Button("Skip", systemImage: "forward") { Task { await model.cardSkipped(task) } }.buttonStyle(.textLink)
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
          Button("Skip", systemImage: "forward") { Task { await model.cardSkipped(task) } }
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
        Button("Drop", role: .destructive) { move(.canceled) }
      }
    case .firstStep:
      ChoiceRow {
        Text("Under two minutes? Do it now.").foregroundStyle(.secondary)
        Button("Done") { move(.done(today)) }
      }
      Text("Step 2 of 3: What's the first thing you'd physically do?").font(.headline)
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
        Button("Waiting…") { model.sortQueue.mode = .wait }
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
    DayPickerButton(title: picked?.label(today: today) ?? "Pick Day", today: today, selected: day, marked: picked != nil) {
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

/// A routine planned for a day gone by and not done since: when now, or not at all.
struct RoutineCard: View {
  let model: MainModel
  let routine: Routine
  let day: LocalDate
  let today: LocalDate
  let progress: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(progress)
        Spacer()
        Text("Routine")
      }
      .font(.caption).foregroundStyle(.secondary)
      Text("Planned for \(day.ago(today: today)), didn't happen. When now?").font(.headline)
      Text(routine.name).font(.title2.bold())
      if let notes = routine.notes[day] { Text(notes).foregroundStyle(.secondary) }
      Text(routine.standing(today: today, on: day).rest).font(.callout).foregroundStyle(.secondary)
      FlowLayout(spacing: 8) {
        Button("Today", systemImage: Move.today.symbol) { perform(.doToday) }
        Button("Tomorrow", systemImage: Move.tomorrow.symbol) { perform(.moveToTomorrow) }
        DayPickerButton(title: "Pick Day", today: today) { picked in
          Task { await model.plan(routine, on: picked, from: day) }
        }
        Button(RoutineAction.unplan.title, systemImage: RoutineAction.unplan.symbol) { perform(.unplan) }
        Button("Done", systemImage: Move.done.symbol) { perform(.done) }
        Button("Skip", systemImage: "forward") { model.routineSkipped(routine, on: day) }
      }
      .buttonStyle(.bordered)
    }
    .padding(16)
    .background(Color.rowBackground, in: RoundedRectangle(cornerRadius: 12))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
    .tint(Palette.text)
    .allowsHitTesting(!model.isMarked(routine))
  }

  private func perform(_ action: RoutineAction) {
    Task { await model.perform(action, on: routine, listedOn: day) }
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
      AddHere(prompt: "What's the next action?", label: "Add Next Action") { await model.add($0, to: .backlog, project: project.id) }
      ChoiceRow {
        Button("Finish Project") { Task { await model.closeProject(project) } }
        Spacer()
        Button("Skip") { model.projectSkipped(project) }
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
      .placeSegments()
      switch model.grouping {
      case .project: ProjectsView(model: model, book: book)
      case .backlog: BacklogView(model: model, book: book)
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
    case .backlog: "Backlog"
    case .routines: "Routines"
    }
  }
}

/// The coming week as a strip of counts, then only the days with a task or a routine planned, then later months folded to a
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
    let shown = week.filter { !$0.items.isEmpty || $0.date == selected }
    ScrollViewReader { proxy in
      WeekStrip(days: week, today: book.today, selected: $selected)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
      List {
        if shown.isEmpty, months.isEmpty {
          Text("Nothing planned this week. Tap a day to add to it.").foregroundStyle(.secondary)
        }
        ForEach(shown) { day in
          DaySection(model: model, book: book, day: day) {
            AddHere(prompt: "Add to \(day.date.label(today: book.today))") { await model.add($0, to: .scheduled(day.date)) }
          }
        }
        if !months.isEmpty {
          Section("After that") {
            ForEach(months) { month in
              let open = openMonths.contains(month.id)
              FoldRow(title: "\(month.title) · \(month.items.count)", isOpen: open) {
                if open { openMonths.remove(month.id) } else { openMonths.insert(month.id) }
              }
              if open {
                ForEach(month.items) { DayItemRow(model: model, book: book, item: $0) }
              }
            }
          }
        }
      }
      .onChange(of: selected) {
        guard let selected else { return }
        // To the middle: a list scrolls to a section's first row, so at the top the day's own header would be cut off.
        withAnimation(Motion.list) { proxy.scrollTo(selected, anchor: .center) }
      }
    }
  }
}

/// What's planned in one month past the coming week.
struct MonthGroup: Identifiable {
  let id: String
  let title: String
  var items: [DayItem]

  static func groups(_ days: [Book.Later.Day], today: LocalDate) -> [MonthGroup] {
    var groups: [MonthGroup] = []
    for day in days {
      let id = "\(day.date.year)-\(day.date.month)"
      if groups.last?.id == id {
        groups[groups.count - 1].items += day.items
      } else {
        let format: Date.FormatStyle = day.date.year == today.year ? .dateTime.month(.wide) : .dateTime.month(.wide).year()
        groups.append(MonthGroup(id: id, title: day.date.formatted(format), items: day.items))
      }
    }
    return groups
  }
}

/// Seven days, each a weekday and how many tasks and routines are planned on it; a dot for none. Tapping one goes to it.
struct WeekStrip: View {
  let days: [Book.Later.Day]
  let today: LocalDate
  @Binding var selected: LocalDate?

  var body: some View {
    HStack(spacing: 4) {
      ForEach(days) { day in
        let on = selected == day.date
        DayCell(
          day: day.date, value: day.items.isEmpty ? "·" : "\(day.items.count)", quiet: day.items.isEmpty, outlined: on
        ) { selected = day.date }
        .accessibilityLabel("\(day.date.label(today: today)), \(day.items.count) planned")
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }
}

/// One day of a strip of days: its weekday over a number.
struct DayCell: View {
  let day: LocalDate
  let value: String
  var quiet = false
  var filled = false
  var outlined = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      VStack(spacing: 2) {
        Text(day.formatted(.dateTime.weekday(.abbreviated))).font(.caption2)
          .foregroundStyle(filled ? AnyShapeStyle(Palette.accentText) : AnyShapeStyle(.secondary))
        Text(value).font(.headline).monospacedDigit().contentTransition(.numericText())
          .foregroundStyle(filled ? Palette.accentText : quiet ? Color.secondary : Color.primary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 6)
      .background(filled ? Palette.accent : Color.rowBackground, in: RoundedRectangle(cornerRadius: 8))
      .overlay {
        RoundedRectangle(cornerRadius: 8)
          .strokeBorder(outlined ? AnyShapeStyle(Palette.text) : AnyShapeStyle(.separator), lineWidth: outlined ? 1.5 : 1)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .animation(Motion.mark, value: filled)
    .animation(Motion.mark, value: outlined)
  }
}

/// The backlog, the oldest first so the longest-sitting tasks come up, and what's waiting.
struct BacklogView: View {
  let model: MainModel
  let book: Book

  var body: some View {
    let later = book.later(in: model.contextFilter)
    let oldest = later.backlog.sorted { $0.createdAt < $1.createdAt }
    List {
      TaskSection(
        model: model, book: book, tasks: oldest, empty: "Nothing in the Backlog.",
        meta: { $0.added(today: book.today, calendar: model.calendar) }, stateInHeader: true
      ) {
        Text(withCount("Backlog, oldest first", oldest.count))
      } footer: {
        AddHere(prompt: "Add to Backlog") { await model.add($0, to: .backlog) }
      }
      TaskSection(
        model: model, book: book, tasks: later.waiting, empty: "Not waiting on anyone."
      ) {
        Text(withCount("Waiting", later.waiting.count))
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

/// Later's days side by side, then the backlog and what's waiting. Tasks are dragged between columns, and planned
/// routines between days.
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
            let items = day == book.today ? screen.shown : later.days.first { $0.date == day }?.items ?? []
            column(day.label(today: book.today), items: items, to: .scheduled(day)) {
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
        column("Backlog", items: later.backlog.map(DayItem.task), empty: "Nothing in the Backlog.", to: .backlog) {
          AddHere(prompt: "Add to Backlog") { await model.add($0, to: .backlog) }
        }
        column("Waiting", items: later.waiting.map(DayItem.task), empty: "Not waiting on anyone.", to: nil) { AddWaiting(model: model, today: book.today) }
      }
      .frame(width: 280)
      .padding(8)
    }
  }

  private func column<Footer: View>(
    _ title: String, items: [DayItem], empty: String = "Nothing planned", to placement: Placement?, @ViewBuilder footer: () -> Footer
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(withCount(title, items.count)).font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(items) { item in
            DayItemRow(model: model, book: book, item: item, stateInHeader: true)
              .draggable(item.id.description)
              .dropDestination(for: String.self) { ids, _ in drop(ids, onto: item, in: placement) }
          }
          if items.isEmpty { Text(empty).font(.callout).foregroundStyle(.tertiary) }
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

  /// Moves what's dropped to the column, before `anchor` when it's dropped on a row. A task dropped on Waiting opens
  /// its sheet, which asks when to check back. A routine only goes on days.
  private func drop(_ ids: [String], onto anchor: DayItem?, in placement: Placement?) -> Bool {
    guard let id = ids.first else { return false }
    let planned = book.routines.lazy.flatMap { routine in routine.plannedDays.map { (routine, $0) } }
    if let (routine, day) = planned.first(where: { DayItem.ID.routine($0.id, on: $1).description == id }) {
      guard let to = placement?.scheduledDay else { return false }
      Task {
        await model.plan(routine, on: to, from: day)
        if let anchor { await model.reorder(.routine(routine.id, on: to), .before, anchor.id) }
      }
      return true
    }
    guard let task = book.tasks.first(where: { $0.id.rawValue == id }) else { return false }
    guard let placement else {
      model.taskTapped(task)
      if case .taskDetail(let detail) = model.destination { detail.holding = true }
      return true
    }
    Task {
      if task.placement != placement { await model.move(task, to: placement) }
      if let anchor { await model.reorder(.task(task.id), .before, anchor.id) }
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
        Section {
          AddHere(prompt: "New project", label: "New Project") { name in
            await model.startProject(name)
            return true
          }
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
    let steps = model.contextFilter.map { c in entry.steps.filter { $0.context == c } } ?? entry.steps
    // Narrowed to a context, every step in it shows.
    let folds = model.contextFilter == nil && steps.count > 1
    let rows: [ListedRow] =
      steps.prefix(1).map { .item(.task($0)) } + (folds ? [.line] : [])
      + (folds && !unfolded ? [] : steps.dropFirst().map { .item(.task($0)) })
    Section {
      ForEach(rows) { row in
        switch row {
        case .item(let item):
          if let task = item.task {
            TaskRow(model: model, book: book, task: task, meta: task.whenLabel(today: book.today), inProject: true)
          }
        case .line:
          FoldRow(title: "\(steps.count - 1) later \(steps.count == 2 ? "step" : "steps")", isOpen: unfolded) { unfolded.toggle() }
            .moveDisabled(true)
        }
      }
      .onMove(perform: model.rowsMove ? { from, to in
        guard let from = from.first else { return }
        // The line isn't a step, so what's under it counts one less.
        let step = { (row: Int) in folds && row > 1 ? row - 1 : row }
        Task { await model.reorder(in: steps.map(DayItem.task), from: step(from), to: step(to)) }
      } : nil)
      if entry.steps.isEmpty {
        AddHere(prompt: "What's the next action?", label: "Add Next Action") { await add($0) }
        ListRowButton(title: "Finish Project", systemImage: Move.done.symbol) { Task { await model.closeProject(entry.project) } }
      } else if model.contextFilter == nil, unfolded || !folds {
        AddHere(prompt: "Add a step", label: "Add Step") { await add($0) }
      }
    } header: {
      HStack {
        Text(entry.project.name)
        if entry.steps.isEmpty { Badge(text: "No next action", warn: true) }
      }
    }
  }

  private func add(_ title: String) async -> Bool {
    await model.add(title, to: .backlog, project: entry.project.id)
  }
}
