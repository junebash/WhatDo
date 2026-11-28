import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { Exit } from "effect"
import { createEffect, createSignal, For, type JSX, on, Show } from "solid-js"
import * as Habit from "../domain/Habit.ts"
import * as LocalDate from "../domain/LocalDate.ts"
import { AddBox } from "./AddTask.tsx"
import {
  addHabit,
  archiveHabit,
  clearPutOff,
  logHabit,
  openHabitAtom,
  planAtom,
  putOffHabit,
  renameHabit,
  setRhythm
} from "./atoms.ts"
import { DayPicker } from "./DayPicker.tsx"
import { Sheet } from "./Sheet.tsx"

type Entry = { readonly habit: Habit.Habit; readonly status: Habit.Status }

const presets: ReadonlyArray<readonly [string, Habit.Rhythm]> = [
  ["Daily", { min: 1, max: 1 }],
  ["Every other day", { min: 2, max: 2 }],
  ["Every 3 days", { min: 3, max: 3 }],
  ["2× a week", { min: 7, max: 7, times: 2 }],
  ["3× a week", { min: 7, max: 7, times: 3 }],
  ["Weekly", { min: 7, max: 7 }],
  ["Every 2 weeks", { min: 14, max: 14 }],
  ["Monthly", { min: 30, max: 30 }]
]
const sameRhythm = (a: Habit.Rhythm | undefined, b: Habit.Rhythm) =>
  a !== undefined && a.min === b.min && a.max === b.max && (a.times ?? 1) === (b.times ?? 1)
const preset = (rhythm: Habit.Rhythm | undefined) => presets.find(([, r]) => sameRhythm(rhythm, r))?.[0]

/** Spans offered for a window's two ends, in days. */
const spans = [1, 2, 3, 4, 5, 7, 10, 14, 21, 30, 45, 60, 90, 120, 180, 365]
const span = (days: number) => {
  const [n, unit] = days % 365 === 0
    ? [days / 365, "year"]
    : days >= 30 && days % 30 === 0
    ? [days / 30, "month"]
    : days >= 7 && days % 7 === 0
    ? [days / 7, "week"]
    : [days, "day"]
  return `${n} ${unit}${n === 1 ? "" : "s"}`
}

export const rhythmLabel = (rhythm: Habit.Rhythm | undefined): string | undefined => {
  if (rhythm === undefined) return undefined
  const named = preset(rhythm)
  if (named !== undefined) return named
  if (rhythm.max === undefined) return `At least ${span(rhythm.min)}`
  return rhythm.max === rhythm.min ? `Every ${span(rhythm.min)}` : `${span(rhythm.min)} to ${span(rhythm.max)}`
}

/** How long ago a day was, for "when did I last…": "today", "3 days ago", "5 weeks ago". */
const since = (day: LocalDate.LocalDate, today: LocalDate.LocalDate) => {
  const n = LocalDate.daysBetween(day, today)
  if (n <= 0) return "today"
  if (n === 1) return "yesterday"
  if (n < 14) return `${n} days ago`
  if (n < 60) return `${Math.round(n / 7)} weeks ago`
  return `${Math.round(n / 30)} months ago`
}

/** A day from today on, to end a phrase: "today", "tomorrow", "Tuesday", "Dec 19". */
export const dayAhead = (day: LocalDate.LocalDate, today: LocalDate.LocalDate) => {
  const label = LocalDate.label(day, today)
  return LocalDate.daysBetween(today, day) <= 1 ? label.toLowerCase() : label
}

const lastDay = (habit: Habit.Habit, today: LocalDate.LocalDate) => habit.days.find((day) => day <= today)

/** Where a habit stands, for the end of its row. */
function StatusText(props: { readonly status: Habit.Status; readonly today: LocalDate.LocalDate }) {
  const s = () => props.status
  const when = (day: LocalDate.LocalDate) => dayAhead(day, props.today)
  return (
    <>
      {(() => {
        const status = s()
        switch (status._tag) {
          case "Late":
            return <span class="badge warn">{status.days} {status.days === 1 ? "day" : "days"} late</span>
          case "Due":
            return <span class="badge warn">Due today</span>
          case "Ready":
            return <span>{status.dueBy === undefined ? "ready" : `due by ${when(status.dueBy)}`}</span>
          case "Resting":
            return <span>ready {when(status.until)}</span>
          case "PutOff":
            return <span>not yet, asks {when(status.until)}</span>
          case "Whenever":
            return null
        }
      })()}
    </>
  )
}

const notYetChoices: ReadonlyArray<readonly [number, string]> = [[2, "2 days"], [4, "4 days"], [7, "A week"], [14, "2 weeks"]]

/** "Not yet" choices, one tap each. */
function NotYetChips(props: { readonly habit: Habit.Habit; readonly today: LocalDate.LocalDate; readonly class?: string; readonly onPick?: () => void }) {
  const putOff = useAtomSet(() => putOffHabit)
  return (
    <For each={notYetChoices}>
      {([days, label]) => (
        <button
          class={props.class ?? "chip"}
          onClick={() => {
            putOff({ habit: props.habit, days, today: props.today })
            props.onPick?.()
          }}
        >
          {label}
        </button>
      )}
    </For>
  )
}

function HabitRow(props: { readonly entry: Entry; readonly today: LocalDate.LocalDate }) {
  const open = useAtomSet(() => openHabitAtom)
  const log = useAtomSet(() => logHabit)
  const [asking, setAsking] = createSignal(false)
  const habit = () => props.entry.habit
  const doneToday = () => habit().days.includes(props.today)
  const last = () => lastDay(habit(), props.today)
  return (
    <li class="habit">
      <div class="task">
        <button class="task-body" aria-haspopup="dialog" onClick={() => open(habit().id)}>
          <span class="title">{habit().name}</span>
          <span class="meta">
            <Show when={rhythmLabel(habit().rhythm)}>{(label) => <span>{label()}</span>}</Show>
            <span>{last() === undefined ? "never done" : `${habit().rhythm ? "" : "last "}${since(last()!, props.today)}`}</span>
            <StatusText status={props.entry.status} today={props.today} />
          </span>
        </button>
        <span class="habit-acts">
          <Show
            when={!doneToday()}
            fallback={
              <button
                class="chip sm"
                aria-pressed="true"
                aria-label={`Undo "${habit().name}" today`}
                onClick={() => log({ habit: habit(), date: props.today, done: false, today: props.today })}
              >
                ✓ Today
              </button>
            }
          >
            <Show when={Habit.isDue(props.entry.status)}>
              <button class="chip sm ghost-chip" aria-expanded={asking()} onClick={() => setAsking(!asking())}>
                Not yet
              </button>
            </Show>
            <button
              class="chip sm"
              aria-label={`Did "${habit().name}" today`}
              onClick={() => log({ habit: habit(), date: props.today, done: true, today: props.today })}
            >
              Did it
            </button>
          </Show>
        </span>
      </div>
      <Show when={asking() && Habit.isDue(props.entry.status)}>
        <div class="chips habit-notyet" role="group" aria-label={`Ask about "${habit().name}" again in`}>
          <span class="meta">Ask again in</span>
          <NotYetChips habit={habit()} today={props.today} class="chip sm" onPick={() => setAsking(false)} />
        </div>
      </Show>
    </li>
  )
}

const groups: ReadonlyArray<readonly [string, (entry: Entry) => boolean, (a: Entry, b: Entry) => number]> = [
  ["Due", (e) => Habit.isDue(e.status), (a, b) => lateBy(b) - lateBy(a)],
  ["Ready", (e) => e.status._tag === "Ready", (a, b) => order(dueBy(a), dueBy(b))],
  ["Coming up", (e) => e.status._tag === "Resting" || e.status._tag === "PutOff", (a, b) => order(until(a), until(b))],
  ["Whenever", (e) => e.status._tag === "Whenever", (a, b) => order(a.habit.days[0] ?? "", b.habit.days[0] ?? "")]
]
const lateBy = (e: Entry) => (e.status._tag === "Late" ? e.status.days : 0)
const dueBy = (e: Entry) => (e.status._tag === "Ready" ? e.status.dueBy ?? "9999" : "")
const until = (e: Entry) => (e.status._tag === "Resting" || e.status._tag === "PutOff" ? e.status.until : "")
const order = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0)

/** Every habit, grouped by whether it's due, ready, not yet, or has no rhythm. */
export function HabitsView(props: { readonly today: LocalDate.LocalDate }) {
  const plan = useAtomValue(() => planAtom)
  const add = useAtomSet(() => addHabit, { mode: "promiseExit" })
  const open = useAtomSet(() => openHabitAtom)
  return (
    <>
      <Show when={plan().habits.length === 0}>
        <p class="hint">
          Things you do now and then, to see when you last did them. Give one a rhythm and it says when it's due.
        </p>
      </Show>
      <For each={groups}>
        {([name, keep, sort]) => {
          // By id, so a row keeps its place, and its focus, as its habit changes.
          const ids = () => plan().habits.filter(keep).sort(sort).map((e) => e.habit.id)
          return (
            <Show when={ids().length > 0}>
              <section aria-label={name}>
                <h2 class="day-heading">{name}</h2>
                <ul class="list">
                  <For each={ids()}>
                    {(id) => (
                      <Show when={plan().habits.find((e) => e.habit.id === id)}>
                        {(entry) => <HabitRow entry={entry()} today={props.today} />}
                      </Show>
                    )}
                  </For>
                </ul>
              </section>
            </Show>
          )
        }}
      </For>
      <AddBox
        placeholder="New habit"
        label="Add habit"
        onAdd={async (name) => {
          const exit = await add(name)
          if (Exit.isFailure(exit)) return "Couldn't save it."
          // Straight to its sheet, where its rhythm is set.
          open(exit.value)
          return undefined
        }}
      />
    </>
  )
}

/** One line on Today while any habit is due. It names them and opens Habits. */
export function HabitsDue(props: { readonly onOpen: () => void }) {
  const plan = useAtomValue(() => planAtom)
  const due = () => plan().habits.filter((e) => Habit.isDue(e.status))
  return (
    <Show when={due().length > 0}>
      <button class="habits-due" onClick={props.onOpen}>
        <span class="habit-mark" aria-hidden="true">↺</span>
        <span class="habits-due-text">
          {due().length} {due().length === 1 ? "habit" : "habits"} due{" "}
          <span class="meta">{due().map((e) => e.habit.name).join(", ")}</span>
        </span>
        <span class="meta" aria-hidden="true">›</span>
      </button>
    </Show>
  )
}

/** A habit done on `date`, among the tasks done that day. Its mark takes the day back off. */
export function HabitDoneRow(props: {
  readonly habit: Habit.Habit
  readonly date: LocalDate.LocalDate
  readonly today: LocalDate.LocalDate
}) {
  const open = useAtomSet(() => openHabitAtom)
  const log = useAtomSet(() => logHabit)
  return (
    <li class="task">
      <span class="check-hit">
        <button
          class="habit-mark"
          aria-label={`Mark "${props.habit.name}" not done ${LocalDate.ago(props.date, props.today)}`}
          onClick={() => log({ habit: props.habit, date: props.date, done: false, today: props.today })}
        >
          ↺
        </button>
      </span>
      <button class="task-body" aria-haspopup="dialog" onClick={() => open(props.habit.id)}>
        <span class="title">{props.habit.name}</span>
        <span class="meta">
          <span>Habit</span>
          <Show when={rhythmLabel(props.habit.rhythm)}>{(label) => <span>{label()}</span>}</Show>
        </span>
      </button>
    </li>
  )
}

export function HabitSheet(props: { readonly today: LocalDate.LocalDate }) {
  const [habit, open] = useAtom(() => openHabitAtom)
  const close = () => open(undefined)
  return (
    <Sheet open={habit() !== undefined} label={habit()?.name ?? "Habit"} onClose={close}>
      <Show when={habit()}>{(habit) => <HabitDetails habit={habit()} today={props.today} close={close} />}</Show>
    </Sheet>
  )
}

function HabitDetails(props: { readonly habit: Habit.Habit; readonly today: LocalDate.LocalDate; readonly close: () => void }) {
  const rename = useAtomSet(() => renameHabit)
  const set = useAtomSet(() => setRhythm)
  const log = useAtomSet(() => logHabit)
  const archive = useAtomSet(() => archiveHabit)
  const clear = useAtomSet(() => clearPutOff)
  const status = () => Habit.status(props.habit, props.today)
  const rhythm = () => props.habit.rhythm
  // A window that isn't one of the presets, or one being set up.
  const [windowOpen, setWindowOpen] = createSignal(rhythm() !== undefined && preset(rhythm()) === undefined)
  createEffect(on(() => props.habit.id, () => setWindowOpen(rhythm() !== undefined && preset(rhythm()) === undefined)))
  const last = () => lastDay(props.habit, props.today)
  const choose = (next: Habit.Rhythm | undefined) => set({ id: props.habit.id, rhythm: next })
  const when = (day: LocalDate.LocalDate) => dayAhead(day, props.today)

  const sentence = (): string => {
    const s = status()
    switch (s._tag) {
      case "Whenever":
        return "No rhythm, so it never comes due."
      case "Late":
        return `${s.days} ${s.days === 1 ? "day" : "days"} late.`
      case "Due":
        return last() === undefined ? "Due: not done yet." : "Due today."
      case "Ready":
        return s.dueBy === undefined ? "Ready. Never late." : `Ready. Due by ${when(s.dueBy)}.`
      case "Resting":
        return `Ready ${when(s.until)}.`
      case "PutOff":
        return `Not yet. Asks again ${when(s.until)}.`
    }
  }

  let name!: HTMLInputElement
  const commitName = () => {
    const typed = name.value.trim()
    if (typed !== "" && typed !== props.habit.name) rename({ id: props.habit.id, name: typed })
    else name.value = props.habit.name
  }
  const minOf = () => rhythm()?.min ?? 30
  // Each option says whether it's chosen: a select given its value before its options would show the first.
  const select = (label: string, options: JSX.Element, onPick: (value: string) => void) => (
    <label class="window-end">
      <span>{label}</span>
      <select onChange={(e) => onPick(e.currentTarget.value)}>{options}</select>
    </label>
  )
  const days = Array.from({ length: 7 }, (_, i) => i)

  return (
    <>
      <div class="sheet-head">
        <input
          class="sheet-title"
          ref={name}
          value={props.habit.name}
          maxLength={500}
          aria-label="Name"
          enterkeyhint="done"
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.isComposing) name.blur()
            if (e.key === "Escape") name.value = props.habit.name
          }}
          onChange={commitName}
        />
        <button class="chip" autofocus onClick={props.close}>Close</button>
      </div>
      <p class="hint habit-last">
        {last() === undefined
          ? "Not done yet."
          : `Last time ${since(last()!, props.today)}, ${LocalDate.display(last()!, { weekday: "short", month: "short", day: "numeric" })}.`}
        {" "}{sentence()}
      </p>

      <div role="group" aria-label="Did it">
        <span class="sheet-label">Did it</span>
        <div class="chips">
          <For each={days}>
            {(back) => {
              const day = LocalDate.addDays(props.today, -back)
              const done = () => props.habit.days.includes(day)
              return (
                <button
                  class="chip"
                  aria-pressed={done()}
                  onClick={() => log({ habit: props.habit, date: day, done: !done(), today: props.today })}
                >
                  {back < 2 ? LocalDate.label(day, props.today) : LocalDate.display(day, { weekday: "short" })}
                </button>
              )
            }}
          </For>
          <DayPicker
            label="Earlier…"
            today={props.today}
            min={LocalDate.addDays(props.today, -3650)}
            max={LocalDate.addDays(props.today, -7)}
            onPick={(day) => log({ habit: props.habit, date: day, done: true, today: props.today })}
          />
        </div>
      </div>

      <Show when={Habit.isDue(status()) || status()._tag === "Ready"}>
        <div role="group" aria-label="Not yet">
          <span class="sheet-label">Not yet, ask again in</span>
          <div class="chips">
            <NotYetChips habit={props.habit} today={props.today} onPick={props.close} />
          </div>
        </div>
      </Show>
      <Show when={status()._tag === "PutOff"}>
        <div class="chips">
          <button class="chip" onClick={() => clear(props.habit.id)}>Ask now instead</button>
        </div>
      </Show>

      <div role="group" aria-label="How often">
        <span class="sheet-label">How often</span>
        <div class="chips">
          <button class="chip" aria-current={rhythm() === undefined ? "true" : undefined} onClick={() => {
            setWindowOpen(false)
            choose(undefined)
          }}>
            Whenever
          </button>
          <For each={presets}>
            {([label, r]) => (
              <button
                class="chip"
                aria-current={!windowOpen() && sameRhythm(rhythm(), r) ? "true" : undefined}
                onClick={() => {
                  setWindowOpen(false)
                  choose(r)
                }}
              >
                {label}
              </button>
            )}
          </For>
          <button
            class="chip"
            aria-current={windowOpen() ? "true" : undefined}
            aria-expanded={windowOpen()}
            onClick={() => {
              setWindowOpen(true)
              if (rhythm() === undefined || preset(rhythm()) !== undefined) {
                choose({ min: rhythm()?.min ?? 30, max: Math.max(rhythm()?.max ?? 90, rhythm()?.min ?? 30) })
              }
            }}
          >
            Window…
          </button>
        </div>
        <Show when={windowOpen() && rhythm()}>
          {(r) => (
            <div class="window">
              {select(
                "At least",
                <For each={spans}>{(d) => <option value={d} selected={d === r().min}>{span(d)}</option>}</For>,
                (v) => {
                  const min = Number(v)
                  choose({ min, ...(r().max === undefined ? {} : { max: Math.max(min, r().max!) }) })
                }
              )}
              {select(
                "At most",
                <>
                  <For each={spans.filter((d) => d >= minOf())}>
                    {(d) => <option value={d} selected={d === r().max}>{span(d)}</option>}
                  </For>
                  <option value="none" selected={r().max === undefined}>No limit</option>
                </>,
                (v) => choose({ min: r().min, ...(v === "none" ? {} : { max: Number(v) }) })
              )}
            </div>
          )}
        </Show>
      </div>

      <Show when={props.habit.days.length > 0}>
        <div role="group" aria-label="Times">
          <span class="sheet-label">Times</span>
          <ul class="list habit-times">
            <For each={props.habit.days.slice(0, 8)}>
              {(day) => (
                <li class="task">
                  <span class="title">
                    {LocalDate.display(day, { weekday: "short", month: "short", day: "numeric" })}{" "}
                    <span class="ago">· {since(day, props.today)}</span>
                  </span>
                  <button
                    class="dismiss"
                    aria-label={`Remove ${LocalDate.display(day, { month: "long", day: "numeric" })}`}
                    onClick={() => log({ habit: props.habit, date: day, done: false, today: props.today })}
                  >
                    ×
                  </button>
                </li>
              )}
            </For>
          </ul>
        </div>
      </Show>

      <div class="sheet-foot">
        <button
          class="chip danger"
          onClick={() => {
            archive(props.habit)
            props.close()
          }}
        >
          Stop tracking
        </button>
      </div>
    </>
  )
}

