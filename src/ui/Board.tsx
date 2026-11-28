import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { type Accessor, createMemo, createSignal, For, onCleanup, onMount, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import * as TaskBook from "../domain/TaskBook.ts"
import { AddHere, AddWaiting } from "./AddTask.tsx"
import { contextFilterAtom, decideTask, reorderTask } from "./atoms.ts"
import { CheckBack } from "./CheckBack.tsx"
import { grip } from "./TaskList.tsx"
import { EachTask, TaskRow, whenLabel } from "./TaskRow.tsx"
import { useTodayLine } from "./TodayLine.tsx"

/** From this window width, Later lays its days out side by side. Narrower, they stay one list. */
const boardFrom = 960

/** Whether the window has room for the board. Follows the window as it's resized. */
export function useRoomForBoard(): Accessor<boolean> {
  const query = matchMedia(`(min-width: ${boardFrom}px)`)
  const [room, setRoom] = createSignal(query.matches)
  const follow = () => setRoom(query.matches)
  query.addEventListener("change", follow)
  onCleanup(() => query.removeEventListener("change", follow))
  return room
}

/** Days the board always has, today included. It goes on to the last day anything is planned for. */
const boardDays = 14

/** A list on the board: a day's, or the backlog or what's waiting. */
type ListId = LocalDate.LocalDate | "backlog" | "waiting"

const samePlace = (a: Task.Placement, b: Task.Placement) =>
  a._tag === b._tag && ("date" in a ? a.date : undefined) === ("date" in b ? b.date : undefined)

/**
 * Later's days side by side, starting with today, then the backlog and what's waiting. A task is dragged by its
 * handle to any day, the backlog, or waiting (which asks when to check back), or moved with the arrow keys on its
 * handle: up and down within a day, left and right between days. Moving a task to another list can be undone like
 * any decision; moving it within one is its order.
 */
export function Board(props: { readonly book: TaskBook.TaskBook; readonly today: LocalDate.LocalDate }) {
  const filter = useAtomValue(() => contextFilterAtom)
  const decide = useAtomSet(() => decideTask, { mode: "promiseExit" })
  const reorder = useAtomSet(() => reorderTask, { mode: "promiseExit" })
  const inContext = (tasks: ReadonlyArray<Task.Task>) =>
    filter() === undefined ? tasks : tasks.filter((task) => task.context === filter())

  const planned = createMemo(() => inContext(TaskBook.scheduledOn(props.book, props.today)))
  const finished = createMemo(() => TaskBook.doneOn(props.book, props.today))
  const line = useTodayLine(planned, finished)
  const ahead = createMemo(() => {
    const days = new Map<LocalDate.LocalDate, Array<Task.Task>>()
    for (const task of inContext(TaskBook.upcoming(props.book, props.today))) {
      if (task.placement._tag !== "Scheduled") continue
      const day = days.get(task.placement.date) ?? []
      day.push(task)
      days.set(task.placement.date, day)
    }
    return days
  })
  const days = createMemo(() => {
    const last = Math.max(0, ...[...ahead().keys()].map((day) => LocalDate.daysBetween(props.today, day)))
    return Array.from({ length: Math.max(boardDays, last + 1) }, (_, i) => LocalDate.addDays(props.today, i))
  })
  const backlog = createMemo(() => inContext(TaskBook.backlog(props.book)))
  const waiting = createMemo(() => inContext(TaskBook.waiting(props.book, props.today)))
  /** What a list shows, in order. A drop's index counts into this. */
  const listed = (list: ListId): ReadonlyArray<Task.Task> =>
    list === "backlog"
      ? backlog()
      : list === "waiting"
      ? waiting()
      : list === props.today
      ? line.shown()
      : ahead().get(list) ?? []
  // A task dropped on Waiting, until it's told when to check back.
  const [asking, setAsking] = createSignal<Task.Task>()

  /** Puts `task` in `list`, before what's at `index` there now (not counting the task itself). */
  const place = async (task: Task.Task, list: ListId, index: number) => {
    if (list === "waiting") {
      if (task.placement._tag !== "Waiting") setAsking(task)
      return
    }
    const to = list === "backlog" ? Task.backlog : Task.scheduled(list)
    const others = listed(list).filter((t) => t.id !== task.id)
    // Under the three while the rest of today is folded away is the end of what's folded.
    const after = list === props.today && line.folded() ? planned().filter((t) => t.id !== task.id) : others
    const anchor = index < others.length
      ? { anchor: others[index]!.id, side: "before" as const }
      : after.length > 0
      ? { anchor: after[after.length - 1]!.id, side: "after" as const }
      : undefined
    if (!samePlace(task.placement, to)) {
      const exit = await decide({ task, to, today: props.today })
      if (exit._tag === "Failure") return
    }
    if (anchor !== undefined) await reorder({ id: task.id, ...anchor })
  }

  let board!: HTMLDivElement
  let strip!: HTMLDivElement

  // The board fills the window down to the capture bar, and each column scrolls on its own, so every day's top stays
  // in view while a task is dragged between them. The backlog's column ends level with the days, above their scrollbar.
  onMount(() => {
    const fit = () => {
      board.style.setProperty("--board-top", `${board.getBoundingClientRect().top + window.scrollY}px`)
      board.style.setProperty("--days-scrollbar", `${strip.offsetHeight - strip.clientHeight}px`)
    }
    const observer = new ResizeObserver(fit)
    observer.observe(strip)
    window.addEventListener("resize", fit)
    onCleanup(() => {
      observer.disconnect()
      window.removeEventListener("resize", fit)
    })
  })

  // A row moved to another list is a new row, which shows up once the store has the move.
  const refocus = (id: Task.TaskId, tries = 10) =>
    requestAnimationFrame(() => {
      const handle = board.querySelector<HTMLElement>(`.handle[data-task="${id}"]`)
      if (handle === null) return tries > 0 && refocus(id, tries - 1)
      handle.focus()
      handle.scrollIntoView({ block: "nearest", inline: "nearest" })
    })

  const step = (task: Task.Task, list: ListId, e: KeyboardEvent) => {
    const tasks = listed(list)
    const at = tasks.findIndex((t) => t.id === task.id)
    if (e.key === "ArrowUp" || e.key === "ArrowDown") {
      e.preventDefault()
      const to = at + (e.key === "ArrowUp" ? -1 : 1)
      // What's waiting is in the order it comes back.
      if (list === "waiting" || to < 0 || to >= tasks.length) return
      reorder({ id: task.id, anchor: tasks[to]!.id, side: to < at ? "before" : "after" }).then(() => refocus(task.id))
    } else if (e.key === "ArrowLeft" || e.key === "ArrowRight") {
      if (list === "waiting") return
      e.preventDefault()
      const order: Array<ListId> = [...days(), "backlog"]
      const next = order[order.indexOf(list) + (e.key === "ArrowLeft" ? -1 : 1)]
      if (next !== undefined) place(task, next, at).then(() => refocus(task.id))
    }
  }

  // The row stays where it is, faded, while a copy follows the pointer and a line shows where it would land. Nothing
  // is written until it's dropped.
  const drag = (task: Task.Task, e: PointerEvent & { currentTarget: HTMLButtonElement }) => {
    if (e.button !== 0) return
    e.preventDefault()
    const handle = e.currentTarget
    const row = handle.closest<HTMLElement>(".task")!
    const start = row.getBoundingClientRect()
    const grab = { x: e.clientX - start.left, y: e.clientY - start.top }
    const ghost = row.cloneNode(true) as HTMLElement
    ghost.classList.add("drag-copy")
    ghost.style.width = `${start.width}px`
    ghost.querySelector("[data-task]")?.removeAttribute("data-task")
    const marker = document.createElement("div")
    marker.className = "drop-marker"
    let pointer = { x: e.clientX, y: e.clientY }
    let target: { list: ListId; index: number } | undefined
    let started = false
    let atEdgeSince: number | undefined
    let frame = 0

    // `reach` widens a box sideways, so half the gap between two columns counts as each one's.
    const within = (r: DOMRect, reach = 0) =>
      pointer.x >= r.left - reach && pointer.x <= r.right + reach && pointer.y >= r.top && pointer.y <= r.bottom
    const aim = () => {
      for (const over of board.querySelectorAll(".over")) over.classList.remove("over")
      marker.remove()
      target = undefined
      const origin = board.getBoundingClientRect()
      for (const list of board.querySelectorAll<HTMLElement>("[data-list]")) {
        const zone = list.closest<HTMLElement>("[data-zone]")!
        if (!within(zone.getBoundingClientRect(), 6)) continue
        // Scrolled past the edge of the strip or its column, a list is under whatever covers it there.
        const clip = zone.parentElement!.closest(".board-days, .col-body")
        if (clip !== null && !within(clip.getBoundingClientRect())) continue
        const id = list.dataset.list as ListId
        const rows = Array.from(list.querySelectorAll<HTMLElement>(":scope > .task")).filter((r) => r !== row)
        const index = rows.filter((r) => {
          const box = r.getBoundingClientRect()
          return box.top + box.height / 2 < pointer.y
        }).length
        zone.classList.add("over")
        target = { list: id, index }
        // Waiting goes by the day to check back, so where in it doesn't matter.
        if (id === "waiting") return
        const box = list.getBoundingClientRect()
        const y = index < rows.length
          ? rows[index]!.getBoundingClientRect().top
          : rows.length > 0
          ? rows[rows.length - 1]!.getBoundingClientRect().bottom
          : box.top + 4
        marker.style.left = `${box.left - origin.left}px`
        marker.style.top = `${y - origin.top}px`
        marker.style.width = `${box.width}px`
        board.append(marker)
        return
      }
    }
    // Resting the pointer at the strip's edge scrolls the days, and at a column's top or bottom scrolls the column.
    // The wait lets the pointer pass over the strip's edge on its way to the backlog.
    const scroll = () => {
      const edge = strip.getBoundingClientRect()
      const across = pointer.y < edge.top || pointer.y > edge.bottom
        ? 0
        : pointer.x >= edge.right - 44 && pointer.x <= edge.right
        ? 1
        : pointer.x <= edge.left + 44 && pointer.x >= edge.left
        ? -1
        : 0
      if (across === 0) atEdgeSince = undefined
      else atEdgeSince ??= performance.now()
      let moved = false
      if (across !== 0 && performance.now() - atEdgeSince! > 250) {
        const was = strip.scrollLeft
        strip.scrollLeft += across * 12
        moved ||= strip.scrollLeft !== was
      }
      for (const body of board.querySelectorAll<HTMLElement>(".col-body")) {
        const box = body.getBoundingClientRect()
        if (pointer.x < box.left || pointer.x > box.right) continue
        const down = pointer.y > box.bottom - 32 && pointer.y <= box.bottom
          ? 1
          : pointer.y < box.top + 32 && pointer.y >= box.top
          ? -1
          : 0
        if (down === 0) continue
        const was = body.scrollTop
        body.scrollTop += down * 8
        moved ||= body.scrollTop !== was
      }
      if (moved) aim()
      frame = requestAnimationFrame(scroll)
    }

    handle.setPointerCapture(e.pointerId)
    const listening = new AbortController()
    handle.addEventListener("pointermove", (e: PointerEvent) => {
      pointer = { x: e.clientX, y: e.clientY }
      if (!started) {
        if (Math.hypot(pointer.x - start.left - grab.x, pointer.y - start.top - grab.y) < 4) return
        started = true
        board.append(ghost)
        row.classList.add("lifted")
        board.classList.add("sorting")
        frame = requestAnimationFrame(scroll)
      }
      const origin = board.getBoundingClientRect()
      ghost.style.left = `${pointer.x - origin.left - grab.x}px`
      ghost.style.top = `${pointer.y - origin.top - grab.y}px`
      aim()
    }, { signal: listening.signal })
    const finish = (drop: boolean) => () => {
      listening.abort()
      cancelAnimationFrame(frame)
      ghost.remove()
      marker.remove()
      row.classList.remove("lifted")
      board.classList.remove("sorting")
      for (const over of board.querySelectorAll(".over")) over.classList.remove("over")
      if (drop && started && target !== undefined) place(task, target.list, target.index)
    }
    handle.addEventListener("pointerup", finish(true), { signal: listening.signal })
    handle.addEventListener("pointercancel", finish(false), { signal: listening.signal })
    handle.addEventListener("lostpointercapture", finish(false), { signal: listening.signal })
    window.addEventListener("keydown", (e) => e.key === "Escape" && finish(false)(), { signal: listening.signal })
  }

  const row = (task: Accessor<Task.Task>, list: ListId) => (
    <TaskRow
      task={task()}
      today={props.today}
      meta={list === "waiting" ? whenLabel(task(), props.today) : undefined}
      handle={
        <button
          class="handle"
          data-task={task().id}
          aria-label={`Move "${task().title}"`}
          title="Drag to another day, or use the arrow keys"
          onPointerDown={(e) => drag(task(), e)}
          onKeyDown={(e) => step(task(), list, e)}
        >
          {grip()}
        </button>
      }
    />
  )

  const column = (day: LocalDate.LocalDate) => {
    const isToday = day === props.today
    const tasks = () => listed(day)
    const count = () => (isToday ? planned() : tasks()).length
    return (
      <section class="col" classList={{ today: isToday }} data-zone aria-label={LocalDate.label(day, props.today)}>
        <h2 class="col-head">
          <span>{LocalDate.label(day, props.today)}</span>
          {/* Past a week, the label is already the date. */}
          <Show when={LocalDate.daysBetween(props.today, day) < 7}>
            <span class="date">{LocalDate.display(day, { month: "short", day: "numeric" })}</span>
          </Show>
          <span class="n">{count() || ""}</span>
        </h2>
        <div class="col-body">
          <Show when={isToday && line.split() && line.places() === 0 && planned().length > 0}>
            <p class="hint">Your three are done.</p>
          </Show>
          <ul class="list" data-list={day}>
            <EachTask
              tasks={tasks()}
              fallback={
                <li class="slot-empty">
                  {filter() !== undefined && isToday ? `Nothing for @${filter()} today.` : "Nothing planned"}
                </li>
              }
            >
              {(task, index) => (
                <>
                  <Show when={isToday && line.lineAt() === index()}>
                    <li class="line">{line.toggle()}</li>
                  </Show>
                  {row(task, day)}
                </>
              )}
            </EachTask>
          </ul>
          <Show when={isToday && line.folded()}>{line.toggle()}</Show>
          {/* Narrowed to a context, what's added here gets it, so it stays in view. */}
          <AddHere
            placeholder={`Add to ${LocalDate.label(day, props.today)}`}
            placement={Task.scheduled(day)}
            context={filter()}
            before={isToday ? line.landing : undefined}
            onAdded={isToday ? line.reveal : undefined}
          />
          <Show when={isToday && finished().length > 0}>
            <h3 class="subtle done-heading">Done today <span class="n">{finished().length}</span></h3>
            <ul class="list">
              <EachTask tasks={finished()}>{(task) => <TaskRow task={task()} today={props.today} />}</EachTask>
            </ul>
          </Show>
        </div>
      </section>
    )
  }

  return (
    <div class="board" ref={board}>
      <div class="board-days" ref={strip}>
        <For each={days()}>{column}</For>
      </div>
      <div class="col rail">
        <div class="col-body">
          <section class="rail-section" data-zone aria-labelledby="board-backlog">
            <h2 class="day-heading" id="board-backlog">Backlog <span class="n">{backlog().length}</span></h2>
            <ul class="list" data-list="backlog">
              <EachTask tasks={backlog()} fallback={<li class="slot-empty">Nothing in the backlog</li>}>
                {(task) => row(task, "backlog")}
              </EachTask>
            </ul>
            <AddHere placeholder="Add to Backlog" placement={Task.backlog} context={filter()} />
          </section>
          <section class="rail-section" data-zone aria-labelledby="board-waiting">
            <h2 class="day-heading" id="board-waiting">Waiting <span class="n">{waiting().length}</span></h2>
            <Show when={asking()}>
              {(task) => (
                <div class="prompt" ref={(el) => requestAnimationFrame(() => el.scrollIntoView({ block: "nearest" }))}>
                  <p class="question">Check back when?</p>
                  <p class="hint">“{task().title}” stays off every day until then.</p>
                  <div class="chips">
                    <CheckBack
                      task={task()}
                      today={props.today}
                      class="chip"
                      onPick={(day) => {
                        // Read before the question closes, which takes `task` with it.
                        const waits = task()
                        setAsking(undefined)
                        decide({ task: waits, to: Task.waiting(day), today: props.today })
                      }}
                    />
                    <button class="chip" onClick={() => setAsking(undefined)}>Cancel</button>
                  </div>
                </div>
              )}
            </Show>
            <ul class="list" data-list="waiting">
              <EachTask tasks={waiting()} fallback={<li class="slot-empty">Nothing waiting</li>}>
                {(task) => row(task, "waiting")}
              </EachTask>
            </ul>
            <AddWaiting today={props.today} context={filter()} />
          </section>
        </div>
      </div>
    </div>
  )
}
