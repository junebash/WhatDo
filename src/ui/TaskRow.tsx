import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { type Accessor, createMemo, createSignal, For, type JSX, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { decideTask, moveTask, planAtom, renameTask, reorderTask } from "./atoms.ts"
import { DayPicker } from "./DayPicker.tsx"
import { ContextChips, ProjectChips } from "./TagChips.tsx"

type Group = "where" | "project" | "when"

/** Where an open task sits, for lists that mix days and the backlog. */
export const whenLabel = (task: Task.Task, today: LocalDate.LocalDate): string | undefined =>
  task.placement._tag === "Scheduled"
    ? LocalDate.label(task.placement.date, today)
    : task.placement._tag === "Backlog"
    ? "Backlog"
    : task.placement._tag === "Inbox"
    ? "Inbox"
    : undefined

/** Being put off gets a mention once it has lasted this many days. */
const putOffFromDays = 7

export const putOffLabel = (task: Task.Task, today: LocalDate.LocalDate): string | undefined => {
  const days = Task.daysPutOff(task, today)
  return days >= putOffFromDays ? `put off ${days} days` : undefined
}

export const skippedLabel = (task: Task.Task): string | undefined =>
  task.skips > 0 ? `skipped ${task.skips}×` : undefined

/**
 * Lists tasks by id, so a row keeps what it's showing (its chips, a rename under way, focus) when its task
 * changes: every change to a task makes a new object, which `For` alone would take for a different row.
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

export function TaskRow(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly meta?: string | undefined
  /** In a pile being sorted: ⋯ offers only where the task goes, and every choice can be taken back with Undo. */
  readonly deciding?: boolean | undefined
  /** Listed under its project, so the project isn't named again. */
  readonly inProject?: boolean | undefined
  /** Drag handle, shown at the row's end. */
  readonly handle?: JSX.Element
}) {
  const move = useAtomSet(() => moveTask)
  const decide = useAtomSet(() => decideTask)
  const rename = useAtomSet(() => renameTask)
  const reorder = useAtomSet(() => reorderTask)
  const plan = useAtomValue(() => planAtom)
  const [open, setOpen] = createSignal(false)
  const [editing, setEditing] = createSignal(false)
  let more: HTMLButtonElement | undefined
  let actions: HTMLDivElement | undefined

  const isDone = () => props.task.placement._tag === "Done"
  const shows = (group: Group) => !isDone() && open() && (props.deciding !== true || group === "when")
  const isOn = (date: LocalDate.LocalDate) =>
    props.task.placement._tag === "Scheduled" && props.task.placement.date === date
  const tomorrow = () => LocalDate.addDays(props.today, 1)

  const project = () => plan().projects.find((entry) => entry.project.id === props.task.project)
  const next = () => project()?.steps[0]
  const isNext = () => next()?.id === props.task.id
  const projectBadge = () => {
    const entry = project()
    if (entry === undefined) return undefined
    if (props.inProject === true) return isNext() ? "Next action" : undefined
    return isNext() ? `Next for ${entry.project.name}` : entry.project.name
  }

  // Dropping takes a task out of every view, so it always comes with a way back.
  const moveTo = (to: Task.Placement) => {
    // Closing takes the chips away; the focus one of them had goes back to the button that opened them.
    if (actions?.contains(document.activeElement)) more?.focus()
    setOpen(false)
    if (props.deciding === true || to._tag === "Canceled") decide({ task: props.task, to, today: props.today })
    else move({ id: props.task.id, to })
  }

  // Unchecking puts the task back on the day it was finished.
  const toggleDone = () => {
    const placement = props.task.placement
    moveTo(placement._tag === "Done" ? Task.scheduled(placement.date) : Task.done(props.today))
  }

  const commitTitle = (input: HTMLInputElement) => {
    setEditing(false)
    const title = input.value.trim()
    if (title !== "" && title !== props.task.title) rename({ id: props.task.id, title })
  }

  // Labels tell the groups apart; in a pile being sorted there is only the one.
  const group = (name: Group, label: string, chips: () => JSX.Element) => (
    <Show when={shows(name)}>
      <div role="group" aria-label={label}>
        <Show when={props.deciding !== true}>
          <span class="chips-label">{label}</span>
        </Show>
        <div class="chips">{chips()}</div>
      </div>
    </Show>
  )

  return (
    <li class="task" classList={{ done: isDone(), open: shows("where") || shows("when") }}>
      <div class="task-main">
        <input
          type="checkbox"
          class="check"
          checked={isDone()}
          onChange={toggleDone}
          aria-label={isDone() ? `Mark "${props.task.title}" not done` : `Mark "${props.task.title}" done`}
        />
        <div class="task-text">
          <Show
            when={editing()}
            fallback={
              <button class="title" onClick={() => setEditing(true)} title="Rename">
                {props.task.title}
              </button>
            }
          >
            <input
              class="title-input"
              value={props.task.title}
              ref={(el) => queueMicrotask(() => el.select())}
              onKeyDown={(e) => {
                if (e.key === "Enter") commitTitle(e.currentTarget)
                if (e.key === "Escape") setEditing(false)
              }}
              onBlur={(e) => commitTitle(e.currentTarget)}
            />
          </Show>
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
        </div>
        <Show when={!isDone()}>
          <button
            class="more"
            ref={more}
            aria-expanded={open()}
            aria-label={`Options for "${props.task.title}"`}
            onClick={() => setOpen(!open())}
          >
            ⋯
          </button>
        </Show>
        {props.handle}
      </div>
      <Show when={shows("where") || shows("when")}>
        <div class="actions" ref={actions}>
          {group("where", "Where", () => <ContextChips task={props.task} />)}
          {group("project", "Project", () => <ProjectChips task={props.task} />)}
          {group("when", "When", () => (
            <>
              <Show when={!isOn(props.today)}>
                <button class="chip" onClick={() => moveTo(Task.scheduled(props.today))}>Today</button>
              </Show>
              <Show when={!isOn(tomorrow())}>
                <button class="chip" onClick={() => moveTo(Task.scheduled(tomorrow()))}>Tomorrow</button>
              </Show>
              <DayPicker
                label="Pick day…"
                today={props.today}
                min={tomorrow()}
                selected={props.task.placement._tag === "Scheduled" ? props.task.placement.date : undefined}
                onPick={(day) => moveTo(Task.scheduled(day))}
              />
              <Show when={props.task.placement._tag !== "Backlog"}>
                <button class="chip" onClick={() => moveTo(Task.backlog)}>Backlog</button>
              </Show>
              <Show when={props.deciding !== true && !isNext() && next()}>
                {(next) => (
                  <button
                    class="chip"
                    onClick={() => reorder({ id: props.task.id, anchor: next().id, side: "before" })}
                  >
                    Make next action
                  </button>
                )}
              </Show>
              <button class="chip danger" onClick={() => moveTo(Task.canceled)}>Drop</button>
            </>
          ))}
        </div>
      </Show>
    </li>
  )
}
