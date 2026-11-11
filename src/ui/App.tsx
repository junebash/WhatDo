import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import { createMemo, createSignal, For, type JSX, Match, Show, Switch } from "solid-js"
import type { Context } from "../domain/Context.ts"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import * as TaskBook from "../domain/TaskBook.ts"
import { AddTask } from "./AddTask.tsx"
import { ConnectedApps } from "./ConnectedApps.tsx"
import { bookAtom, contextFilterAtom, moveTask, noticeAtom, planAtom, signedOutAtom, todayAtom } from "./atoms.ts"
import { ProcessView, ProjectsView } from "./PlanViews.tsx"
import { TaskList } from "./TaskList.tsx"
import { EachTask, TaskRow, whenLabel } from "./TaskRow.tsx"

/** Doing works through days; planning decides where tasks get done and what each project needs next. */
const views = {
  do: [["today", "Today"], ["upcoming", "Upcoming"], ["backlog", "Backlog"]],
  plan: [["process", "To process"], ["projects", "Projects"]]
} as const
type Mode = keyof typeof views
type View = (typeof views)[Mode][number][0]

export function App() {
  const result = useAtomValue(() => bookAtom)
  const today = useAtomValue(() => todayAtom)
  const plan = useAtomValue(() => planAtom)
  const [mode, setMode] = createSignal<Mode>("do")
  // Each mode comes back to the view it was left on.
  const [chosen, setChosen] = createSignal<Record<Mode, View>>({ do: "today", plan: "process" })
  const view = () => chosen()[mode()]

  const stalled = () => plan().projects.filter((entry) => entry.steps.length === 0).length
  const waiting = (view: View) =>
    view === "process" ? plan().toProcess.length : view === "projects" ? stalled() : 0

  const book = () => {
    const r = result()
    return AsyncResult.isSuccess(r) ? r.value : undefined
  }

  return (
    <div class="app">
      <header class="header">
        <div class="header-top">
          <h1>WhatDo</h1>
          <nav class="tabs mode" aria-label="Areas">
            <Tab current={mode() === "do"} onSelect={() => setMode("do")}>Do</Tab>
            <Tab
              current={mode() === "plan"}
              onSelect={() => setMode("plan")}
              waiting={plan().toProcess.length + stalled()}
            >
              Plan
            </Tab>
          </nav>
        </div>
        <p class="date">
          {new Date(`${today()}T12:00`).toLocaleDateString(undefined, {
            weekday: "long",
            month: "long",
            day: "numeric"
          })}
        </p>
        <nav class="tabs" aria-label="Views">
          <For each={views[mode()]}>
            {([id, label]) => (
              <Tab
                current={view() === id}
                onSelect={() => setChosen({ ...chosen(), [mode()]: id })}
                waiting={waiting(id)}
              >
                {label}
              </Tab>
            )}
          </For>
        </nav>
      </header>
      <SignedOut />
      <Notice />
      <main>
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
              <Match when={view() === "today"}>
                <TodayView book={book()} today={today()} />
              </Match>
              <Match when={view() === "upcoming"}>
                <UpcomingView book={book()} today={today()} />
              </Match>
              <Match when={view() === "backlog"}>
                <BacklogView book={book()} today={today()} />
              </Match>
              <Match when={view() === "process"}>
                <ProcessView today={today()} />
              </Match>
              <Match when={view() === "projects"}>
                <ProjectsView today={today()} />
              </Match>
            </Switch>
          )}
        </Show>
      </main>
      <ConnectedApps />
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

interface ViewProps {
  readonly book: TaskBook.TaskBook
  readonly today: LocalDate.LocalDate
}

/** Narrows the day views to one context. Only shown once some open task has a context. */
function ContextFilter() {
  const plan = useAtomValue(() => planAtom)
  const [filter, setFilter] = useAtom(() => contextFilterAtom)
  return (
    <Show when={plan().activeContexts.length > 0}>
      <div class="chips filters" role="group" aria-label="Context">
        <button class="chip sm" aria-pressed={filter() === undefined} onClick={() => setFilter(undefined)}>
          All
        </button>
        <For each={plan().activeContexts}>
          {(context) => (
            <button class="chip sm" aria-pressed={filter() === context} onClick={() => setFilter(context)}>
              @{context}
            </button>
          )}
        </For>
      </div>
    </Show>
  )
}

const inContext = (tasks: ReadonlyArray<Task.Task>, context: Context | undefined) =>
  context === undefined ? tasks : tasks.filter((task) => task.context === context)

function TodayView(props: ViewProps) {
  const move = useAtomSet(() => moveTask)
  const leftovers = createMemo(() => TaskBook.leftovers(props.book, props.today))
  const filter = useAtomValue(() => contextFilterAtom)
  const planned = createMemo(() => inContext(TaskBook.scheduledOn(props.book, props.today), filter()))
  const finished = createMemo(() => TaskBook.doneOn(props.book, props.today))

  return (
    <>
      <Show when={leftovers().length > 0}>
        <section class="review" aria-labelledby="review-heading">
          <div class="section-head">
            <h2 id="review-heading">From earlier</h2>
            <button
              class="chip"
              onClick={() => {
                for (const task of leftovers()) move({ id: task.id, to: Task.scheduled(props.today) })
              }}
            >
              All to today
            </button>
          </div>
          <p class="hint">Not finished. Decide what happens to each one.</p>
          <ul class="list">
            <EachTask tasks={leftovers()}>
              {(task) => (
                <TaskRow task={task()} today={props.today} meta={whenLabel(task(), props.today)} pinned="when" />
              )}
            </EachTask>
          </ul>
        </section>
      </Show>

      <section aria-label="Today">
        <ContextFilter />
        <AddTask
          placeholder="Add a task for today, @ to tag"
          placement={Task.scheduled(props.today)}
          context={filter()}
        />
        <TaskList tasks={planned()} today={props.today} />
        <Show when={planned().length === 0 && (filter() !== undefined || leftovers().length === 0)}>
          <p class="empty">
            {filter() !== undefined
              ? `Nothing for @${filter()} today.`
              : finished().length > 0
              ? "All done for today."
              : "Nothing planned yet."}
          </p>
        </Show>
      </section>

      <Show when={finished().length > 0}>
        <section aria-labelledby="done-heading">
          <h2 id="done-heading" class="subtle">Done today · {finished().length}</h2>
          <ul class="list">
            <EachTask tasks={finished()}>{(task) => <TaskRow task={task()} today={props.today} />}</EachTask>
          </ul>
        </section>
      </Show>
    </>
  )
}

function UpcomingView(props: ViewProps) {
  const tomorrow = () => LocalDate.addDays(props.today, 1)
  const filter = useAtomValue(() => contextFilterAtom)
  const groups = createMemo(() => {
    const byDay = new Map<LocalDate.LocalDate, Array<Task.Task>>()
    for (const task of inContext(TaskBook.upcoming(props.book, props.today), filter())) {
      if (task.placement._tag !== "Scheduled") continue
      const day = byDay.get(task.placement.date) ?? []
      day.push(task)
      byDay.set(task.placement.date, day)
    }
    return [...byDay]
  })

  return (
    <section aria-label="Upcoming">
      <ContextFilter />
      <AddTask
        placeholder="Add a task for later, @ to tag"
        placement={Task.scheduled(tomorrow())}
        pickDayAfter={props.today}
        context={filter()}
      />
      <For
        each={groups()}
        fallback={
          <p class="empty">
            {filter() !== undefined ? `Nothing for @${filter()} after today.` : "Nothing scheduled after today."}
          </p>
        }
      >
        {([day, tasks]) => (
          <>
            <h2 class="day-heading">{LocalDate.label(day, props.today)}</h2>
            <TaskList tasks={tasks} today={props.today} />
          </>
        )}
      </For>
    </section>
  )
}

function BacklogView(props: ViewProps) {
  const filter = useAtomValue(() => contextFilterAtom)
  const tasks = createMemo(() => inContext(TaskBook.backlog(props.book), filter()))
  return (
    <section aria-label="Backlog">
      <ContextFilter />
      <AddTask placeholder="Add to backlog, @ to tag" placement={Task.backlog} context={filter()} />
      <p class="hint">No date yet. Pull them into a day when you're ready.</p>
      <TaskList
        tasks={tasks()}
        today={props.today}
        fallback={
          <p class="empty">{filter() !== undefined ? `Nothing for @${filter()} in the backlog.` : "Backlog is empty."}</p>
        }
      />
    </section>
  )
}
