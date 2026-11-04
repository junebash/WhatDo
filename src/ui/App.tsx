import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import { createMemo, createSignal, For, type JSX, Match, Show, Switch } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import * as TaskBook from "../domain/TaskBook.ts"
import * as Storage from "../store/Storage.ts"
import { AddTask } from "./AddTask.tsx"
import { bookAtom, moveTask, noticeAtom, todayAtom } from "./atoms.ts"
import { TaskRow } from "./TaskRow.tsx"

type View = "today" | "upcoming" | "backlog" | "sync"

export function App() {
  const result = useAtomValue(() => bookAtom)
  const today = useAtomValue(() => todayAtom)
  const [view, setView] = createSignal<View>("today")

  const book = () => {
    const r = result()
    return AsyncResult.isSuccess(r) ? r.value : undefined
  }

  return (
    <div class="app">
      <header class="header">
        <h1>WhatDo</h1>
        <p class="date">
          {new Date(`${today()}T12:00`).toLocaleDateString(undefined, {
            weekday: "long",
            month: "long",
            day: "numeric"
          })}
        </p>
        <nav class="tabs" aria-label="Views">
          <Tab view="today" current={view()} onSelect={setView}>Today</Tab>
          <Tab view="upcoming" current={view()} onSelect={setView}>Upcoming</Tab>
          <Tab view="backlog" current={view()} onSelect={setView}>Backlog</Tab>
          <Tab view="sync" current={view()} onSelect={setView}>Sync</Tab>
        </nav>
      </header>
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
              <Match when={view() === "sync"}>
                <SyncView />
              </Match>
            </Switch>
          )}
        </Show>
      </main>
    </div>
  )
}

function Tab(props: { view: View; current: View; onSelect: (view: View) => void; children: JSX.Element }) {
  return (
    <button
      class="tab"
      aria-current={props.view === props.current ? "page" : undefined}
      onClick={() => props.onSelect(props.view)}
    >
      {props.children}
    </button>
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

function TodayView(props: ViewProps) {
  const move = useAtomSet(() => moveTask)
  const leftovers = createMemo(() => TaskBook.leftovers(props.book, props.today))
  const planned = createMemo(() => TaskBook.scheduledOn(props.book, props.today))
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
            <For each={leftovers()}>
              {(task) => (
                <TaskRow
                  task={task}
                  today={props.today}
                  meta={task.placement._tag === "Scheduled" ? LocalDate.label(task.placement.date, props.today) : undefined}
                  actions={["today", "tomorrow", "pick", "backlog", "cancel"]}
                  reviewing
                />
              )}
            </For>
          </ul>
        </section>
      </Show>

      <section aria-label="Today">
        <AddTask placeholder="Add a task for today" placement={Task.scheduled(props.today)} />
        <ul class="list">
          <For each={planned()}>
            {(task) => (
              <TaskRow task={task} today={props.today} actions={["tomorrow", "pick", "backlog", "cancel"]} />
            )}
          </For>
        </ul>
        <Show when={planned().length === 0 && leftovers().length === 0}>
          <p class="empty">{finished().length > 0 ? "All done for today." : "Nothing planned yet."}</p>
        </Show>
      </section>

      <Show when={finished().length > 0}>
        <section aria-labelledby="done-heading">
          <h2 id="done-heading" class="subtle">Done today · {finished().length}</h2>
          <ul class="list">
            <For each={finished()}>{(task) => <TaskRow task={task} today={props.today} actions={[]} />}</For>
          </ul>
        </section>
      </Show>
    </>
  )
}

function UpcomingView(props: ViewProps) {
  const tomorrow = () => LocalDate.addDays(props.today, 1)
  const groups = createMemo(() => {
    const byDay = new Map<LocalDate.LocalDate, Array<Task.Task>>()
    for (const task of TaskBook.upcoming(props.book, props.today)) {
      if (task.placement._tag !== "Scheduled") continue
      const day = byDay.get(task.placement.date) ?? []
      day.push(task)
      byDay.set(task.placement.date, day)
    }
    return [...byDay]
  })

  return (
    <section aria-label="Upcoming">
      <AddTask placeholder="Add a task for later" placement={Task.scheduled(tomorrow())} pickDayAfter={props.today} />
      <For each={groups()} fallback={<p class="empty">Nothing scheduled after today.</p>}>
        {([day, tasks]) => (
          <>
            <h2 class="day-heading">{LocalDate.label(day, props.today)}</h2>
            <ul class="list">
              <For each={tasks}>
                {(task) => (
                  <TaskRow task={task} today={props.today} actions={["today", "tomorrow", "pick", "backlog", "cancel"]} />
                )}
              </For>
            </ul>
          </>
        )}
      </For>
    </section>
  )
}

function BacklogView(props: ViewProps) {
  const tasks = createMemo(() => TaskBook.backlog(props.book))
  return (
    <section aria-label="Backlog">
      <AddTask placeholder="Add to backlog" placement={Task.backlog} />
      <p class="hint">No date yet. Pull them into a day when you're ready.</p>
      <ul class="list">
        <For each={tasks()} fallback={<p class="empty">Backlog is empty.</p>}>
          {(task) => <TaskRow task={task} today={props.today} actions={["today", "tomorrow", "pick", "cancel"]} />}
        </For>
      </ul>
    </section>
  )
}

function SyncView() {
  const [copied, setCopied] = createSignal(false)
  const [invalid, setInvalid] = createSignal(false)
  let input!: HTMLTextAreaElement

  return (
    <section aria-label="Sync">
      <h2>This device's sync key</h2>
      <p class="hint">Paste it on another device to share these tasks. Anyone with it can read and change them.</p>
      <div class="add-row">
        <input class="add-input" readOnly value={Storage.syncKey()} aria-label="Sync key" onFocus={(e) => e.currentTarget.select()} />
        <button
          class="chip"
          onClick={() => navigator.clipboard.writeText(Storage.syncKey()).then(() => setCopied(true))}
        >
          {copied() ? "Copied" : "Copy"}
        </button>
      </div>

      <h2>Use another device's tasks</h2>
      <p class="hint">Tasks already on this device stay under its old key and won't be shown.</p>
      <div class="add-row">
        <textarea ref={input} class="add-input" rows={1} placeholder="Paste a sync key" aria-label="Paste a sync key" />
        <button
          class="chip"
          onClick={() => setInvalid(!Storage.joinSyncKey(input.value))}
        >
          Join
        </button>
      </div>
      <Show when={invalid()}>
        <p class="hint" role="alert">That isn't a valid sync key.</p>
      </Show>

      <p class="hint">
        Not syncing? <a href="/oauth2/start?rd=%2F">Sign in again</a>.
      </p>
    </section>
  )
}
