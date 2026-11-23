import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import { createComputed, createEffect, createMemo, createSignal, For, Match, on, Show, Switch } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import type { Project, ProjectId } from "../domain/Project.ts"
import * as Task from "../domain/Task.ts"
import * as TaskBook from "../domain/TaskBook.ts"
import { AddTask } from "./AddTask.tsx"
import {
  bookAtom,
  closeProject,
  contextFilterAtom,
  decideTask,
  planAtom,
  rewriteAsFirstStep,
  sendAllToBacklog,
  skipTask
} from "./atoms.ts"
import { CheckBack } from "./CheckBack.tsx"
import { DayPicker } from "./DayPicker.tsx"
import { sortViewAtom, welcomeBackAtom } from "./device.ts"
import { NotesField } from "./NotesField.tsx"
import { ProjectSteps } from "./Projects.tsx"
import { ContextChips } from "./TagChips.tsx"
import { EachTask, putOffLabel, skippedLabel, TaskRow } from "./TaskRow.tsx"

/** A card skipped this often asks what's in the way instead of offering the same buttons again. */
const stuckAfterSkips = 3

const since = (task: Task.Task, today: LocalDate.LocalDate): string | undefined =>
  task.placement._tag === "Scheduled"
    ? `Planned ${LocalDate.ago(task.placement.date, today)}`
    : task.placement._tag === "Inbox"
    ? `Captured ${LocalDate.ago(LocalDate.fromDate(new Date(task.createdAt)), today)}`
    : task.placement._tag === "Waiting"
    ? task.placement.date < today ? `Check back was ${LocalDate.ago(task.placement.date, today)}` : "Check back today"
    : undefined

/** Why a task is up for sorting. */
const origin = (task: Task.Task): string =>
  task.placement._tag === "Inbox" ? "New" : task.placement._tag === "Waiting" ? "Waiting" : "From earlier"

// Where keyboard focus lands when what had it is gone: the first thing to act on, whichever state is on show.
const landing = ".card .big, .card .add-input, .task .task-body, .strip .chip, .empty"

/**
 * Everything that wants a decision, as one queue: tasks left over from earlier days, then waiting tasks whose day to
 * check back has come, then the inbox, then projects with no next action. It's gone through one card at a time, or
 * shown as a list when this device is set to that. Skipping a card leaves what it's about where it is and sets it
 * aside until the others are through. Something leaves the queue by being decided, here or anywhere else. A card
 * given a day, the backlog or a day to check back stays up until Next, so its context can still be set.
 */
export function SortQueue(props: {
  /** Leftovers, then waiting tasks to check back on, then the inbox. */
  readonly tasks: ReadonlyArray<Task.Task>
  /** Projects with no next action. */
  readonly projects: ReadonlyArray<Project>
  readonly today: LocalDate.LocalDate
}) {
  const view = useAtomValue(() => sortViewAtom)
  const book = useAtomValue(() => bookAtom)
  const filter = useAtomValue(() => contextFilterAtom)
  const allToBacklog = useAtomSet(() => sendAllToBacklog)
  const skip = useAtomSet(() => skipTask)
  let root!: HTMLElement

  // The skip count that set each task aside this round. Read against the task's own count, so a skip that didn't
  // save sets nothing aside, and taking one back with Undo brings its card back.
  const [aside, setAside] = createSignal<ReadonlyMap<Task.TaskId, number>>(new Map())
  const isAside = (task: Task.Task) => task.skips >= (aside().get(task.id) ?? Infinity)
  // Skipping a project is only remembered here: nothing about the project changes, so there is nothing to undo.
  const [passed, setPassed] = createSignal<ReadonlySet<ProjectId>>(new Set())
  // The card that was given a day or the backlog and stays up, read from the book because it has left the queue.
  // Done or dropped, from here or anywhere else, it goes.
  const [kept, setKept] = createSignal<Task.TaskId>()
  const keptTask = createMemo(() => {
    const id = kept()
    const task = id === undefined ? undefined : AsyncResult.getOrElse(book(), () => TaskBook.empty).tasks.get(id)
    return task !== undefined && Task.isOpen(task.placement) ? task : undefined
  })
  // Undo can put the kept task back in the queue while its card is still up, so it's left out of the queue's own.
  const queued = createMemo(() => props.tasks.filter((task) => task.id !== keptTask()?.id))
  const tasks = createMemo(() => queued().filter((task) => !isAside(task)))
  const skipped = createMemo(() => queued().filter(isAside))
  const projects = createMemo(() => props.projects.filter((project) => !passed().has(project.id)))
  const keeping = () => (keptTask() === undefined ? 0 : 1)
  const waiting = () => tasks().length + projects().length + keeping()
  const total = () => queued().length + props.projects.length + keeping()

  // Everything that has been part of this round, so "3 of 10" counts up as cards leave, and counts one that arrives.
  const everything = (): ReadonlyArray<string> => [
    ...props.tasks.map((task) => task.id),
    ...props.projects.map((project) => project.id)
  ]
  const [round, setRound] = createSignal<ReadonlySet<string>>(new Set())
  createComputed(() => {
    const ids = everything()
    setRound((seen) => ids.every((id) => seen.has(id)) ? seen : new Set([...seen, ...ids]))
  })
  const progress = () => `${round().size - waiting() + 1} of ${round().size}`

  const land = (act: string | undefined) => {
    const next = (act === undefined ? null : root.querySelector(`[data-act="${act}"]`)) ?? root.querySelector(landing)
    if (next instanceof HTMLElement) next.focus({ preventScroll: true })
  }

  // A decision takes the card or row away, and keyboard focus with it. Focus goes to the same button on the card
  // that follows, or to the row that moved up, so the keyboard keeps going through the queue.
  const decided = [() => props.tasks, () => props.projects]
  let held: { readonly act: string | undefined; readonly row: number; readonly check: boolean } | undefined
  createComputed(on(decided, () => {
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
  createEffect(on(decided, () => {
    if (held === undefined || root.contains(document.activeElement)) return
    const rows = root.querySelectorAll(".task")
    const row = held.row < 0 ? undefined : rows[Math.min(held.row, rows.length - 1)]
    const next = row?.querySelector(held.check ? ".check" : ".task-body")
    if (next instanceof HTMLElement) next.focus({ preventScroll: true })
    else land(held.act)
  }, { defer: true }))

  // For a change made here that swaps what's on show without anything being decided.
  const follow = (change: () => void, act?: string) => {
    const follows = root.contains(document.activeElement)
    change()
    if (follows) land(act)
  }

  // Before the move is made, so a card that stays never goes without its task in between. One that was staying and
  // is now done or dropped hands the focus to the card after it, like any other decision.
  const moved = (task: Task.Task, to: Task.Placement) => {
    if (to._tag === "Scheduled" || to._tag === "Backlog" || to._tag === "Waiting") setKept(task.id)
    else if (kept() !== undefined) follow(() => setKept(undefined), to._tag === "Done" ? "done" : "drop")
  }

  const skipCard = (task: Task.Task) => {
    setAside(new Map(aside()).set(task.id, task.skips + 1))
    skip(task)
  }

  return (
    <section aria-label="Inbox" ref={root}>
      <Switch>
        <Match when={total() === 0}>
          {/* Focusable only from code, as somewhere for focus to land after the last decision. */}
          <p class="empty" tabindex="-1">
            {filter() !== undefined ? `Nothing for @${filter()} to sort.` : "All clear. Anything you capture lands here."}
          </p>
        </Match>
        <Match when={view() === "list"}>
          <ul class="list">
            <EachTask tasks={[...tasks(), ...skipped()]}>
              {(task) => <TaskRow task={task()} today={props.today} meta={since(task(), props.today)} />}
            </EachTask>
          </ul>
          <For each={props.projects.map((project) => project.id)}>
            {(id) => <ProjectSteps id={id} today={props.today} />}
          </For>
        </Match>
        <Match when={waiting() === 0}>
          <div class="strip">
            <span>{total()} skipped, still here</span>
            <button
              class="chip"
              onClick={() =>
                follow(() => {
                  setRound(new Set(everything()))
                  setAside(new Map())
                  setPassed(new Set<ProjectId>())
                })}
            >
              Go through again
            </button>
          </div>
        </Match>
        <Match when={keptTask() ?? tasks()[0]}>
          {/* By id, so each task gets a card of its own: the next one starts from the quick buttons. Keeping a card
              up hands it the same task, so it stays, along with the focus. */}
          {(current) => (
            <EachTask tasks={[current()]}>
              {(task) => (
                <Card
                  task={task()}
                  today={props.today}
                  progress={progress()}
                  onSkip={() => skipCard(task())}
                  onMove={(to) => moved(task(), to)}
                  onNext={() => follow(() => setKept(undefined))}
                />
              )}
            </EachTask>
          )}
        </Match>
        <Match when={true}>
          <For each={projects().slice(0, 1)}>
            {(project) => (
              <ProjectCard
                project={project}
                progress={progress()}
                onSkip={() => follow(() => setPassed(new Set(passed()).add(project.id)), "skip")}
              />
            )}
          </For>
        </Match>
      </Switch>
      <Show when={queued().length > 1}>
        <button class="link under" data-act="all" onClick={() => allToBacklog(queued())}>
          All {queued().length} to backlog
        </button>
      </Show>
    </section>
  )
}

/**
 * Offered on Today on the day the app is opened again after a while away, in place of a pile to face first: send
 * what piled up to the backlog, or go and sort it.
 */
export function WelcomeBack(props: {
  /** What was left over from the days away. */
  readonly tasks: ReadonlyArray<Task.Task>
  readonly onGoThrough: () => void
}) {
  const [welcomeBack, setWelcomeBack] = useAtom(() => welcomeBackAtom)
  const allToBacklog = useAtomSet(() => sendAllToBacklog)
  return (
    <Show when={welcomeBack() && props.tasks.length > 0}>
      <section class="card welcome" aria-labelledby="welcome-heading">
        <h2 class="card-title" id="welcome-heading">Welcome back.</h2>
        <p class="hint">
          {props.tasks.length} {props.tasks.length === 1 ? "thing" : "things"}{" "}
          piled up while you were away. Nothing is lost: send them all to the Backlog and start fresh, or go through
          them now.
        </p>
        <div class="grid two">
          {/* The offer stays up for the day, so taking this back with Undo brings it back too. */}
          <button class="big primary" onClick={() => allToBacklog(props.tasks)}>All to backlog</button>
          <button
            class="big"
            onClick={() => {
              // Going first, while this button still has the focus for the next place to take over.
              props.onGoThrough()
              setWelcomeBack(false)
            }}
          >
            Go through them
          </button>
        </div>
      </section>
    </Show>
  )
}

/** A project with nothing to do next: it gets a next action, is finished, or waits. */
function ProjectCard(props: {
  readonly project: Project
  readonly progress: string
  readonly onSkip: () => void
}) {
  const close = useAtomSet(() => closeProject)
  return (
    <div class="card">
      <div class="card-top">
        <span>{props.progress}</span>
        <span>Project</span>
      </div>
      <h3 class="card-title">{props.project.name}</h3>
      <p class="card-meta">No next action</p>
      <AddTask placeholder="What's the next action?" placement={Task.backlog} project={props.project.id} />
      <div class="card-foot">
        <button class="chip" onClick={() => close(props.project.id)}>Project is finished</button>
        <button class="skip" data-act="skip" onClick={props.onSkip}>Skip for now</button>
      </div>
    </div>
  )
}

/**
 * The guided path's steps, after the quick buttons: still wanted, the first physical step, then when. Or, for a task
 * that can't be done yet, when to check back.
 */
type Mode = "quick" | "want" | "first" | "when" | "wait"

function Card(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly progress: string
  readonly onSkip: () => void
  /** Told of each decision just before it's made. */
  readonly onMove: (to: Task.Placement) => void
  /** Moves on from a card that was given a day or the backlog. */
  readonly onNext: () => void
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

  // Read once: the card comes up while its task is in the queue, and stays with it after it's given a day.
  const from = origin(props.task)
  const tomorrow = () => LocalDate.addDays(props.today, 1)
  const day = () => (props.task.placement._tag === "Scheduled" ? props.task.placement.date : undefined)
  // Read once, like `from`: a card that came up to check back keeps asking "still waiting?" after it's answered.
  const wasWaiting = props.task.placement._tag === "Waiting"
  // Given a day, the backlog or a later day to check back here: the task has left the queue, and the card waits for
  // Next.
  const decided = () => {
    const at = props.task.placement
    return at._tag === "Backlog" || (at._tag === "Scheduled" && at.date >= props.today) ||
      (at._tag === "Waiting" && at.date > props.today)
  }
  const stuck = () => props.task.skips >= stuckAfterSkips && mode() === "quick" && !allOptions() && !decided()
  const isAt = (to: Task.Placement) => {
    const at = props.task.placement
    return at._tag === to._tag && (!("date" in to) || ("date" in at && at.date === to.date))
  }
  // A day past tomorrow, which the "Pick day" button then names.
  const picked = () => {
    const on = day()
    return on !== undefined && on > tomorrow() ? on : undefined
  }
  const moveTo = (to: Task.Placement) => {
    if (isAt(to)) return
    // Read first: telling the queue can take this card away.
    const task = props.task
    props.onMove(to)
    decide({ task, to, today: props.today })
  }

  const meta = () => {
    const entry = plan().projects.find((entry) => entry.project.id === props.task.project)
    return [
      // Once decided, the buttons say where it went. The context is under Where.
      decided() ? undefined : since(props.task, props.today),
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

  const whenButton = (act: string, label: string, to: () => Task.Placement) => (
    <button class="big" data-act={act} aria-current={isAt(to()) ? "true" : undefined} onClick={() => moveTo(to())}>
      {label}
    </button>
  )
  const when = () => (
    <>
      {whenButton("today", "Today", () => Task.scheduled(props.today))}
      {whenButton("tomorrow", "Tomorrow", () => Task.scheduled(tomorrow()))}
      <DayPicker
        label={picked() === undefined ? "Pick day" : LocalDate.label(picked()!, props.today)}
        class="big"
        current={picked() !== undefined}
        today={props.today}
        min={tomorrow()}
        selected={day()}
        onPick={(day) => moveTo(Task.scheduled(day))}
      />
      {whenButton("backlog", "Backlog", () => Task.backlog)}
    </>
  )
  // Under the day buttons, as the answer for a task that can't be done yet.
  const waitButton = (wide = true) => (
    <button class="big" classList={{ wide }} data-act="wait" onClick={() => show(() => setMode("wait"))}>
      {wasWaiting ? "Still waiting" : "Waiting"}
    </button>
  )
  // Under the day buttons, so the context can be set before the day or after it.
  const where = () => (
    <div class="card-where" role="group" aria-label="Where">
      <span class="sheet-label">Where</span>
      <div class="chips scroll">
        <ContextChips task={props.task} />
      </div>
    </div>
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
        <span>{from}</span>
      </div>
      <h3 class="card-title">{props.task.title}</h3>
      <NotesField task={props.task} class="card-notes" placeholder="Add notes" />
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
            <Show when={wasWaiting}>
              <div class="question-row">
                <p class="question">Can you do it now?</p>
              </div>
            </Show>
            {/* First and biggest: finishing is the best way a card can go. */}
            <button class="big primary done" data-act="done" onClick={() => moveTo(Task.done(props.today))}>
              <span aria-hidden="true">✓</span> Done
            </button>
            <div class="grid">
              {when()}
              {waitButton(false)}
              <button class="big danger" data-act="drop" onClick={() => moveTo(Task.canceled)}>Drop</button>
            </div>
            {where()}
          </Match>
          <Match when={mode() === "wait"}>
            <div class="question-row">
              <p class="question">Check back when?</p>
            </div>
            <div class="grid">
              <CheckBack task={props.task} today={props.today} class="big" onPick={(day) => moveTo(Task.waiting(day))} />
            </div>
            {where()}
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
            <div class="grid">
              {when()}
              {waitButton()}
            </div>
            {where()}
          </Match>
        </Switch>
      </div>
      <Show
        when={!decided()}
        fallback={<button class="big primary next" data-act="next" onClick={props.onNext}>Next</button>}
      >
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
          <button class="skip" data-act="skip" onClick={props.onSkip}>Skip for now</button>
        </div>
      </Show>
    </div>
  )
}
