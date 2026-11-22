import { For } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { DayPicker } from "./DayPicker.tsx"

const soon = [["In 3 days", 3], ["Next week", 7]] as const

/**
 * The days a task can wait until: a few days, a week, or any day after today. The one a waiting task already has is
 * marked, and a picked day names itself.
 */
export function CheckBack(props: {
  /** The task asked about, if it's saved yet: one already waiting has its day marked. */
  readonly task?: Task.Task | undefined
  readonly today: LocalDate.LocalDate
  /** The buttons' class, such as "chip" or "big". */
  readonly class: string
  readonly onPick: (day: LocalDate.LocalDate) => void
}) {
  const at = () => (props.task?.placement._tag === "Waiting" ? props.task.placement.date : undefined)
  const picked = () => {
    const on = at()
    return on !== undefined && soon.every(([, days]) => LocalDate.addDays(props.today, days) !== on) ? on : undefined
  }
  return (
    <>
      <For each={soon}>
        {([label, days]) => {
          const day = () => LocalDate.addDays(props.today, days)
          return (
            <button
              class={props.class}
              data-act={`wait-${days}`}
              aria-current={at() === day() ? "true" : undefined}
              onClick={() => props.onPick(day())}
            >
              {label}
            </button>
          )
        }}
      </For>
      <DayPicker
        label={picked() === undefined ? "Pick day" : LocalDate.label(picked()!, props.today)}
        class={props.class}
        current={picked() !== undefined}
        today={props.today}
        min={LocalDate.addDays(props.today, 1)}
        selected={at()}
        onPick={props.onPick}
      />
    </>
  )
}
