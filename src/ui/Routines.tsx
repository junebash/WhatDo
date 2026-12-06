import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { Exit } from "effect"
import { createEffect, createMemo, createSignal, For, type JSX, on, Show } from "solid-js"
import * as Routine from "../core/Routine.ts"
import * as LocalDate from "../core/LocalDate.ts"
import { AddBox } from "./AddTask.tsx"
import {
  addRoutine,
  archiveRoutine,
  clearPutOff,
  logRoutine,
  openRoutineAtom,
  planAtom,
  planRoutine,
  putOffRoutine,
  renameRoutine,
  setRhythm
} from "./atoms.ts"
import { DayPicker } from "./DayPicker.tsx"
import { Sheet } from "./Sheet.tsx"

type Entry = { readonly routine: Routine.Routine; readonly status: Routine.Status }

const presets: ReadonlyArray<readonly [string, Routine.Rhythm]> = [
  ["Daily", { min: 1, max: 1 }],
  ["Every other day", { min: 2, max: 2 }],
  ["Every 3 days", { min: 3, max: 3 }],
  ["2× a week", { min: 7, max: 7, times: 2 }],
  ["3× a week", { min: 7, max: 7, times: 3 }],
  ["Weekly", { min: 7, max: 7 }],
  ["Every 2 weeks", { min: 14, max: 14 }],
  ["Monthly", { min: 30, max: 30 }]
]
const sameRhythm = (a: Routine.Rhythm | undefined, b: Routine.Rhythm) =>
  a !== undefined && a.min === b.min && a.max === b.max && (a.times ?? 1) === (b.times ?? 1)
const preset = (rhythm: Routine.Rhythm | undefined) => presets.find(([, r]) => sameRhythm(rhythm, r))?.[0]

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

export const rhythmLabel = (rhythm: Routine.Rhythm | undefined): string | undefined => {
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

const lastDay = (routine: Routine.Routine, today: LocalDate.LocalDate) => routine.days.find((day) => day <= today)

/** Each of a row's facts has its own line icon: when it's due, when it was done, and its rhythm. */
const factIcons = {
  due: "M3.4 2.8h7.2a1.6 1.6 0 0 1 1.6 1.6v6.2a1.6 1.6 0 0 1-1.6 1.6H3.4a1.6 1.6 0 0 1-1.6-1.6V4.4a1.6 1.6 0 0 1 1.6-1.6zM1.8 5.9h10.4M4.8 1.4v2.6M9.2 1.4v2.6",
  done: "M12.6 7A5.6 5.6 0 1 1 1.4 7A5.6 5.6 0 1 1 12.6 7zM4.5 7.2l1.7 1.7 3.3-3.5",
  rhythm: "M2.5 6.2A4.6 4.6 0 0 1 10.6 3.6M11 1.6v2.6H8.4M11.5 7.8A4.6 4.6 0 0 1 3.4 10.4M3 12.4V9.8h2.6"
}

/** One line of a routine's row: an icon, then what it says. */
function Fact(props: { readonly icon: keyof typeof factIcons; readonly badge?: boolean; readonly children: JSX.Element }) {
  return (
    <span class={props.badge ? "fact badge" : "fact"}>
      <svg viewBox="0 0 14 14" aria-hidden="true"><path d={factIcons[props.icon]} /></svg>
      {props.children}
    </span>
  )
}

/** Where a routine stands, the first line under its name. */
function StatusText(props: { readonly status: Routine.Status; readonly today: LocalDate.LocalDate }) {
  const s = () => props.status
  const when = (day: LocalDate.LocalDate) => dayAhead(day, props.today)
  return (
    <>
      {(() => {
        const status = s()
        switch (status._tag) {
          case "Late":
            return <Fact icon="due" badge>{status.days} {status.days === 1 ? "day" : "days"} late</Fact>
          case "Due":
            return <Fact icon="due" badge>Due today</Fact>
          case "Ready":
            return <Fact icon="due">{status.dueBy === undefined ? "Ready any time" : `Due by ${when(status.dueBy)}`}</Fact>
          case "Resting":
            return <Fact icon="due">Ready {when(status.until)}</Fact>
          case "PutOff":
            return <Fact icon="due">Asks again {when(status.until)}</Fact>
          case "Whenever":
            return null
        }
      })()}
    </>
  )
}

/** "Not yet": puts the routine off for any number of days. Enter or Put off submits. */
function NotYetPicker(props: { readonly routine: Routine.Routine; readonly today: LocalDate.LocalDate; readonly small?: boolean; readonly onPick?: () => void }) {
  const putOff = useAtomSet(() => putOffRoutine)
  const [days, setDays] = createSignal(3)
  const valid = () => Number.isInteger(days()) && days() >= 1
  return (
    <form
      class="notyet-picker"
      onSubmit={(e) => {
        e.preventDefault()
        if (!valid()) return
        putOff({ routine: props.routine, days: days(), today: props.today })
        props.onPick?.()
      }}
    >
      <input
        class="chip-input notyet-days"
        type="number"
        inputmode="numeric"
        min="1"
        aria-label="Days"
        value={days()}
        onInput={(e) => setDays(e.currentTarget.valueAsNumber)}
      />
      <span class="meta">{days() === 1 ? "day" : "days"}</span>
      <button type="submit" class={props.small ? "chip sm" : "chip"} disabled={!valid()}>Put off</button>
    </form>
  )
}

/** Whether a routine is on Today for `today`. */
const onToday = (routine: Routine.Routine, today: LocalDate.LocalDate) => routine.plannedFor === today

/**
 * A routine with Did it. On Routines, one worth doing now also offers Do today, which puts it on Today for the day; on Today
 * (`onTodayList`), Not today takes it back off.
 */
function RoutineRow(props: { readonly entry: Entry; readonly today: LocalDate.LocalDate; readonly onTodayList?: boolean }) {
  const open = useAtomSet(() => openRoutineAtom)
  const log = useAtomSet(() => logRoutine)
  const plan = useAtomSet(() => planRoutine)
  const [asking, setAsking] = createSignal(false)
  const routine = () => props.entry.routine
  const doneToday = () => routine().days.includes(props.today)
  const planned = () => onToday(routine(), props.today)
  const worthDoing = () => !["Resting", "PutOff"].includes(props.entry.status._tag)
  const last = () => lastDay(routine(), props.today)
  return (
    <li class="routine">
      <div class="task">
        <button class="task-body" aria-haspopup="dialog" onClick={() => open(routine().id)}>
          <span class="title">{routine().name}</span>
          <span class="meta routine-facts">
            <StatusText status={props.entry.status} today={props.today} />
            <Fact icon="done">{last() === undefined ? "Not done yet" : `Done ${since(last()!, props.today)}`}</Fact>
            <Show when={rhythmLabel(routine().rhythm)}>{(label) => <Fact icon="rhythm">{label()}</Fact>}</Show>
          </span>
        </button>
        <span class="routine-acts">
          <Show
            when={!doneToday()}
            fallback={
              <button
                class="chip sm"
                aria-pressed="true"
                aria-label={`Undo "${routine().name}" today`}
                onClick={() => log({ routine: routine(), date: props.today, done: false, today: props.today })}
              >
                ✓ Today
              </button>
            }
          >
            <Show
              when={!props.onTodayList}
              fallback={
                <button
                  class="chip sm ghost-chip"
                  aria-label={`Take "${routine().name}" off Today`}
                  onClick={() => plan({ id: routine().id, date: undefined })}
                >
                  Not today
                </button>
              }
            >
              <Show when={Routine.isDue(props.entry.status) && !planned()}>
                <button class="chip sm ghost-chip" aria-expanded={asking()} onClick={() => setAsking(!asking())}>
                  Not yet
                </button>
              </Show>
              <Show when={worthDoing() || planned()}>
                <button
                  class="chip sm"
                  aria-pressed={planned()}
                  aria-label={planned() ? `Take "${routine().name}" off Today` : `Put "${routine().name}" on Today`}
                  onClick={() => plan({ id: routine().id, date: planned() ? undefined : props.today })}
                >
                  {planned() ? "✓ On Today" : "Do today"}
                </button>
              </Show>
            </Show>
            <button
              class="chip sm"
              aria-label={`Did "${routine().name}" today`}
              onClick={() => log({ routine: routine(), date: props.today, done: true, today: props.today })}
            >
              Did it
            </button>
          </Show>
        </span>
      </div>
      <Show when={asking() && Routine.isDue(props.entry.status)}>
        <div class="chips routine-notyet" role="group" aria-label={`Ask about "${routine().name}" again in`}>
          <span class="meta">Ask again in</span>
          <NotYetPicker routine={routine()} today={props.today} small onPick={() => setAsking(false)} />
        </div>
      </Show>
    </li>
  )
}

type Sort = (a: Entry, b: Entry, today: LocalDate.LocalDate) => number
const byLateness: Sort = (a, b, today) => Routine.byLateness(today)(a.routine, b.routine)
const groups: ReadonlyArray<readonly [string, (entry: Entry) => boolean, Sort]> = [
  ["Due", (e) => Routine.isDue(e.status), byLateness],
  ["Ready", (e) => e.status._tag === "Ready", byLateness],
  ["Coming up", (e) => e.status._tag === "Resting" || e.status._tag === "PutOff", (a, b) => order(until(a), until(b))],
  ["Whenever", (e) => e.status._tag === "Whenever", (a, b) => order(a.routine.days[0] ?? "", b.routine.days[0] ?? "")]
]
const until = (e: Entry) => (e.status._tag === "Resting" || e.status._tag === "PutOff" ? e.status.until : "")
const order = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0)

/** Every routine, grouped by whether it's due, ready, not yet, or has no rhythm. */
export function RoutinesView(props: { readonly today: LocalDate.LocalDate }) {
  const plan = useAtomValue(() => planAtom)
  const add = useAtomSet(() => addRoutine, { mode: "promiseExit" })
  const open = useAtomSet(() => openRoutineAtom)
  return (
    <>
      <Show when={plan().routines.length === 0}>
        <p class="hint">
          Things you do now and then, to see when you last did them. Give one a rhythm and it says when it's due.
        </p>
      </Show>
      <For each={groups}>
        {([name, keep, sort]) => {
          // By id, so a row keeps its place, and its focus, as its routine changes.
          const ids = () => plan().routines.filter(keep).sort((a, b) => sort(a, b, props.today)).map((e) => e.routine.id)
          return (
            <Show when={ids().length > 0}>
              <section aria-label={name}>
                <h2 class="day-heading">{name} <span class="n">{ids().length}</span></h2>
                <ul class="list">
                  <For each={ids()}>
                    {(id) => (
                      <Show when={plan().routines.find((e) => e.routine.id === id)}>
                        {(entry) => <RoutineRow entry={entry()} today={props.today} />}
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
        placeholder="New routine"
        label="Add routine"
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

/** The routines put on Today and not done yet. Done, one moves to Done today; tomorrow, done or not, it's gone. */
export function RoutinesToday(props: { readonly routines: ReadonlyArray<Routine.Routine>; readonly today: LocalDate.LocalDate }) {
  return (
    <Show when={props.routines.length > 0}>
      <section aria-labelledby="routines-today-heading">
        <h2 id="routines-today-heading" class="subtle">Routines <span class="n">{props.routines.length}</span></h2>
        <ul class="list">
          {/* By id, so a row keeps its place, and its focus, as its routine changes. */}
          <For each={props.routines.map((routine) => routine.id)}>
            {(id) => (
              <Show when={props.routines.find((routine) => routine.id === id)}>
                {(routine) => (
                  <RoutineRow entry={{ routine: routine(), status: Routine.status(routine(), props.today) }} today={props.today} onTodayList />
                )}
              </Show>
            )}
          </For>
        </ul>
      </section>
    </Show>
  )
}

/** One line on Today while any routine not on it is due. It names them and opens Routines. */
export function RoutinesDue(props: { readonly today: LocalDate.LocalDate; readonly onOpen: () => void }) {
  const plan = useAtomValue(() => planAtom)
  const due = () => plan().routines.filter((e) => Routine.isDue(e.status) && !onToday(e.routine, props.today))
  return (
    <Show when={due().length > 0}>
      <button class="routines-due" onClick={props.onOpen}>
        <span class="routine-mark" aria-hidden="true">↺</span>
        <span class="routines-due-text">
          {due().length} {due().length === 1 ? "routine" : "routines"} due{" "}
          <span class="meta">{due().map((e) => e.routine.name).join(", ")}</span>
        </span>
        <span class="meta" aria-hidden="true">›</span>
      </button>
    </Show>
  )
}

/** A routine done on `date`, among the tasks done that day. Its mark takes the day back off. */
export function RoutineDoneRow(props: {
  readonly routine: Routine.Routine
  readonly date: LocalDate.LocalDate
  readonly today: LocalDate.LocalDate
}) {
  const open = useAtomSet(() => openRoutineAtom)
  const log = useAtomSet(() => logRoutine)
  return (
    <li class="task">
      <span class="check-hit">
        <button
          class="routine-mark"
          aria-label={`Mark "${props.routine.name}" not done ${LocalDate.ago(props.date, props.today)}`}
          onClick={() => log({ routine: props.routine, date: props.date, done: false, today: props.today })}
        >
          ↺
        </button>
      </span>
      <button class="task-body" aria-haspopup="dialog" onClick={() => open(props.routine.id)}>
        <span class="title">{props.routine.name}</span>
        <span class="meta">
          <span>Routine</span>
          <Show when={rhythmLabel(props.routine.rhythm)}>{(label) => <span>{label()}</span>}</Show>
        </span>
      </button>
    </li>
  )
}

export function RoutineSheet(props: { readonly today: LocalDate.LocalDate }) {
  const [routine, open] = useAtom(() => openRoutineAtom)
  const close = () => open(undefined)
  return (
    <Sheet open={routine() !== undefined} label={routine()?.name ?? "Routine"} onClose={close}>
      <Show when={routine()}>{(routine) => <RoutineDetails routine={routine()} today={props.today} close={close} />}</Show>
    </Sheet>
  )
}

function RoutineDetails(props: { readonly routine: Routine.Routine; readonly today: LocalDate.LocalDate; readonly close: () => void }) {
  const rename = useAtomSet(() => renameRoutine)
  const set = useAtomSet(() => setRhythm)
  const log = useAtomSet(() => logRoutine)
  const archive = useAtomSet(() => archiveRoutine)
  const clear = useAtomSet(() => clearPutOff)
  const plan = useAtomSet(() => planRoutine)
  const status = () => Routine.status(props.routine, props.today)
  const rhythm = () => props.routine.rhythm
  // A window that isn't one of the presets, or one being set up.
  const [windowOpen, setWindowOpen] = createSignal(rhythm() !== undefined && preset(rhythm()) === undefined)
  // A memo, so only another routine resets it: `on` reruns whenever the routine itself changes, as choosing a window does.
  const id = createMemo(() => props.routine.id)
  createEffect(on(id, () => setWindowOpen(rhythm() !== undefined && preset(rhythm()) === undefined)))
  const last = () => lastDay(props.routine, props.today)
  const choose = (next: Routine.Rhythm | undefined) => set({ id: props.routine.id, rhythm: next })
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
    if (typed !== "" && typed !== props.routine.name) rename({ id: props.routine.id, name: typed })
    else name.value = props.routine.name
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
          value={props.routine.name}
          maxLength={500}
          aria-label="Name"
          enterkeyhint="done"
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.isComposing) name.blur()
            if (e.key === "Escape") name.value = props.routine.name
          }}
          onChange={commitName}
        />
        <button class="chip" autofocus onClick={props.close}>Close</button>
      </div>
      <p class="hint routine-last">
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
              const done = () => props.routine.days.includes(day)
              return (
                <button
                  class="chip"
                  aria-pressed={done()}
                  onClick={() => log({ routine: props.routine, date: day, done: !done(), today: props.today })}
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
            onPick={(day) => log({ routine: props.routine, date: day, done: true, today: props.today })}
          />
        </div>
      </div>

      <Show when={Routine.isDue(status()) || status()._tag === "Ready"}>
        <div role="group" aria-label="Not yet">
          <span class="sheet-label">Not yet, ask again in</span>
          <div class="chips">
            <NotYetPicker routine={props.routine} today={props.today} onPick={props.close} />
          </div>
        </div>
      </Show>
      <Show when={status()._tag === "PutOff"}>
        <div class="chips">
          <button class="chip" onClick={() => clear(props.routine.id)}>Ask now instead</button>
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

      <Show when={!props.routine.days.includes(props.today)}>
        <div role="group" aria-label="Today">
          <span class="sheet-label">Today</span>
          <div class="chips">
            <button
              class="chip"
              aria-pressed={onToday(props.routine, props.today)}
              onClick={() => plan({ id: props.routine.id, date: onToday(props.routine, props.today) ? undefined : props.today })}
            >
              {onToday(props.routine, props.today) ? "✓ On Today" : "Put on Today"}
            </button>
          </div>
          <p class="hint">Just for today. Tomorrow it's off Today again, done or not.</p>
        </div>
      </Show>

      <Show when={props.routine.days.length > 0}>
        <div role="group" aria-label="Times">
          <span class="sheet-label">Times</span>
          <ul class="list routine-times">
            <For each={props.routine.days.slice(0, 8)}>
              {(day) => (
                <li class="task">
                  <span class="title">
                    {LocalDate.display(day, { weekday: "short", month: "short", day: "numeric" })}{" "}
                    <span class="ago">· {since(day, props.today)}</span>
                  </span>
                  <button
                    class="dismiss"
                    aria-label={`Remove ${LocalDate.display(day, { month: "long", day: "numeric" })}`}
                    onClick={() => log({ routine: props.routine, date: day, done: false, today: props.today })}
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
            archive(props.routine)
            props.close()
          }}
        >
          Stop tracking
        </button>
      </div>
    </>
  )
}

