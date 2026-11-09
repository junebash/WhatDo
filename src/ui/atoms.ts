import { Effect, Layer, Stream } from "effect"
import * as Atom from "effect/reactivity/Atom"
import * as LocalDate from "../domain/LocalDate.ts"
import type { Placement, TaskId } from "../domain/Task.ts"
import * as Storage from "../store/Storage.ts"
import { TaskStore } from "../store/TaskStore.ts"

const runtime = Atom.runtime(Storage.sync.pipe(Layer.provideMerge(TaskStore.layer), Layer.provide(Storage.browser)))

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

/** Joins the signed-in account's tasks at launch; true when signed out, so sync has stopped. */
export const signedOutAtom = Atom.make(Storage.adoptAccountKey).pipe(Atom.keepAlive)

/** The most recent failure, for a dismissible notice. */
export const noticeAtom = Atom.make<string | undefined>(undefined)

const reportFailure = (get: Atom.FnContext) => (error: { readonly _tag: string; readonly message?: string }) =>
  Effect.sync(() =>
    get.set(
      noticeAtom,
      error._tag === "StorageError" ? "Couldn't save that change. Please try again." : error.message ?? error._tag
    )
  )

// Concurrent, so tapping two tasks quickly never interrupts the first write.
export const addTask = runtime.fn(
  (input: { readonly title: string; readonly placement: Placement }, get) =>
    TaskStore.use((store) => store.add(input.title, input.placement)).pipe(Effect.tapError(reportFailure(get))),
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

export const renameTask = runtime.fn(
  (input: { readonly id: TaskId; readonly title: string }, get) =>
    TaskStore.use((store) => store.rename(input.id, input.title)).pipe(Effect.tapError(reportFailure(get))),
  { concurrent: true }
)
