import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { type Accessor, createMemo, For, type JSX, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { decideTask, moveTask, openTaskAtom, planAtom } from "./atoms.ts"
import { checkBackLabel } from "./sorting.ts"

/** Where an open task sits, for lists that mix days and the backlog. */
export const whenLabel = (task: Task.Task, today: LocalDate.LocalDate): string | undefined =>
  task.placement._tag === "Scheduled"
    ? LocalDate.label(task.placement.date, today)
    : task.placement._tag === "Backlog"
    ? "Backlog"
    : task.placement._tag === "Inbox"
    ? "Inbox"
    : task.placement._tag === "Waiting"
    ? checkBackLabel(task.placement.date, today)
    : undefined

/** Being put off gets a mention once it has lasted this many days. */
export const putOffFromDays = 7

export const putOffLabel = (task: Task.Task, today: LocalDate.LocalDate): string | undefined => {
  const days = Task.daysPutOff(task, today)
  return days >= putOffFromDays ? `put off ${days} days` : undefined
}

/** The first line of a task's notes, or undefined without any. */
const firstLine = (task: Task.Task): string | undefined => task.notes?.split("\n", 1)[0]

export const skippedLabel = (task: Task.Task): string | undefined =>
  task.skips > 0 ? `skipped ${task.skips}×` : undefined

/**
 * Lists tasks by id, so a row keeps its place in the page (and the focus) when its task changes: every change to a
 * task makes a new object, which `For` alone would take for a different row.
 */
export function EachTask(props: {
  readonly tasks: ReadonlyArray<Task.Task>
  readonly fallback?: JSX.Element
  readonly children: (task: Accessor<Task.Task>, index: Accessor<number>) => JSX.Element
}) {
  return (
    <For each={props.tasks.map((task) => task.id)} fallback={props.fallback}>
      {(id, index) => {
        // A task that just left the list is still read once more before its row goes.
        const task = createMemo<Task.Task | undefined>((last) => props.tasks.find((task) => task.id === id) ?? last)
        return props.children(() => task()!, index)
      }}
    </For>
  )
}

/**
 * One task in a list: a checkbox to finish it, and the rest of the row to open its sheet, where everything else
 * about it is changed.
 */
export function TaskRow(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly meta?: string | undefined
  /** Listed under its project, so the project isn't named again. */
  readonly inProject?: boolean | undefined
  /** Listed among what comes after today, so the row offers to pull the task into today in one tap. */
  readonly pull?: boolean | undefined
  /** Drag handle, shown at the row's end. */
  readonly handle?: JSX.Element
}) {
  const move = useAtomSet(() => moveTask)
  const decide = useAtomSet(() => decideTask)
  const open = useAtomSet(() => openTaskAtom)
  const plan = useAtomValue(() => planAtom)

  const isDone = () => props.task.placement._tag === "Done"
  const isToday = () => props.task.placement._tag === "Scheduled" && props.task.placement.date === props.today

  const project = () => plan().projects.find((entry) => entry.project.id === props.task.project)
  const isNext = () => project()?.steps[0]?.id === props.task.id
  const projectBadge = () => {
    const entry = project()
    if (entry === undefined) return undefined
    if (props.inProject === true) return isNext() ? "Next action" : undefined
    return isNext() ? `Next for ${entry.project.name}` : entry.project.name
  }

  // Finishing or pulling a task takes it out of the list in front of the user, so both can be undone. Unchecking
  // one finished today needs no undo: it goes back on today, next to the checkbox that brought it there. One finished
  // on a day gone by goes to the Backlog, not back on that day where it would wait as a leftover, and can be undone.
  const toggleDone = () => {
    const placement = props.task.placement
    if (placement._tag !== "Done") decide({ task: props.task, to: Task.done(props.today), today: props.today })
    else if (placement.date < props.today) decide({ task: props.task, to: Task.backlog, today: props.today })
    else move({ id: props.task.id, to: Task.scheduled(placement.date) })
  }

  return (
    <li class="task" classList={{ done: isDone() }}>
      {/* The label is the tap target; the box alone is too small for a thumb. */}
      <label class="check-hit">
        <input
          type="checkbox"
          class="check"
          checked={isDone()}
          onChange={toggleDone}
          aria-label={isDone() ? `Mark "${props.task.title}" not done` : `Mark "${props.task.title}" done`}
        />
      </label>
      <button class="task-body" aria-haspopup="dialog" onClick={() => open(props.task.id)}>
        <span class="title">{props.task.title}</span>
        <Show when={firstLine(props.task)}>{(line) => <span class="notes-line">{line()}</span>}</Show>
        <span class="meta">
          <Show when={props.meta}>
            <span>{props.meta}</span>
          </Show>
          <Show when={props.task.context}>
            <span>@{props.task.context}</span>
          </Show>
          <Show when={projectBadge()}>
            <span class="badge" classList={{ next: isNext() }}>{projectBadge()}</span>
          </Show>
          <Show when={putOffLabel(props.task, props.today)}>
            {(label) => <span class="badge" title="Since the first day it was planned for">{label()}</span>}
          </Show>
          <Show when={!isDone() && skippedLabel(props.task)}>
            {(label) => <span class="badge" title="Times skipped while sorting">{label()}</span>}
          </Show>
        </span>
      </button>
      <Show when={props.pull === true && !isDone() && !isToday()}>
        <button
          class="chip pull"
          aria-label={`Do "${props.task.title}" today`}
          onClick={() => decide({ task: props.task, to: Task.scheduled(props.today), today: props.today })}
        >
          {/* What a waiting task is pulled in by: it no longer has to wait. */}
          {props.task.placement._tag === "Waiting" ? "Ready" : "Today"}
        </button>
      </Show>
      {props.handle}
    </li>
  )
}
