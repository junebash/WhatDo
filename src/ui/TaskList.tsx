import { useAtomSet } from "@effect/atom-solid"
import { createComputed, createSignal, type JSX, on, Show } from "solid-js"
import type * as LocalDate from "../domain/LocalDate.ts"
import type * as Task from "../domain/Task.ts"
import { reorderTask } from "./atoms.ts"
import { EachTask, TaskRow } from "./TaskRow.tsx"

/** The dots on a drag handle. */
export const grip = () => (
  <svg width="10" height="16" viewBox="0 0 10 16" fill="currentColor" aria-hidden="true">
    <circle cx="2" cy="2" r="1.5" />
    <circle cx="8" cy="2" r="1.5" />
    <circle cx="2" cy="8" r="1.5" />
    <circle cx="8" cy="8" r="1.5" />
    <circle cx="2" cy="14" r="1.5" />
    <circle cx="8" cy="14" r="1.5" />
  </svg>
)

/** Tasks the user can rearrange by dragging a row's handle, or with the arrow keys on a focused handle. */
export function TaskList(props: {
  readonly tasks: ReadonlyArray<Task.Task>
  readonly today: LocalDate.LocalDate
  readonly meta?: (task: Task.Task) => string | undefined
  /** Every task here is a step of one project, listed under its name. */
  readonly inProject?: boolean
  /** These come after today, so each row offers to pull its task into today. */
  readonly pull?: boolean
  readonly fallback?: JSX.Element
  /** Where a line goes in the list: before the task at this index. A task is dragged across it like any row. */
  readonly lineAt?: number | undefined
  /** What the line says. */
  readonly lineLabel?: JSX.Element
  /** Somewhere above the list a task can be dropped, such as Today's Now card. Arrow up on the first handle goes there. */
  readonly dropOn?: { readonly target: () => HTMLElement | undefined; readonly onDrop: (task: Task.Task) => void }
}) {
  const reorder = useAtomSet(() => reorderTask, { mode: "promiseExit" })
  // The order just dropped, shown right away until the store's update replaces `tasks` (or the write fails).
  const [dropped, setDropped] = createSignal<ReadonlyArray<Task.Task>>()
  createComputed(on(() => props.tasks, () => setDropped(undefined)))
  const shown = () => dropped() ?? props.tasks
  let list!: HTMLUListElement

  const place = async (from: number, to: number) => {
    const tasks = shown()
    const task = tasks[from]!
    const anchor = tasks[to]!
    const next = tasks.filter((t) => t !== task)
    next.splice(to, 0, task)
    setDropped(next)
    const exit = await reorder({ id: task.id, anchor: anchor.id, side: to > from ? "after" : "before" })
    if (exit._tag === "Failure") setDropped(undefined)
  }

  const step = (index: number, by: number) => {
    const to = index + by
    if (to < 0 || to >= shown().length) return
    const id = shown()[index]!.id
    place(index, to)
    // Moving the row's node drops its focus.
    queueMicrotask(() => list.querySelector<HTMLElement>(`[data-task="${id}"]`)?.focus())
  }

  // Rows other than the dragged one slide out of its way; nothing is written until it's dropped.
  const drag = (index: number, e: PointerEvent & { currentTarget: HTMLButtonElement }) => {
    if (e.button !== 0) return
    e.preventDefault()
    const handle = e.currentTarget
    const rows = Array.from(list.querySelectorAll<HTMLElement>(":scope > .task"))
    const line = list.querySelector<HTMLElement>(":scope > .line")
    const lineAt = props.lineAt ?? 0
    const row = rows[index]!
    const rects = rows.map((r) => r.getBoundingClientRect())
    const home = rects[index]!
    const target = props.dropOn?.target()
    const area = target?.getBoundingClientRect()
    const min = (area?.top ?? rects[0]!.top) - home.top
    const max = rects[rects.length - 1]!.bottom - home.bottom
    const startY = e.clientY
    let to = index
    let over = false

    handle.setPointerCapture(e.pointerId)
    list.classList.add("sorting")
    row.classList.add("dragging")

    const listening = new AbortController()
    handle.addEventListener("pointermove", (e: PointerEvent) => {
      const dy = Math.min(max, Math.max(min, e.clientY - startY))
      row.style.transform = `translateY(${dy}px)`
      // A row is passed once the dragged row's leading edge crosses its middle. Comparing centers instead never
      // passes the last row: the drag stops with the centers level, so a strict comparison can't succeed.
      const middle = (r: DOMRect) => r.top + r.height / 2
      const below = rects.filter((r, i) => i > index && home.bottom + dy > middle(r)).length
      const above = rects.filter((r, i) => i < index && home.top + dy < middle(r)).length
      // Over the drop target, the rows stay where they are: the task leaves the list.
      over = area !== undefined && home.top + dy < area.bottom - 12
      target?.classList.toggle("over", over)
      to = over ? index : index + below - above
      rows.forEach((other, i) => {
        if (i === index) return
        const shift = i > index && i <= to ? -home.height : i < index && i >= to ? home.height : 0
        other.style.transform = shift === 0 ? "" : `translateY(${shift}px)`
      })
      // The line moves out of the way like a row, when the dragged row crosses it.
      if (line !== null) {
        const shift = index >= lineAt && to < lineAt ? home.height : index < lineAt && to >= lineAt ? -home.height : 0
        line.style.transform = shift === 0 ? "" : `translateY(${shift}px)`
      }
    }, { signal: listening.signal })
    const finish = (drop: boolean) => () => {
      listening.abort()
      // Without the transition first, clearing the offsets would animate rows back before they reorder.
      list.classList.remove("sorting")
      row.classList.remove("dragging")
      target?.classList.remove("over")
      for (const r of rows) r.style.transform = ""
      if (line !== null) line.style.transform = ""
      if (drop && over) props.dropOn!.onDrop(shown()[index]!)
      else if (drop && to !== index) place(index, to)
    }
    handle.addEventListener("pointerup", finish(true), { signal: listening.signal })
    handle.addEventListener("pointercancel", finish(false), { signal: listening.signal })
  }

  return (
    <ul class="list" ref={list}>
      <EachTask tasks={shown()} fallback={props.fallback}>
        {(task, index) => (
          <>
            <Show when={props.lineAt === index()}>
              <li class="line">{props.lineLabel}</li>
            </Show>
            <TaskRow
              task={task()}
              today={props.today}
              meta={props.meta?.(task())}
              inProject={props.inProject}
              pull={props.pull}
              handle={
                <Show when={shown().length > 1 || props.dropOn !== undefined}>
                  <button
                    class="handle"
                    data-task={task().id}
                    aria-label={`Reorder "${task().title}"`}
                    title="Drag to reorder, or use the arrow keys"
                    onPointerDown={(e) => drag(index(), e)}
                    onKeyDown={(e) => {
                      const by = e.key === "ArrowUp" ? -1 : e.key === "ArrowDown" ? 1 : 0
                      if (by === 0) return
                      e.preventDefault()
                      if (by < 0 && index() === 0 && props.dropOn !== undefined) props.dropOn.onDrop(task())
                      else step(index(), by)
                    }}
                  >
                    {grip()}
                  </button>
                </Show>
              }
            />
          </>
        )}
      </EachTask>
    </ul>
  )
}
