import { useAtomSet } from "@effect/atom-solid"
import { createSignal, For, type JSX, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { moveTask, renameTask } from "./atoms.ts"

export type Action = "today" | "tomorrow" | "pick" | "backlog" | "cancel"

const actionLabels: Record<Exclude<Action, "pick">, string> = {
  today: "Today",
  tomorrow: "Tomorrow",
  backlog: "Backlog",
  cancel: "Cancel"
}

export function TaskRow(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly actions: ReadonlyArray<Action>
  readonly meta?: string | undefined
  /** Show the actions without needing to open the row first. */
  readonly reviewing?: boolean
  /** Drag handle, shown at the row's end. */
  readonly handle?: JSX.Element
}) {
  const move = useAtomSet(() => moveTask)
  const rename = useAtomSet(() => renameTask)
  const [open, setOpen] = createSignal(false)
  const [editing, setEditing] = createSignal(false)

  const isDone = () => props.task.placement._tag === "Done"
  const showActions = () => props.reviewing === true || open()

  const placementFor = (action: Exclude<Action, "pick">): Task.Placement => {
    switch (action) {
      case "today":
        return Task.scheduled(props.today)
      case "tomorrow":
        return Task.scheduled(LocalDate.addDays(props.today, 1))
      case "backlog":
        return Task.backlog
      case "cancel":
        return Task.canceled
    }
  }

  const moveTo = (to: Task.Placement) => {
    setOpen(false)
    move({ id: props.task.id, to })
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

  return (
    <li class="task" classList={{ done: isDone(), open: showActions() }}>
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
          <Show when={props.meta !== undefined || props.task.deferrals > 0}>
            <span class="meta">
              {props.meta}
              <Show when={props.task.deferrals > 0}>
                <span class="badge" title="Times pushed to a later day">
                  pushed {props.task.deferrals}×
                </span>
              </Show>
            </span>
          </Show>
        </div>
        <Show when={props.reviewing !== true && props.actions.length > 0 && !isDone()}>
          <button
            class="more"
            aria-expanded={open()}
            aria-label={`Options for "${props.task.title}"`}
            onClick={() => setOpen(!open())}
          >
            ⋯
          </button>
        </Show>
        {props.handle}
      </div>
      <Show when={showActions() && !isDone()}>
        <div class="actions">
          <For each={props.actions}>
            {(action) =>
              action === "pick"
                ? (
                  <label class="chip pick">
                    Pick day…
                    <input
                      type="date"
                      min={LocalDate.addDays(props.today, 1)}
                      onChange={(e) => {
                        const date = e.currentTarget.value
                        if (date !== "") moveTo(Task.scheduled(LocalDate.LocalDate.make(date)))
                      }}
                    />
                  </label>
                )
                : (
                  <button class="chip" classList={{ danger: action === "cancel" }} onClick={() => moveTo(placementFor(action))}>
                    {actionLabels[action]}
                  </button>
                )}
          </For>
        </div>
      </Show>
    </li>
  )
}
