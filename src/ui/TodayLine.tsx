import { useAtom, useAtomValue } from "@effect/atom-solid"
import type { Accessor, JSX } from "solid-js"
import type * as Task from "../domain/Task.ts"
import { contextFilterAtom } from "./atoms.ts"
import { todayLineAtom } from "./device.ts"

/** Past this many tasks on Today, counting what's done, Today asks which three matter and folds the rest away. */
const lineAfter = 5

/**
 * Where Today's line falls and whether what's under it is folded away. The three are the first three planned, so
 * dragging changes them, and each task done today has taken one of them. Today and the board's Today column share
 * it, so they fold together.
 */
export function useTodayLine(
  planned: Accessor<ReadonlyArray<Task.Task>>,
  finished: Accessor<ReadonlyArray<Task.Task>>
) {
  const filter = useAtomValue(() => contextFilterAtom)
  const [line, setLine] = useAtom(() => todayLineAtom)

  const places = () => Math.max(0, 3 - finished().length)
  // Not while narrowed to a context: the first three of those aren't the day's three.
  const split = () => filter() === undefined && planned().length + finished().length > lineAfter
  const folded = () => split() && line().folded

  // Folding moves the toggle in or out of the list, and the toggle takes the focus with it.
  const fold = (to: boolean, toggle: HTMLElement) => {
    const follows = document.activeElement === toggle
    const scope = toggle.closest("section")
    setLine({ folded: to })
    if (follows) scope?.querySelector<HTMLElement>(".fold")?.focus()
  }
  const toggle = (): JSX.Element => (
    <button class="link fold" aria-expanded={!folded()} onClick={(e) => fold(!folded(), e.currentTarget)}>
      If there's time · {planned().length - places()}
    </button>
  )

  return {
    line,
    setLine,
    places,
    split,
    folded,
    /** What's listed: everything planned, or only the three while the rest is folded away. */
    shown: () => (folded() ? planned().slice(0, places()) : planned()),
    /** Where the line goes in the list, before the task at this index; undefined without one. */
    lineAt: () => (split() && !folded() ? places() : undefined),
    /** The fold's toggle, on the line or under the three. */
    toggle,
    /**
     * Where a task added to Today goes, as the task it goes before: first under the line, so it neither bumps one of
     * the three nor ends up hidden at the bottom of the fold. Undefined, for last, while there's no line.
     */
    landing: () => {
      // Counting the one being added, which can be what draws the line.
      const lined = filter() === undefined && planned().length + finished().length + 1 > lineAfter
      return lined ? planned()[places()]?.id : undefined
    },
    /** Unfolds what's under the line, where an added task lands. */
    reveal: () => setLine({ folded: false })
  }
}
