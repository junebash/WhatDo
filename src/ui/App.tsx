import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { Effect } from "effect"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import { createMemo, createSignal, For, type JSX, Match, Show, Switch } from "solid-js"
import type { Context } from "../core/Context.ts"
import * as LocalDate from "../core/LocalDate.ts"
import * as Task from "../core/Task.ts"
import * as TaskBook from "../core/TaskBook.ts"
import { AddHere, AddWaiting, CaptureBar } from "./AddTask.tsx"
import {
  bookAtom,
  contextFilterAtom,
  decisionAtom,
  noticeAtom,
  planAtom,
  putFirst,
  putUpNow,
  signedOutAtom,
  todayAtom
} from "./atoms.ts"
import { Board, useRoomForBoard } from "./Board.tsx"
import { RoutineDoneRow, RoutineSheet, RoutinesDue, RoutinesToday, RoutinesView } from "./Routines.tsx"
import { ConnectedApps, ConnectedAppsItem } from "./ConnectedApps.tsx"
import { sortViewAtom } from "./device.ts"
import { Menu } from "./Menu.tsx"
import { fromLater, NowCard, NowStrip, useNowTimer } from "./Now.tsx"
import { ProjectsView } from "./Projects.tsx"
import { SortQueue, WelcomeBack } from "./SortQueue.tsx"
import { TaskList } from "./TaskList.tsx"
import { EachTask, TaskRow, whenLabel } from "./TaskRow.tsx"
import { TaskSheet } from "./TaskSheet.tsx"
import { useTodayLine } from "./TodayLine.tsx"

/**
 * The day in three places: decide what happens to what's waiting, do today's tasks, look at what comes after. And
 * Routines, for what's done now and then: when it was done last, and when it's due again.
 */
const places = { sort: "Inbox", today: "Today", later: "Later", routines: "Routines" } as const
type Place = keyof typeof places

/** Later lists the same tasks under the day they're on, or under the project they belong to. */
type Grouping = "day" | "project"

export function App() {
  const result = useAtomValue(() => bookAtom)
  const today = useAtomValue(() => todayAtom)
  const plan = useAtomValue(() => planAtom)
  const [place, setPlace] = createSignal<Place>("today")
  const [grouping, setGrouping] = createSignal<Grouping>("day")
  // Later's days side by side, when the window has room. Today and the Inbox stay one column whatever the width.
  const room = useRoomForBoard()
  const board = () => place() === "later" && grouping() === "day" && room()
  let main!: HTMLElement

  const go = (to: Place) => {
    // What had the focus in the place being left goes away with it, so the new place takes the focus over.
    const within = main.contains(document.activeElement)
    setPlace(to)
    window.scrollTo(0, 0)
    if (within) main.focus({ preventScroll: true })
  }

  const toSort = createMemo(() => [...plan().leftovers, ...plan().checkBack, ...plan().inbox])
  const stalled = createMemo(() =>
    plan().projects.filter((entry) => entry.steps.length === 0).map((entry) => entry.project)
  )
  const waiting = (place: Place) => (place === "sort" ? toSort().length + stalled().length : 0)
  // A context narrows every place, the Inbox included. Its tab still counts everything that wants a decision.
  const filter = useAtomValue(() => contextFilterAtom)

  const book = () => {
    const r = result()
    return AsyncResult.isSuccess(r) ? r.value : undefined
  }

  return (
    <div class="app" classList={{ wide: board() }}>
      <header class="header">
        <h1>{places[place()]}</h1>
        <Show when={place() === "today"}>
          <span class="date">{LocalDate.display(today(), { weekday: "short", month: "short", day: "numeric" })}</span>
        </Show>
        <span class="header-tools">
          <ContextFilter />
          <Menu class="icon" label="More" button="⋯">
            {(close) => (
              <>
                <SortAsList />
                <ConnectedAppsItem closeMenu={close} />
              </>
            )}
          </Menu>
        </span>
      </header>
      <SignedOut />
      <Notice />
      <main ref={main} tabindex="-1">
        <Show
          when={book()}
          fallback={
            <Show when={AsyncResult.isFailure(result())} fallback={<p class="empty">Loading…</p>}>
              <p class="empty">Couldn't open your tasks. Reload to try again.</p>
            </Show>
          }
        >
          {(book) => (
            <Switch>
              <Match when={place() === "sort"}>
                {/* Afresh for each context, so its round counts only what's in it. A project with no next action
                    has no context to be in. */}
                <For each={[filter()]}>
                  {(context) => (
                    <SortQueue
                      tasks={inContext(toSort(), context)}
                      projects={context === undefined ? stalled() : []}
                      today={today()}
                    />
                  )}
                </For>
              </Match>
              <Match when={place() === "today"}>
                <TodayView book={book()} today={today()} go={go} />
              </Match>
              <Match when={place() === "later"}>
                <LaterView
                  book={book()}
                  today={today()}
                  grouping={grouping()}
                  onGroup={setGrouping}
                  board={board()}
                  stalled={stalled().length}
                />
              </Match>
              <Match when={place() === "routines"}>
                <RoutinesView today={today()} />
              </Match>
            </Switch>
          )}
        </Show>
      </main>
      <TaskSheet today={today()} />
      <RoutineSheet today={today()} />
      <ConnectedApps />
      <CaptureBar today={today()}>
        <Show when={place() !== "today"}>
          <NowStrip onOpen={() => go("today")} />
        </Show>
        <nav class="places" aria-label="Places">
          <For each={Object.keys(places) as Array<Place>}>
            {(id) => (
              <Tab current={place() === id} onSelect={() => go(id)} waiting={waiting(id)}>
                {places[id]}
              </Tab>
            )}
          </For>
        </nav>
      </CaptureBar>
    </div>
  )
}

function Tab(props: {
  readonly current: boolean
  readonly onSelect: () => void
  /** How many things behind this tab want a decision. */
  readonly waiting?: number
  readonly children: JSX.Element
}) {
  return (
    <button class="tab" aria-current={props.current ? "page" : undefined} onClick={props.onSelect}>
      {props.children}
      <Show when={props.waiting}>
        <span class="count">{props.waiting}</span>
      </Show>
    </button>
  )
}

function SignedOut() {
  const signedOut = useAtomValue(() => signedOutAtom)
  return (
    <Show when={AsyncResult.getOrElse(signedOut(), () => false)}>
      <div class="notice" role="alert">
        <span>Signed out, so changes stay on this device.</span>
        <a class="chip" href="/oauth2/start?rd=%2F">Sign in</a>
      </div>
    </Show>
  )
}

function Notice() {
  const [notice, setNotice] = useAtom(() => noticeAtom)
  return (
    <Show when={notice()}>
      <div class="notice" role="alert">
        <span>{notice()}</span>
        <button class="chip" onClick={() => setNotice(undefined)}>Dismiss</button>
      </div>
    </Show>
  )
}

/**
 * Narrows every place to one context. With none chosen it's a chip that opens the choices; with one chosen, the
 * chip names it and takes it off again. Only shown once some open task has a context.
 */
function ContextFilter() {
  const plan = useAtomValue(() => planAtom)
  const [filter, setFilter] = useAtom(() => contextFilterAtom)
  let chips!: HTMLSpanElement

  // Choosing and clearing each swap one chip for the other, which takes over the focus the first one had.
  const narrowTo = (context: Context | undefined) => {
    const follows = chips.contains(document.activeElement)
    setFilter(context)
    if (follows) chips.querySelector("button")?.focus()
  }

  return (
    <Show when={plan().activeContexts.length > 0}>
      <span ref={chips}>
        <Show
          when={filter()}
          fallback={
            <Menu class="chip sm" label="Show one context" button="@ All">
              {(close) => (
                <For each={plan().activeContexts}>
                  {(context) => (
                    <button
                      class="menu-item"
                      onClick={() => {
                        close()
                        narrowTo(context)
                      }}
                    >
                      @{context}
                    </button>
                  )}
                </For>
              )}
            </Menu>
          }
        >
          {(context) => (
            <button
              class="chip sm"
              aria-pressed="true"
              aria-label={`Showing only @${context()}. Show all.`}
              onClick={() => narrowTo(undefined)}
            >
              @{context()} ×
            </button>
          )}
        </Show>
      </span>
    </Show>
  )
}

/** Whether the Inbox lists everything at once instead of going one card at a time. Each device remembers its own. */
function SortAsList() {
  const [view, setView] = useAtom(() => sortViewAtom)
  return (
    <button
      class="menu-item"
      aria-pressed={view() === "list"}
      onClick={() => setView(view() === "list" ? "cards" : "list")}
    >
      Inbox as a list
    </button>
  )
}

interface ViewProps {
  readonly book: TaskBook.TaskBook
  readonly today: LocalDate.LocalDate
}

const inContext = (tasks: ReadonlyArray<Task.Task>, context: Context | undefined) =>
  context === undefined ? tasks : tasks.filter((task) => task.context === context)

const counted = ["", "one", "two", "three"]
const matter = (count: number) => `${counted[count]} ${count === 1 ? "matters" : "matter"}`

function TodayView(props: ViewProps & { readonly go: (place: Place) => void }) {
  const plan = useAtomValue(() => planAtom)
  const filter = useAtomValue(() => contextFilterAtom)
  const put = useAtomSet(() => putFirst)
  const offer = useAtomSet(() => decisionAtom)
  const planned = createMemo(() => inContext(TaskBook.scheduledOn(props.book, props.today), filter()))
  const finished = createMemo(() => TaskBook.doneOn(props.book, props.today))
  const routinesDone = createMemo(() => TaskBook.routinesDoneOn(props.book, props.today))
  const routines = createMemo(() => TaskBook.routinesOnToday(props.book, props.today))
  const { line, setLine, places, split, folded, shown, lineAt, toggle, landing, reveal } = useTodayLine(
    planned,
    finished
  )
  const [picking, setPicking] = createSignal(false)
  const timer = useNowTimer()
  const swap = useAtomSet(() => putUpNow)
  const [restShown, setRestShown] = createSignal(false)
  let card: HTMLElement | undefined

  const asking = () => split() && places() > 0 && !line().answered && timer.task() === undefined
  // The first of the day's three. Once all three are done, Today is back to a list.
  const now = () => (split() && places() === 0 ? undefined : planned()[0])
  const later = createMemo(() => {
    const context = filter()
    return context === undefined || planned().length > 0 ? undefined : fromLater(props.book, props.today, context)
  })
  // While its timer runs, the rest of Today folds away under the card.
  const rest = createMemo(() => planned().filter((task) => task.id !== timer.task()?.id))
  // After the third of the three, so it stays among them; with fewer tasks, last.
  const laterAt = () => (planned().length < 2 ? undefined : Math.min(Math.max(places(), 2), planned().length) - 1)
  const listed = createMemo(() => shown().slice(1))

  const picked = (picks: ReadonlyArray<Task.Task>) => {
    setPicking(false)
    setLine({ answered: true, folded: true })
    // Taking the picks back asks again.
    put({ picks, list: planned(), onUndo: () => setLine({ answered: false, folded: false }) })
  }
  const notNow = () => {
    setLine({ answered: true })
    offer({ text: "Asks again tomorrow.", undo: Effect.sync(() => setLine({ answered: false })) })
  }

  return (
    <>
      <WelcomeBack tasks={plan().leftovers} onGoThrough={() => props.go("sort")} />

      <section aria-label="Today">
        <Show
          when={picking() && asking()}
          fallback={
            <>
              <Show when={asking()}>
                <div class="prompt ask">
                  <p class="question">{planned().length} on Today. Which {matter(places())}?</p>
                  <p class="hint">
                    {places() === 3 ? "Three is a day you can finish." : "What's done today counts toward the three."}
                    {" "}The rest stay on Today, below them.
                  </p>
                  <div class="chips">
                    <button class="chip" onClick={() => setPicking(true)}>Pick {counted[places()]}</button>
                    <button class="chip" onClick={notNow}>Not now</button>
                  </div>
                </div>
              </Show>
              <Show when={split() && places() === 0 && planned().length > 0}>
                <p class="empty">Your three are done.</p>
              </Show>
              <Switch
                fallback={
                  <>
                    <TaskList tasks={shown()} today={props.today} lineAt={lineAt()} lineLabel={toggle()} />
                    <Show when={folded()}>{toggle()}</Show>
                  </>
                }
              >
                <Match when={timer.task()}>
                  {(running) => (
                    <>
                      <NowCard task={running()} today={props.today} timer={timer} position="" list={planned()} />
                      <Show when={rest().length > 0}>
                        <button class="link fold" aria-expanded={restShown()} onClick={() => setRestShown(!restShown())}>
                          {restShown() ? "Hide the rest of Today" : `Rest of Today · ${rest().length}`}
                        </button>
                        <Show when={restShown()}>
                          <TaskList tasks={rest()} today={props.today} />
                        </Show>
                      </Show>
                    </>
                  )}
                </Match>
                <Match when={now()}>
                  {(task) => (
                    <>
                      <NowCard
                        task={task()}
                        today={props.today}
                        timer={timer}
                        position={`1 of ${split() ? places() : planned().length}`}
                        list={planned()}
                        laterAt={laterAt()}
                        swappable={planned().length > 1}
                        ref={(el) => (card = el)}
                      />
                      <TaskList
                        tasks={listed()}
                        today={props.today}
                        lineAt={lineAt() === undefined ? undefined : lineAt()! - 1}
                        lineLabel={toggle()}
                        dropOn={{ target: () => card, onDrop: (task) => swap({ task, list: planned() }) }}
                      />
                      <Show when={folded()}>{toggle()}</Show>
                    </>
                  )}
                </Match>
                <Match when={later()}>
                  {(task) => (
                    <NowCard task={task()} today={props.today} timer={timer} position="From Later" list={[]} fromLater />
                  )}
                </Match>
              </Switch>
            </>
          }
        >
          <PickList tasks={planned()} count={places()} onPicked={picked} onCancel={() => setPicking(false)} />
        </Show>
        {/* Unless Now offers one of the context's tasks from Later, which says so itself. */}
        <Show when={planned().length === 0 && later() === undefined}>
          <p class="empty">
            {filter() !== undefined
              ? `Nothing for @${filter()} today.`
              : finished().length > 0
              ? "All done for today."
              : (
                <>
                  Nothing planned yet. Pick something from{" "}
                  <button class="link" onClick={() => props.go("sort")}>Inbox</button> or{" "}
                  <button class="link" onClick={() => props.go("later")}>Later</button>.
                </>
              )}
          </p>
        </Show>
        {/* Straight onto Today, skipping the Inbox. Narrowed to a context, what's added gets it, so it stays in view. */}
        <Show when={!(picking() && asking())}>
          <AddHere
            placeholder="Add to Today"
            placement={Task.scheduled(props.today)}
            context={filter()}
            before={landing}
            onAdded={() => {
              reveal()
              setRestShown(true)
            }}
          />
        </Show>
      </section>

      <RoutinesToday routines={routines()} today={props.today} />

      <RoutinesDue today={props.today} onOpen={() => props.go("routines")} />

      <Show when={finished().length + routinesDone().length > 0}>
        <section aria-labelledby="done-heading">
          <h2 id="done-heading" class="subtle">Done today <span class="n">{finished().length + routinesDone().length}</span></h2>
          <ul class="list">
            <EachTask tasks={finished()}>{(task) => <TaskRow task={task()} today={props.today} />}</EachTask>
            <For each={routinesDone()}>
              {(routine) => <RoutineDoneRow routine={routine} date={props.today} today={props.today} />}
            </For>
          </ul>
        </section>
      </Show>

      <DoneLog book={props.book} today={props.today} />
    </>
  )
}

/** Today's tasks, each one tap to pick or unpick. Picking the last of `count` hands over the picks, in order. */
function PickList(props: {
  readonly tasks: ReadonlyArray<Task.Task>
  readonly count: number
  readonly onPicked: (picks: ReadonlyArray<Task.Task>) => void
  readonly onCancel: () => void
}) {
  const [picks, setPicks] = createSignal<ReadonlyArray<Task.TaskId>>([])
  const pick = (id: Task.TaskId) => {
    const next = picks().includes(id) ? picks().filter((p) => p !== id) : [...picks(), id]
    if (next.length < props.count) return setPicks(next)
    props.onPicked(next.flatMap((p) => props.tasks.filter((task) => task.id === p)))
  }
  return (
    <>
      <div class="prompt ask">
        <div class="question-row">
          <p class="question">Tap the {counted[props.count]} that {props.count === 1 ? "matters" : "matter"}</p>
          <span class="steps" role="img" aria-label={`${picks().length} of ${props.count} picked`}>
            <For each={Array.from({ length: props.count }, (_, i) => i)}>
              {(i) => <i classList={{ on: i < picks().length }} />}
            </For>
          </span>
        </div>
        <div class="chips">
          <button class="chip" onClick={props.onCancel}>Cancel</button>
        </div>
      </div>
      <ul class="list">
        <EachTask tasks={props.tasks}>
          {(task) => {
            const at = () => picks().indexOf(task().id)
            return (
              <li class="task">
                <button class="pick-row" aria-pressed={at() >= 0} onClick={() => pick(task().id)}>
                  <span class="title">{task().title}</span>
                  <span class="chip" aria-hidden="true">{at() >= 0 ? at() + 1 : "Pick"}</span>
                </button>
              </li>
            )
          }}
        </EachTask>
      </ul>
    </>
  )
}

/** Days the done log adds each time it's asked for more. */
const doneLogPage = 7

/** Headings for days gone by: "Yesterday", the weekday within a week, else the date with its weekday. */
const pastDay = (date: LocalDate.LocalDate, today: LocalDate.LocalDate) => {
  const days = LocalDate.daysBetween(date, today)
  return days > 1 && days < 7 ? LocalDate.display(date, { weekday: "long" }) : LocalDate.label(date, today)
}

/** What got done on the days before today, latest first, folded away until asked for. */
function DoneLog(props: ViewProps) {
  const days = createMemo(() => TaskBook.doneBefore(props.book, props.today))
  // How many days with something done are shown; none while folded.
  const [shown, setShown] = createSignal(0)

  return (
    <Show when={days().length > 0}>
      <section aria-label="Done before today">
        <button
          class="link under"
          aria-expanded={shown() > 0}
          onClick={() => setShown(shown() > 0 ? 0 : doneLogPage)}
        >
          {shown() > 0 ? "Hide earlier days" : "Show earlier days"}
        </button>
        {/* By the day and not by its entry, which is new on every change: a day keeps its rows, and their focus. */}
        <For each={days().slice(0, shown()).map((day) => day.date)}>
          {(date) => {
            const tasks = () => days().find((day) => day.date === date)?.tasks ?? []
            const routines = () => days().find((day) => day.date === date)?.routines ?? []
            return (
              <>
                <h2 class="day-heading">{pastDay(date, props.today)} <span class="n">{tasks().length + routines().length}</span></h2>
                <ul class="list">
                  <EachTask tasks={tasks()}>{(task) => <TaskRow task={task()} today={props.today} />}</EachTask>
                  <For each={routines()}>
                    {(routine) => <RoutineDoneRow routine={routine} date={date} today={props.today} />}
                  </For>
                </ul>
              </>
            )
          }}
        </For>
        <Show when={shown() > 0 && days().length > shown()}>
          <button class="link under" onClick={() => setShown(shown() + doneLogPage)}>Show more days</button>
        </Show>
      </section>
    </Show>
  )
}

function LaterView(
  props: ViewProps & {
    readonly grouping: Grouping
    readonly onGroup: (grouping: Grouping) => void
    /** Lay the days out side by side. */
    readonly board: boolean
    /** How many projects have no next action. */
    readonly stalled: number
  }
) {
  return (
    <>
      <div class="seg" role="group" aria-label="List">
        <button aria-pressed={props.grouping === "day"} onClick={() => props.onGroup("day")}>By day</button>
        <button aria-pressed={props.grouping === "project"} onClick={() => props.onGroup("project")}>
          By project
          <Show when={props.stalled}>
            <span class="count">{props.stalled}</span>
          </Show>
        </button>
      </div>
      <Show when={props.grouping === "day"} fallback={<ProjectsView today={props.today} />}>
        <Show when={props.board} fallback={<ByDay book={props.book} today={props.today} />}>
          <Board book={props.book} today={props.today} />
        </Show>
      </Show>
    </>
  )
}

/** Days after today that Later's day list shows even when nothing is planned for them. */
const emptyDaysListed = 7

/** What's on a day after today, day by day, then what has no day yet, then what can't be done yet. */
function ByDay(props: ViewProps) {
  const filter = useAtomValue(() => contextFilterAtom)
  const days = createMemo(() => {
    const days = new Map<LocalDate.LocalDate, Array<Task.Task>>()
    for (const task of inContext(TaskBook.upcoming(props.book, props.today), filter())) {
      if (task.placement._tag !== "Scheduled") continue
      const day = days.get(task.placement.date) ?? []
      day.push(task)
      days.set(task.placement.date, day)
    }
    return days
  })
  // The coming week's days are listed even with nothing on them, so any of them can be added to; later days once
  // something is planned for them.
  const listed = createMemo(() => {
    const week = Array.from({ length: emptyDaysListed }, (_, i) => LocalDate.addDays(props.today, i + 1))
    return [...new Set([...week, ...days().keys()])].sort()
  })
  const backlog = createMemo(() => inContext(TaskBook.backlog(props.book), filter()))
  const waiting = createMemo(() => inContext(TaskBook.waiting(props.book, props.today), filter()))

  return (
    <>
      <section aria-label="Upcoming">
        {/* By the day and not by its list, which is new on every change: a day keeps its rows, and their focus. */}
        <For each={listed()}>
          {(day) => (
            <>
              <h2 class="day-heading">{LocalDate.label(day, props.today)} <span class="n">{days().get(day)?.length || ""}</span></h2>
              <TaskList tasks={days().get(day) ?? []} today={props.today} pull />
              <AddHere
                placeholder={`Add to ${LocalDate.label(day, props.today)}`}
                placement={Task.scheduled(day)}
                context={filter()}
              />
            </>
          )}
        </For>
      </section>
      {/* Always shown, even empty, so there's somewhere to add to them. */}
      <section aria-labelledby="backlog-heading">
        <h2 class="day-heading" id="backlog-heading">Backlog <span class="n">{backlog().length || ""}</span></h2>
        <TaskList tasks={backlog()} today={props.today} pull />
        <AddHere placeholder="Add to Backlog" placement={Task.backlog} context={filter()} />
      </section>
      <section aria-labelledby="waiting-heading">
        <h2 class="day-heading" id="waiting-heading">Waiting <span class="n">{waiting().length || ""}</span></h2>
        <TaskList tasks={waiting()} today={props.today} meta={(task) => whenLabel(task, props.today)} pull />
        <AddWaiting today={props.today} context={filter()} />
      </section>
    </>
  )
}
