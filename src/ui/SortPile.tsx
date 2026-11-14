import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { createComputed, createEffect, createMemo, createSignal, For, type JSX, Match, on, Show, Switch } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { decideTask, planAtom, rewriteAsFirstStep, sendAllToBacklog, skipTask } from "./atoms.ts"
import { DayPicker } from "./DayPicker.tsx"
import { sortViewAtom, welcomeBackAtom } from "./device.ts"
import { EachTask, putOffLabel, skippedLabel, TaskRow } from "./TaskRow.tsx"

const piles = {
  earlier: { heading: "From earlier", stays: "here", still: "from earlier" },
  inbox: { heading: "Inbox", stays: "in the inbox", still: "in the inbox" }
} as const

/** A pile of tasks that each want a decision: what's left over from earlier days, or the inbox. */
export type Pile = keyof typeof piles

/** A card skipped this often asks what's in the way instead of offering the same buttons again. */
const stuckAfterSkips = 3

const since = (task: Task.Task, today: LocalDate.LocalDate): string | undefined =>
  task.placement._tag === "Scheduled"
    ? `Planned ${LocalDate.ago(task.placement.date, today)}`
    : task.placement._tag === "Inbox"
    ? `Captured ${LocalDate.ago(LocalDate.fromDate(new Date(task.createdAt)), today)}`
    : undefined

/**
 * Sorts a pile one card at a time, or as a list when this device is set to that. Skipping a card leaves its task
 * where it is and sets it aside until the others are through. The pile is `tasks`; a task leaves it by being
 * decided, here or anywhere else.
 */
export function SortPile(props: {
  readonly pile: Pile
  readonly tasks: ReadonlyArray<Task.Task>
  readonly today: LocalDate.LocalDate
  /** Said once nothing is left. */
  readonly empty?: string
}) {
  const [view, setView] = useAtom(() => sortViewAtom)
  const [welcomeBack, setWelcomeBack] = useAtom(() => welcomeBackAtom)
  const allToBacklog = useAtomSet(() => sendAllToBacklog)
  const skip = useAtomSet(() => skipTask)
  let root!: HTMLElement

  const text = () => piles[props.pile]
  const offer = () => props.pile === "earlier" && welcomeBack() && props.tasks.length > 0

  // The skip count that set each task aside this round. Read against the task's own count, so a skip that didn't
  // save sets nothing aside, and taking one back with Undo brings its card back.
  const [aside, setAside] = createSignal<ReadonlyMap<Task.TaskId, number>>(new Map())
  const isAside = (task: Task.Task) => task.skips >= (aside().get(task.id) ?? Infinity)
  const queue = createMemo(() => props.tasks.filter((task) => !isAside(task)))
  const skipped = createMemo(() => props.tasks.filter(isAside))

  // Every task that has been part of this round, so "3 of 10" counts up as cards leave, and counts one that arrives.
  const [round, setRound] = createSignal<ReadonlySet<Task.TaskId>>(new Set())
  createComputed(() => {
    const ids = props.tasks.map((task) => task.id)
    setRound((seen) => ids.every((id) => seen.has(id)) ? seen : new Set([...seen, ...ids]))
  })

  // A decision takes the card or row away, and keyboard focus with it. Focus goes to the same button on the card
  // that follows, or to the row that moved up, so the keyboard keeps going through the pile.
  let held: { readonly act: string | undefined; readonly row: number; readonly check: boolean } | undefined
  createComputed(on(() => props.tasks, () => {
    // Runs before anything is redrawn, while what's about to leave still has the focus.
    const el = document.activeElement
    held = el instanceof HTMLElement && root.contains(el)
      ? {
        act: el.dataset.act,
        row: Array.from(root.querySelectorAll(".task")).findIndex((row) => row.contains(el)),
        check: el.matches(".check")
      }
      : undefined
  }, { defer: true }))
  createEffect(on(() => props.tasks, () => {
    if (held === undefined || root.contains(document.activeElement)) return
    const rows = root.querySelectorAll(".task")
    const row = held.row < 0 ? undefined : rows[Math.min(held.row, rows.length - 1)]
    const next = row?.querySelector(held.check ? ".check" : ".more")
      ?? (held.act === undefined ? null : root.querySelector(`[data-act="${held.act}"]`))
      ?? root.querySelector(".card .big, .strip .chip, .empty")
    if (next instanceof HTMLElement) next.focus({ preventScroll: true })
  }, { defer: true }))

  const skipCard = (task: Task.Task) => {
    setAside(new Map(aside()).set(task.id, task.skips + 1))
    skip(task)
  }
  const goThrough = (start: () => void) => {
    const follows = root.contains(document.activeElement)
    start()
    if (follows) root.querySelector<HTMLElement>(".card .big, .task .more")?.focus({ preventScroll: true })
  }
  const allChip = () => (
    <button class="chip" data-act="all" onClick={() => allToBacklog(props.tasks)}>
      All {props.tasks.length} to backlog
    </button>
  )

  return (
    <section aria-label={text().heading} ref={root} hidden={props.tasks.length === 0 && props.empty === undefined}>
      <Show when={props.tasks.length > 0 && !offer()}>
        <div class="section-head pile-head">
          <h2>
            {text().heading}
            <span class="h2-count"> · {props.tasks.length}</span>
          </h2>
          <div class="seg" role="group" aria-label="Show">
            <button aria-pressed={view() === "cards"} onClick={() => setView("cards")}>One by one</button>
            <button aria-pressed={view() === "list"} onClick={() => setView("list")}>List</button>
          </div>
        </div>
      </Show>
      <Switch>
        <Match when={props.tasks.length === 0}>
          {/* Focusable only from code, as somewhere for focus to land after the last task. */}
          <Show when={props.empty}>
            <p class="empty" tabindex="-1">{props.empty}</p>
          </Show>
        </Match>
        <Match when={offer()}>
          <div class="card welcome">
            <h2 class="card-title">Welcome back.</h2>
            <p class="hint">
              {props.tasks.length} {props.tasks.length === 1 ? "thing" : "things"}{" "}
              piled up while you were away. Nothing is lost: send them all to the Backlog and start fresh, or go
              through them now.
            </p>
            <div class="grid two">
              {/* The offer stays up for the day, so taking this back with Undo brings it back too. */}
              <button class="big primary" onClick={() => allToBacklog(props.tasks)}>All to backlog</button>
              <button class="big" onClick={() => goThrough(() => setWelcomeBack(false))}>Go through them</button>
            </div>
          </div>
        </Match>
        <Match when={view() === "list"}>
          <div class="review">
            <div class="section-head">
              <p class="hint">Tap ⋯ to decide one.</p>
              {allChip()}
            </div>
            <ul class="list">
              <EachTask tasks={[...queue(), ...skipped()]}>
                {(task) => <TaskRow task={task()} today={props.today} meta={since(task(), props.today)} deciding />}
              </EachTask>
            </ul>
          </div>
        </Match>
        <Match when={queue().length === 0}>
          <div class="strip">
            <span>{skipped().length} skipped, still {text().still}</span>
            <button
              class="chip"
              onClick={() =>
                goThrough(() => {
                  setRound(new Set(props.tasks.map((task) => task.id)))
                  setAside(new Map())
                })}
            >
              Go through again
            </button>
          </div>
        </Match>
        <Match when={true}>
          {/* By id, so each task gets a card of its own: the next one starts from the quick buttons. */}
          <EachTask tasks={queue().slice(0, 1)}>
            {(task) => (
              <Card
                task={task()}
                today={props.today}
                progress={`${round().size - queue().length + 1} of ${round().size}`}
                stays={text().stays}
                allToBacklog={allChip()}
                onSkip={() => skipCard(task())}
              />
            )}
          </EachTask>
        </Match>
      </Switch>
    </section>
  )
}

/** The guided path's steps, after the quick buttons: still wanted, the first physical step, then when. */
type Mode = "quick" | "want" | "first" | "when"

function Card(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly progress: string
  /** Where a skipped task stays, to end "Stays …". */
  readonly stays: string
  readonly allToBacklog: JSX.Element
  readonly onSkip: () => void
}) {
  const decide = useAtomSet(() => decideTask)
  const rewrite = useAtomSet(() => rewriteAsFirstStep, { mode: "promiseExit" })
  const plan = useAtomValue(() => planAtom)
  const [mode, setMode] = createSignal<Mode>("quick")
  const [allOptions, setAllOptions] = createSignal(false)
  const [keepAsProject, setKeepAsProject] = createSignal(true)
  let card!: HTMLDivElement
  let body!: HTMLDivElement
  let field!: HTMLInputElement

  const tomorrow = () => LocalDate.addDays(props.today, 1)
  const stuck = () => props.task.skips >= stuckAfterSkips && mode() === "quick" && !allOptions()
  const moveTo = (to: Task.Placement) => decide({ task: props.task, to, today: props.today })

  const meta = () => {
    const entry = plan().projects.find((entry) => entry.project.id === props.task.project)
    return [
      since(props.task, props.today),
      props.task.context === undefined ? undefined : `@${props.task.context}`,
      entry === undefined
        ? undefined
        : entry.steps[0]?.id === props.task.id
        ? `Next for ${entry.project.name}`
        : entry.project.name,
      putOffLabel(props.task, props.today),
      skippedLabel(props.task)
    ].filter((part) => part !== undefined).join(" · ")
  }

  // Each step's buttons replace the last one's, so keyboard focus is handed on to the new step. A tap that left
  // the focus somewhere else, such as in the capture field, leaves it there.
  const show = (change: () => void) => {
    const follows = card.contains(document.activeElement)
    change()
    if (!follows) return
    const first = body.querySelector<HTMLElement>(".field, .big")
    first?.focus({ preventScroll: true })
    if (first instanceof HTMLInputElement) first.select()
  }

  const takeFirstStep = async () => {
    const title = field.value.trim()
    if (title !== "" && title !== props.task.title) {
      // A task that already belongs to a project stays its step under the new title.
      const exit = await rewrite({
        task: props.task,
        title,
        keepAsProject: keepAsProject() && props.task.project === undefined
      })
      if (exit._tag === "Failure") return
    }
    show(() => setMode("when"))
  }

  const when = () => (
    <>
      <button class="big" data-act="today" onClick={() => moveTo(Task.scheduled(props.today))}>Today</button>
      <button class="big" data-act="tomorrow" onClick={() => moveTo(Task.scheduled(tomorrow()))}>Tomorrow</button>
      <DayPicker
        label="Pick day"
        class="big"
        today={props.today}
        min={tomorrow()}
        onPick={(day) => moveTo(Task.scheduled(day))}
      />
      <button class="big" data-act="backlog" onClick={() => moveTo(Task.backlog)}>Backlog</button>
    </>
  )
  const question = (step: number, asks: string) => (
    <div class="question-row">
      <p class="question">{asks}</p>
      <span class="steps" role="img" aria-label={`Step ${step} of 3`}>
        <For each={[1, 2, 3]}>{(n) => <i classList={{ on: n <= step }} />}</For>
      </span>
    </div>
  )

  return (
    <div class="card" ref={card}>
      <div class="card-top">
        <span>{props.progress}</span>
        {props.allToBacklog}
      </div>
      <h3 class="card-title">{props.task.title}</h3>
      <p class="card-meta">{meta()}</p>
      <div ref={body}>
        <Switch>
          <Match when={stuck()}>
            <div class="prompt">
              <p class="question">Skipped {props.task.skips} times. What’s in the way?</p>
              <p class="hint">Pick the closest one.</p>
              <div class="grid two">
                <button class="big" onClick={() => show(() => setMode("first"))}>Too big</button>
                <DayPicker
                  label="Wrong day"
                  class="big"
                  today={props.today}
                  min={tomorrow()}
                  onPick={(day) => moveTo(Task.scheduled(day))}
                />
                <button class="big" data-act="backlog" onClick={() => moveTo(Task.backlog)}>Not now, Backlog</button>
                <button class="big danger" data-act="drop" onClick={() => moveTo(Task.canceled)}>
                  Not happening
                </button>
              </div>
            </div>
            <button class="link" onClick={() => show(() => setAllOptions(true))}>Show all options</button>
          </Match>
          <Match when={mode() === "quick"}>
            <div class="grid">
              {when()}
              <button class="big" data-act="done" onClick={() => moveTo(Task.done(props.today))}>Did it</button>
              <button class="big danger" data-act="drop" onClick={() => moveTo(Task.canceled)}>Drop</button>
            </div>
          </Match>
          <Match when={mode() === "want"}>
            {question(1, "Still want to do this?")}
            <div class="grid two">
              <button class="big" onClick={() => show(() => setMode("first"))}>Yes</button>
              <button class="big danger" data-act="drop" onClick={() => moveTo(Task.canceled)}>No, drop it</button>
            </div>
          </Match>
          <Match when={mode() === "first"}>
            {/* The two-minute rule as a way out, not a step: a longer task goes straight on to the question. */}
            <div class="note">
              <span>Under two minutes? Do it now.</span>
              <button class="chip" data-act="done" onClick={() => moveTo(Task.done(props.today))}>Did it</button>
            </div>
            {question(2, "What’s the first thing you’d physically do?")}
            <input
              class="field"
              ref={field}
              value={props.task.title}
              maxLength={500}
              aria-label="First step"
              enterkeyhint="next"
              onKeyDown={(e) => {
                if (e.key === "Enter" && !e.isComposing) takeFirstStep()
              }}
            />
            <Show when={props.task.project === undefined}>
              <label class="option">
                <input
                  type="checkbox"
                  checked={keepAsProject()}
                  onChange={(e) => setKeepAsProject(e.currentTarget.checked)}
                />
                <span>If that changes the title, keep “{props.task.title}” as a project</span>
              </label>
            </Show>
            <div class="grid two">
              <button class="big primary" onClick={takeFirstStep}>Next</button>
            </div>
          </Match>
          <Match when={mode() === "when"}>
            {question(3, "When will you do it?")}
            <div class="grid">{when()}</div>
          </Match>
        </Switch>
      </div>
      <div class="card-foot">
        <Show
          when={mode() === "quick"}
          fallback={
            <button
              class="link"
              onClick={() =>
                show(() => {
                  setMode("quick")
                  setAllOptions(false)
                })}
            >
              Back to quick options
            </button>
          }
        >
          <button class="link" onClick={() => show(() => setMode("want"))}>Think it through</button>
        </Show>
        <span class="skip-wrap">
          <button class="skip" data-act="skip" onClick={props.onSkip}>Skip for now</button>
          <span class="skip-note">Stays {props.stays}, asks again later</span>
        </span>
      </div>
    </div>
  )
}
