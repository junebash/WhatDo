import { Effect } from "effect"
import * as LocalDate from "../domain/LocalDate.ts"
import type { Placement, Task, TaskNotFound } from "../domain/Task.ts"
import { type InvalidNotes, type InvalidTitle, type StorageError, TaskStore } from "../store/TaskStore.ts"

/** A change just made while sorting: what to say about it, and what takes it back. */
export interface Decision {
  readonly text: string
  readonly undo: Effect.Effect<void, TaskNotFound | StorageError>
}

type Failure = TaskNotFound | StorageError

// Cut short, so what happened to the task stays in view after a long title.
const brief = (title: string) => (title.length > 48 ? `${title.slice(0, 47).trimEnd()}…` : title)

// All of them or none: when one can't be moved, the ones that were go back, so trying again starts from the same pile.
const moveAll = (tasks: ReadonlyArray<Task>, to: Placement) =>
  Effect.gen(function*() {
    const store = yield* TaskStore
    const moved: Array<Task> = []
    const putBack = Effect.suspend(() =>
      Effect.forEach(moved, (task) => store.undoMove(task), { discard: true })
    )
    yield* Effect.forEach(tasks, (task) => Effect.map(store.move(task.id, to), () => moved.push(task)), {
      discard: true
    }).pipe(Effect.tapError(() => Effect.ignore(putBack)))
    return putBack
  })

/** When a waiting task comes back, for a day from today on: "Check back tomorrow", "Check back Saturday". */
export const checkBackLabel = (date: LocalDate.LocalDate, today: LocalDate.LocalDate): string => {
  const day = LocalDate.label(date, today)
  return `Check back ${LocalDate.daysBetween(today, date) <= 1 ? day.toLowerCase() : day}`
}

/** Moves a task. Undo puts it back as it was. */
export const decide = (
  task: Task,
  to: Placement,
  today: LocalDate.LocalDate
): Effect.Effect<Decision, Failure, TaskStore> => {
  const title = brief(task.title)
  const text = to._tag === "Done"
    ? `Done: ${title}`
    : to._tag === "Canceled"
    ? `Dropped ${title}`
    : to._tag === "Waiting"
    ? `${title} → ${checkBackLabel(to.date, today)}`
    : `${title} → ${to._tag === "Scheduled" ? LocalDate.label(to.date, today) : to._tag}`
  return Effect.map(moveAll([task], to), (undo) => ({ text, undo }))
}

/** Clears a pile in one go. Undo puts every task back where it was. */
export const allToBacklog = (tasks: ReadonlyArray<Task>): Effect.Effect<Decision, Failure, TaskStore> =>
  Effect.map(moveAll(tasks, { _tag: "Backlog" }), (undo) => ({ text: `${tasks.length} moved to Backlog`, undo }))

/** Passes over a task. It stays where it is, and the count of how often that happened goes up. */
export const skip = (task: Task): Effect.Effect<Decision, Failure, TaskStore> =>
  Effect.gen(function*() {
    const store = yield* TaskStore
    yield* store.skip(task.id)
    return {
      text: `Skipped ${brief(task.title)}. It stays ${task.placement._tag === "Inbox" ? "in the inbox" : "here"}.`,
      undo: store.undoSkip(task.id)
    }
  })

const counted = ["None", "One", "Two", "Three"]

/** Puts the tasks of `list` in the order `next`. Undo puts back the old order. */
const rearrange = (
  list: ReadonlyArray<Task>,
  next: ReadonlyArray<Task>,
  text: string
): Effect.Effect<Decision, Failure, TaskStore> =>
  Effect.gen(function*() {
    const store = yield* TaskStore
    // Each task right after the one before it, so they follow each other from where the first one is.
    const arrange = (order: ReadonlyArray<Task>) =>
      Effect.forEach(order.slice(1), (task, i) => store.reorder(task.id, order[i]!.id, "after"), { discard: true })
    yield* arrange(next)
    return { text, undo: arrange(list) }
  })

const without = (list: ReadonlyArray<Task>, task: Task) => list.filter((other) => other.id !== task.id)

/** Puts the tasks picked as the ones that matter at the top of `list`, in the order picked. Undo puts back the old order. */
export const putFirst = (picks: ReadonlyArray<Task>, list: ReadonlyArray<Task>) => {
  const picked = new Set(picks.map((task) => task.id))
  return rearrange(
    list,
    [...picks, ...list.filter((task) => !picked.has(task.id))],
    `${counted[picks.length] ?? picks.length} picked. The rest wait under “If there's time”.`
  )
}

/** Puts a task first in `list`, where Today's Now card takes it from. Undo puts back the old order. */
export const putUpNow = (task: Task, list: ReadonlyArray<Task>) =>
  rearrange(list, [task, ...without(list, task)], `Up now: ${brief(task.title)}`)

/** Moves the task first in `list` down to index `at`, so another is up now. Undo puts back the old order. */
export const putLaterToday = (list: ReadonlyArray<Task>, at: number) => {
  const [task, ...rest] = list
  const next = [...rest.slice(0, at), task!, ...rest.slice(at)]
  return rearrange(list, next, `${brief(task!.title)} moved down. Up now: ${brief(next[0]!.title)}`)
}

/** Writes a first step at the top of a task's notes, where its row and the Now card show it. Undo puts back its notes. */
export const addFirstStep = (
  task: Task,
  step: string
): Effect.Effect<Decision, Failure | InvalidNotes, TaskStore> =>
  Effect.gen(function*() {
    const store = yield* TaskStore
    const first = step.trim()
    yield* store.setNotes(task.id, task.notes === undefined ? first : `${first}\n${task.notes}`)
    return {
      text: `First step: ${brief(first)}`,
      // The notes it had were valid, so writing them back can't fail on their account.
      undo: store.setNotes(task.id, task.notes ?? "").pipe(Effect.catchTag("InvalidNotes", Effect.die))
    }
  })

/**
 * Rewrites a task as the first thing to physically do. The task starts over: how long the old title was put off
 * and how often it was skipped don't describe the new one. With `keepAsProject`, the old title becomes a project
 * and the task its first step.
 */
export const rewriteAsFirstStep = (
  task: Task,
  title: string,
  keepAsProject: boolean
): Effect.Effect<void, Failure | InvalidTitle, TaskStore> =>
  Effect.gen(function*() {
    const store = yield* TaskStore
    yield* store.rename(task.id, title)
    yield* store.restart(task.id)
    if (keepAsProject) yield* store.setProject(task.id, yield* store.createProject(task.title))
  })
