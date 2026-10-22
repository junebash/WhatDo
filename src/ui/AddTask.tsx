import { useAtomSet } from "@effect/atom-solid"
import { createSignal, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { addTask } from "./atoms.ts"

export function AddTask(props: {
  readonly placeholder: string
  readonly placement: Task.Placement
  /** Lets the user choose the day instead of using `placement`'s. */
  readonly pickDayFrom?: LocalDate.LocalDate
}) {
  const add = useAtomSet(() => addTask, { mode: "promiseExit" })
  const [title, setTitle] = createSignal("")
  const [day, setDay] = createSignal<string>("")

  const placement = (): Task.Placement =>
    props.pickDayFrom !== undefined && day() !== ""
      ? Task.scheduled(LocalDate.LocalDate.make(day()))
      : props.placement

  const submit = async (e: SubmitEvent) => {
    e.preventDefault()
    if (title().trim() === "") return
    const exit = await add({ title: title(), placement: placement() })
    if (exit._tag === "Success") setTitle("")
  }

  return (
    <form class="add" onSubmit={submit}>
      <input
        class="add-input"
        value={title()}
        onInput={(e) => setTitle(e.currentTarget.value)}
        placeholder={props.placeholder}
        aria-label={props.placeholder}
        enterkeyhint="done"
      />
      <Show when={props.pickDayFrom}>
        {(from) => (
          <input
            type="date"
            class="add-date"
            aria-label="Day"
            min={from()}
            value={day() === "" && props.placement._tag === "Scheduled" ? props.placement.date : day()}
            onChange={(e) => setDay(e.currentTarget.value)}
          />
        )}
      </Show>
      <button type="submit" class="add-button" disabled={title().trim() === ""} aria-label="Add task">
        +
      </button>
    </form>
  )
}
