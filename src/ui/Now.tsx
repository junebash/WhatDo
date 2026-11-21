import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { Effect } from "effect"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import { createComputed, createEffect, createMemo, createSignal, Match, on, onCleanup, Show, Switch } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import * as TaskBook from "../domain/TaskBook.ts"
import { addFirstStep, bookAtom, decideTask, decisionAtom, openTaskAtom, putLaterToday, todayAtom } from "./atoms.ts"
import { CheckBack } from "./CheckBack.tsx"
import { DayPicker } from "./DayPicker.tsx"
import { nowTimerAtom } from "./device.ts"
import { NotesField } from "./NotesField.tsx"
import { putOffFromDays, putOffLabel } from "./TaskRow.tsx"

/** What Start gives a task: long enough to get going, short enough to say yes to. */
const startMillis = 10 * 60_000

const clock = (millis: number) => {
  const seconds = Math.ceil(millis / 1000)
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, "0")}`
}

/**
 * The timer started from the Now card, and its task. A timer whose task is no longer on today, because it was
 * finished, moved or dropped anywhere, or the day went by, has stopped.
 */
export function useNowTimer() {
  const [timer, setTimer] = useAtom(() => nowTimerAtom)
  const book = useAtomValue(() => bookAtom)
  const today = useAtomValue(() => todayAtom)
  const task = createMemo(() => {
    const running = timer()
    const result = book()
    if (running === undefined || !AsyncResult.isSuccess(result)) return undefined
    const task = result.value.tasks.get(running.id)
    return task?.placement._tag === "Scheduled" && task.placement.date === today() ? task : undefined
  })
  // Only once the book has loaded: before that, every task looks gone.
  createEffect(() => {
    if (timer() !== undefined && AsyncResult.isSuccess(book()) && task() === undefined) setTimer(undefined)
  })

  const [now, setNow] = createSignal(Date.now())
  createEffect(() => {
    if (task() === undefined) return
    setNow(Date.now())
    const tick = setInterval(() => setNow(Date.now()), 500)
    onCleanup(() => clearInterval(tick))
  })

  return {
    task,
    /** Milliseconds until the time is up; 0 once it is. */
    left: () => Math.max(0, (timer()?.endsAt ?? 0) - now()),
    start: (id: Task.TaskId) => setTimer({ id, endsAt: Date.now() + startMillis }),
    /** Stops the timer. Undo starts it again with the time it had. */
    stop: () => {
      const stopped = timer()
      setTimer(undefined)
      return Effect.sync(() => setTimer(stopped))
    }
  }
}

export type NowTimer = ReturnType<typeof useNowTimer>

/** Shown above the tabs of the other places while a timer runs, so it's never out of sight. Opens Today. */
export function NowStrip(props: { readonly onOpen: () => void }) {
  const timer = useNowTimer()
  return (
    <Show when={timer.task()}>
      {(task) => (
        <button class="now-strip" onClick={props.onOpen} aria-label={`Now: ${task().title}. Open Today.`}>
          <span class="now-label">{timer.left() > 0 ? clock(timer.left()) : "Time's up"}</span>
          <span class="now-strip-title">{task().title}</span>
          <span class="chip" aria-hidden="true">Open</span>
        </button>
      )}
    </Show>
  )
}

/** The answers to Too big and Not now, after the card's own buttons. */
type Mode = "quick" | "big" | "notNow" | "stuck" | "wait"

/**
 * Today's first task as one card that helps start it: Start runs a ten-minute timer, Too big asks for the first
 * step, and Not now asks when instead. A task put off a week or more asks what's in the way.
 */
export function NowCard(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly timer: NowTimer
  /** How far into the day's tasks this one is, such as "1 of 3". */
  readonly position: string
  /** Today's open tasks, this one first, which Later today moves it down. */
  readonly list: ReadonlyArray<Task.Task>
  /** Where Later today puts it in the rest of `list`; undefined when nothing else is there to come first. */
  readonly laterAt?: number | undefined
  /** Not on today yet: Start brings it in. */
  readonly fromLater?: boolean | undefined
  /** Other tasks can be dragged onto the card to be swapped in. */
  readonly swappable?: boolean | undefined
  readonly ref?: (card: HTMLElement) => void
}) {
  const decide = useAtomSet(() => decideTask, { mode: "promiseExit" })
  const later = useAtomSet(() => putLaterToday)
  const saveStep = useAtomSet(() => addFirstStep)
  const offer = useAtomSet(() => decisionAtom)
  const open = useAtomSet(() => openTaskAtom)
  const openSheet = () => open(props.task.id)
  const [mode, setMode] = createSignal<Mode>("quick")
  let card!: HTMLElement
  let body!: HTMLDivElement
  let field!: HTMLInputElement

  const running = () => props.timer.task()?.id === props.task.id
  const ended = () => running() && props.timer.left() === 0
  const tomorrow = () => LocalDate.addDays(props.today, 1)
  const putOff = () => Task.daysPutOff(props.task, props.today) >= putOffFromDays
  const meta = () =>
    [props.task.context && `@${props.task.context}`, putOffLabel(props.task, props.today)].filter(Boolean).join(" · ")

  // Each answer's buttons replace the last ones, so keyboard focus is handed on to the new ones. Too big always
  // takes it: it asks for typing, and a tapped button on a phone never had the focus to hand on.
  const show = (next: Mode) => {
    const follows = card.contains(document.activeElement) || next === "big"
    setMode(next)
    if (follows) body.querySelector<HTMLElement>(".field, .big")?.focus({ preventScroll: true })
  }
  // Another task on the card starts from its own buttons. Focus that was on the card stays on it.
  let held = false
  createComputed(on(() => props.task.id, () => {
    held = card?.contains(document.activeElement) ?? false
    setMode("quick")
  }, { defer: true }))
  createEffect(on(() => props.task.id, () => {
    if (held && !card.contains(document.activeElement)) card.querySelector<HTMLElement>(".big")?.focus()
  }, { defer: true }))

  // The decision first: stopping the timer swaps this card for the one without it.
  const moveTo = (to: Task.Placement) => {
    const wasRunning = running()
    decide({ task: props.task, to, today: props.today })
    if (wasRunning) props.timer.stop()
  }
  const start = async () => {
    const task = props.task
    if (props.fromLater === true) {
      const exit = await decide({ task, to: Task.scheduled(props.today), today: props.today })
      if (exit._tag === "Failure") return
    }
    props.timer.start(task.id)
  }
  const stop = () => offer({ text: "Stopped. It stays up next.", undo: props.timer.stop() })
  const takeStep = () => {
    const step = field.value.trim()
    if (step === "") return field.focus()
    saveStep({ task: props.task, step })
    show("quick")
  }

  const laterToday = () => (
    <Show when={props.laterAt !== undefined}>
      <button class="big" data-act="later" onClick={() => later({ list: props.list, at: props.laterAt! })}>
        Later today
      </button>
    </Show>
  )
  const back = () => (
    <div class="card-foot">
      <button class="link" onClick={() => show("quick")}>Back</button>
    </div>
  )

  return (
    <section
      class="card now"
      aria-label="Now"
      ref={(el) => {
        card = el
        props.ref?.(el)
      }}
    >
      <div class="card-top">
        <span class="now-label">Now</span>
        <span class="card-top-end">
          <span>{running() ? (ended() ? "Time's up" : "10 minute start") : props.position}</span>
          {/* Everything else about the task, Drop included, is in its usual sheet, as from a row. */}
          <button class="chip sm" aria-haspopup="dialog" onClick={openSheet}>Details</button>
        </span>
      </div>
      <h3 class="card-title">
        <button class="card-title-open" aria-haspopup="dialog" onClick={openSheet}>{props.task.title}</button>
      </h3>
      <NotesField task={props.task} class="card-notes" placeholder="Add notes" />
      <Show when={!running() && meta()}>
        <p class="card-meta">{meta()}</p>
      </Show>
      <div ref={body}>
        <Switch>
          <Match when={ended()}>
            <div class="question-row">
              <p class="question">Ten minutes. Keep going?</p>
            </div>
            <p class="hint">Stopping is fine. It stays up next.</p>
            <div class="grid two">
              <button class="big primary" onClick={() => moveTo(Task.done(props.today))}>Done</button>
              <button class="big" onClick={() => props.timer.start(props.task.id)}>10 more</button>
              <button class="big wide" onClick={stop}>Stop here</button>
            </div>
          </Match>
          <Match when={running()}>
            <p class="clock" role="timer">{clock(props.timer.left())}</p>
            <div class="timer-bar" aria-hidden="true">
              <i style={{ width: `${(props.timer.left() / startMillis) * 100}%` }} />
            </div>
            <div class="grid two">
              <button class="big primary" onClick={() => moveTo(Task.done(props.today))}>Done</button>
              <button class="big" onClick={stop}>Stop</button>
            </div>
          </Match>
          <Match when={mode() === "big"}>
            {/* The two-minute rule as a way out: a longer task goes on to the question. */}
            <div class="note">
              <span>Under two minutes? Just do it.</span>
              <button class="chip" onClick={() => moveTo(Task.done(props.today))}>Did it</button>
            </div>
            <div class="question-row">
              <p class="question">What's the first thing you'd physically do?</p>
            </div>
            <input
              class="field"
              ref={field}
              maxLength={500}
              aria-label="First step"
              enterkeyhint="done"
              onKeyDown={(e) => {
                // Not left to the browser too: focus moves on to Start, which the same key would press.
                if (e.key !== "Enter" || e.isComposing) return
                e.preventDefault()
                takeStep()
              }}
            />
            <p class="hint">It goes first in the task's notes.</p>
            <div class="grid two">
              <button class="big" onClick={() => show("quick")}>Back</button>
              <button class="big primary" onClick={takeStep}>Save step</button>
            </div>
          </Match>
          <Match when={mode() === "stuck"}>
            <div class="question-row">
              <p class="question">Put off {Task.daysPutOff(props.task, props.today)} days. What's in the way?</p>
            </div>
            <div class="grid two">
              <button class="big" onClick={() => show("big")}>Too big</button>
              <DayPicker
                label="Wrong day"
                class="big"
                today={props.today}
                min={tomorrow()}
                onPick={(day) => moveTo(Task.scheduled(day))}
              />
              <button class="big danger" onClick={() => moveTo(Task.canceled)}>Not happening</button>
              {laterToday()}
            </div>
            {back()}
          </Match>
          <Match when={mode() === "notNow"}>
            <div class="question-row">
              <p class="question">When, then?</p>
            </div>
            <div class="grid two">
              {laterToday()}
              <button class="big" onClick={() => moveTo(Task.scheduled(tomorrow()))}>Tomorrow</button>
              {/* Next to Tomorrow when Later today isn't there, or else a row of its own. */}
              <DayPicker
                label="Pick day"
                class={props.laterAt === undefined ? "big" : "big wide"}
                today={props.today}
                min={tomorrow()}
                onPick={(day) => moveTo(Task.scheduled(day))}
              />
              <button class="big wide" onClick={() => show("wait")}>Waiting on someone</button>
            </div>
            {back()}
          </Match>
          <Match when={mode() === "wait"}>
            <div class="question-row">
              <p class="question">Check back when?</p>
            </div>
            <div class="grid">
              <CheckBack task={props.task} today={props.today} class="big" onPick={(day) => moveTo(Task.waiting(day))} />
            </div>
            {back()}
          </Match>
          <Match when={props.fromLater === true}>
            <p class="hint">Nothing for @{props.task.context} is left on Today. This one is in Later.</p>
            <div class="grid two">
              <button class="big primary wide" onClick={start}>Start 10 min</button>
            </div>
          </Match>
          <Match when={true}>
            <div class="grid two">
              <button class="big primary wide" onClick={start}>Start 10 min</button>
              <button class="big" onClick={() => show("big")}>Too big</button>
              <button class="big" onClick={() => show(putOff() ? "stuck" : "notNow")}>Not now</button>
            </div>
            <div class="card-foot">
              <button class="link" onClick={() => moveTo(Task.done(props.today))}>Already did it</button>
              <Show when={props.swappable}>
                <span class="card-meta">Drag a task here to swap</span>
              </Show>
            </div>
          </Match>
        </Switch>
      </div>
    </section>
  )
}

/** With a context chosen and none of its tasks on Today, the first of its tasks after today, to offer as Now. */
export const fromLater = (book: TaskBook.TaskBook, today: LocalDate.LocalDate, context: string) =>
  [...TaskBook.upcoming(book, today), ...TaskBook.backlog(book)].find((task) => task.context === context)
