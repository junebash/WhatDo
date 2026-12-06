import { Effect, Stream } from "effect"
import * as AsyncResult from "effect/reactivity/AsyncResult"
import * as Atom from "effect/reactivity/Atom"
import type { Context } from "../core/Context.ts"
import * as Routine from "../core/Routine.ts"
import * as LocalDate from "../core/LocalDate.ts"
import type { ProjectId } from "../core/Project.ts"
import type { Placement, Task, TaskId } from "../core/Task.ts"
import * as TaskBook from "../core/TaskBook.ts"
import * as Storage from "../store/Storage.ts"
import { TaskStore } from "../store/TaskStore.ts"
import * as Sorting from "./sorting.ts"

const runtime = Atom.runtime(Storage.app)

export const bookAtom = runtime
  .atom(Stream.unwrap(Effect.gen(function*() {
    return (yield* TaskStore).changes
  })))
  .pipe(Atom.keepAlive)

/** Today's date. Rolls over at local midnight, and re-checks whenever the app comes back to the foreground. */
export const todayAtom = Atom.readable((get) => {
  const now = new Date()
  const timer = setTimeout(() => get.refreshSelf(), LocalDate.millisUntilNextDay(now) + 1000)
  const onVisible = () => {
    if (document.visibilityState === "visible") get.refreshSelf()
  }
  document.addEventListener("visibilitychange", onVisible)
  get.addFinalizer(() => {
    clearTimeout(timer)
    document.removeEventListener("visibilitychange", onVisible)
  })
  return LocalDate.fromDate(now)
}).pipe(Atom.keepAlive)

/** What planning needs from the book, worked out once for every row and view that shows it. */
export const planAtom = Atom.make((get) => {
  const book = AsyncResult.getOrElse(get(bookAtom), () => TaskBook.empty)
  const today = get(todayAtom)
  return {
    leftovers: TaskBook.leftovers(book, today),
    checkBack: TaskBook.checkBack(book, today),
    inbox: TaskBook.inbox(book),
    projects: TaskBook.projects(book),
    /** Contexts offered when tagging: any used lately, so finishing the last errand doesn't forget @errands. */
    contexts: TaskBook.contexts(book, LocalDate.addDays(today, -30)),
    /** Contexts with something left to do, which are the ones worth filtering by. */
    activeContexts: TaskBook.contexts(book),
    /** Routines kept track of, each with where it stands today. */
    routines: TaskBook.routines(book).map((routine) => ({ routine, status: Routine.status(routine, today) }))
  }
})

const openRoutineIdAtom = Atom.make<Routine.RoutineId | undefined>(undefined)

/** The routine whose sheet is open, like `openTaskAtom`. */
export const openRoutineAtom = Atom.writable(
  (get) => {
    const id = get(openRoutineIdAtom)
    return id === undefined ? undefined : AsyncResult.getOrElse(get(bookAtom), () => TaskBook.empty).routines.get(id)
  },
  (ctx, id: Routine.RoutineId | undefined) => ctx.set(openRoutineIdAtom, id)
)

const openTaskIdAtom = Atom.make<TaskId | undefined>(undefined)

/**
 * The task whose sheet is open. Set to a task's id to open its sheet and to undefined to close it. Held here and
 * not by the row that was tapped, so the sheet stays open while what it changes moves that row to another list.
 */
export const openTaskAtom = Atom.writable(
  (get) => {
    const id = get(openTaskIdAtom)
    return id === undefined ? undefined : AsyncResult.getOrElse(get(bookAtom), () => TaskBook.empty).tasks.get(id)
  },
  (ctx, id: TaskId | undefined) => ctx.set(openTaskIdAtom, id)
)

const chosenContextAtom = Atom.make<Context | undefined>(undefined)

/** The context every place is narrowed to. Falls back to none once nothing open has it. */
export const contextFilterAtom = Atom.writable(
  (get) => {
    const chosen = get(chosenContextAtom)
    return chosen !== undefined && get(planAtom).activeContexts.includes(chosen) ? chosen : undefined
  },
  (ctx, context: Context | undefined) => ctx.set(chosenContextAtom, context)
)

/** Joins the signed-in account's tasks at launch; true when signed out, so sync has stopped. */
export const signedOutAtom = Atom.make(Storage.signedOut).pipe(Atom.keepAlive)

/** The most recent failure, for a dismissible notice. */
export const noticeAtom = Atom.make<string | undefined>(undefined)

/** What to tell the user about a failed change. */
export const failureMessage = (error: { readonly _tag: string; readonly message?: string }): string =>
  error._tag === "StorageError" ? "Couldn't save that change. Please try again." : error.message ?? error._tag

const reportFailure = (get: Atom.FnContext) => (error: { readonly _tag: string; readonly message?: string }) =>
  Effect.sync(() => get.set(noticeAtom, failureMessage(error)))

// Concurrent, so tapping two tasks quickly never interrupts the first write. Failures are shown by the add box that
// made the task, which is in view, unlike the notice at the top of the page.
export const addTask = runtime.fn(
  (input: {
    readonly title: string
    readonly placement: Placement
    readonly context?: Context | undefined
    readonly project?: ProjectId | undefined
    /** A task to put it right before, instead of last. */
    readonly before?: TaskId | undefined
  }) =>
    TaskStore.use((store) =>
      store.add(input.title, input.placement, input).pipe(
        // Once it's saved, a failed reorder only leaves it last: saying it wasn't saved would invite a duplicate.
        Effect.tap((id) =>
          input.before === undefined ? Effect.void : Effect.ignore(store.reorder(id, input.before, "before"))
        )
      )
    ),
  { concurrent: true }
)

export const setTaskContext = runtime.fn(
  (input: { readonly id: TaskId; readonly context: Context | undefined }, get) =>
    TaskStore.use((store) => store.setContext(input.id, input.context)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

// Kept alive: notes are saved as the sheet closes, which drops the sheet that asked.
export const setTaskNotes = runtime.fn(
  (input: { readonly id: TaskId; readonly notes: string }, get) =>
    TaskStore.use((store) => store.setNotes(input.id, input.notes)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const setTaskProject = runtime.fn(
  (input: { readonly id: TaskId; readonly project: ProjectId | undefined }, get) =>
    TaskStore.use((store) => store.setProject(input.id, input.project)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

/** Creates a project, and makes `task` its first step when given. */
export const startProject = runtime.fn(
  (input: { readonly name: string; readonly task?: TaskId }, get) =>
    Effect.gen(function*() {
      const store = yield* TaskStore
      const project = yield* store.createProject(input.name)
      if (input.task !== undefined) yield* store.setProject(input.task, project)
    }).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

export const closeProject = runtime.fn(
  (id: ProjectId, get) =>
    TaskStore.use((store) => store.closeProject(id)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

export const moveTask = runtime.fn(
  (input: { readonly id: TaskId; readonly to: Placement }, get) =>
    TaskStore.use((store) => store.move(input.id, input.to)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

export const reorderTask = runtime.fn(
  (input: { readonly id: TaskId; readonly anchor: TaskId; readonly side: "before" | "after" }, get) =>
    TaskStore.use((store) => store.reorder(input.id, input.anchor, input.side)).pipe(
      Effect.tapError(reportFailure(get))
    ),
  { concurrent: true }
)

// Kept alive like setTaskNotes: a title is saved as the sheet closes, which drops the sheet that asked.
export const renameTask = runtime.fn(
  (input: { readonly id: TaskId; readonly title: string }, get) =>
    TaskStore.use((store) => store.rename(input.id, input.title)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
).pipe(Atom.keepAlive)

/** The decision just made, which the capture bar shows for a few seconds with a way to take it back. */
export const decisionAtom = Atom.make<Sorting.Decision | undefined>(undefined).pipe(Atom.keepAlive)

const offerUndo = (get: Atom.FnContext) =>
<E extends { readonly _tag: string; readonly message?: string }>(
  made: Effect.Effect<Sorting.Decision, E, TaskStore>
) =>
  made.pipe(
    Effect.tap((decision) => Effect.sync(() => get.set(decisionAtom, decision))),
    Effect.tapError(reportFailure(get))
  )

// Those below are kept alive: the card or row that asks goes away as soon as its task changes, and an atom
// nothing listens to is dropped along with whatever it still had to do.

export const decideTask = runtime.fn(
  (input: { readonly task: Task; readonly to: Placement; readonly today: LocalDate.LocalDate }, get) =>
    offerUndo(get)(Sorting.decide(input.task, input.to, input.today)),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const sendAllToBacklog = runtime.fn(
  (tasks: ReadonlyArray<Task>, get) => offerUndo(get)(Sorting.allToBacklog(tasks)),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const skipTask = runtime.fn(
  (task: Task, get) => offerUndo(get)(Sorting.skip(task)),
  { concurrent: true }
).pipe(Atom.keepAlive)

/** Puts the tasks picked as the ones that matter first. Undo puts back the old order, then calls `onUndo`. */
export const putFirst = runtime.fn(
  (
    input: { readonly picks: ReadonlyArray<Task>; readonly list: ReadonlyArray<Task>; readonly onUndo: () => void },
    get
  ) =>
    offerUndo(get)(
      Effect.map(Sorting.putFirst(input.picks, input.list), (made) => ({
        ...made,
        undo: Effect.andThen(made.undo, Effect.sync(input.onUndo))
      }))
    ),
  { concurrent: true }
).pipe(Atom.keepAlive)

/** Puts a task of Today first, where the Now card takes it from. */
export const putUpNow = runtime.fn(
  (input: { readonly task: Task; readonly list: ReadonlyArray<Task> }, get) =>
    offerUndo(get)(Sorting.putUpNow(input.task, input.list)),
  { concurrent: true }
).pipe(Atom.keepAlive)

/** Moves the Now card's task down Today's list, to index `at`. */
export const putLaterToday = runtime.fn(
  (input: { readonly list: ReadonlyArray<Task>; readonly at: number }, get) =>
    offerUndo(get)(Sorting.putLaterToday(input.list, input.at)),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const addFirstStep = runtime.fn(
  (input: { readonly task: Task; readonly step: string }, get) =>
    offerUndo(get)(Sorting.addFirstStep(input.task, input.step)),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const undoDecision = runtime.fn(
  (decision: Sorting.Decision, get) => decision.undo.pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

export const rewriteAsFirstStep = runtime.fn(
  (input: { readonly task: Task; readonly title: string; readonly keepAsProject: boolean }, get) =>
    Sorting.rewriteAsFirstStep(input.task, input.title, input.keepAsProject).pipe(
      Effect.tapError(reportFailure(get))
    ),
  { concurrent: true }
)

export const addRoutine = runtime.fn(
  (name: string) => TaskStore.use((store) => store.addRoutine(name)),
  { concurrent: true }
)

// Kept alive like renameTask: a name is saved as the sheet closes.
export const renameRoutine = runtime.fn(
  (input: { readonly id: Routine.RoutineId; readonly name: string }, get) =>
    TaskStore.use((store) => store.renameRoutine(input.id, input.name)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const setRhythm = runtime.fn(
  (input: { readonly id: Routine.RoutineId; readonly rhythm: Routine.Rhythm | undefined }, get) =>
    TaskStore.use((store) => store.setRhythm(input.id, input.rhythm)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

/** Puts a routine on Today for `date`, that day only, or with `undefined` takes it back off. */
export const planRoutine = runtime.fn(
  (input: { readonly id: Routine.RoutineId; readonly date: LocalDate.LocalDate | undefined }, get) =>
    TaskStore.use((store) => store.planRoutine(input.id, input.date)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)

/** Logs a routine on `date`, or takes the day back off with `done` false. Undo does the opposite. */
export const logRoutine = runtime.fn(
  (input: { readonly routine: Routine.Routine; readonly date: LocalDate.LocalDate; readonly done: boolean; readonly today: LocalDate.LocalDate }, get) =>
    offerUndo(get)(Effect.gen(function*() {
      const store = yield* TaskStore
      const { routine, date, done } = input
      yield* store.logRoutine(routine.id, date, done)
      // Logging clears a put-off for good, so undoing a log puts it back.
      const undo = Effect.andThen(
        store.logRoutine(routine.id, date, !done),
        done && routine.putOff !== undefined ? store.putOffRoutine(routine.id, routine.putOff) : Effect.void
      )
      const when = LocalDate.ago(date, input.today)
      return { text: done ? `${routine.name}: done ${when}` : `${routine.name}: not done ${when}`, undo }
    })),
  { concurrent: true }
).pipe(Atom.keepAlive)

/** "Not yet": asks about a routine again in `days` days. */
export const putOffRoutine = runtime.fn(
  (input: { readonly routine: Routine.Routine; readonly days: number; readonly today: LocalDate.LocalDate }, get) =>
    offerUndo(get)(Effect.gen(function*() {
      const store = yield* TaskStore
      const until = LocalDate.addDays(input.today, input.days)
      yield* store.putOffRoutine(input.routine.id, { until, on: input.today })
      return {
        text: `${input.routine.name}: asks again ${input.days === 1 ? "tomorrow" : LocalDate.label(until, input.today)}`,
        undo: store.putOffRoutine(input.routine.id, input.routine.putOff)
      }
    })),
  { concurrent: true }
).pipe(Atom.keepAlive)

export const archiveRoutine = runtime.fn(
  (routine: Routine.Routine, get) =>
    offerUndo(get)(Effect.gen(function*() {
      const store = yield* TaskStore
      yield* store.archiveRoutine(routine.id, true)
      return { text: `Stopped tracking ${routine.name}`, undo: store.archiveRoutine(routine.id, false) }
    })),
  { concurrent: true }
).pipe(Atom.keepAlive)

/** Takes back "Not yet": the routine asks again now. */
export const clearPutOff = runtime.fn(
  (id: Routine.RoutineId, get) =>
    TaskStore.use((store) => store.putOffRoutine(id, undefined)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)
