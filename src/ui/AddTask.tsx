import { useAtomSet } from "@effect/atom-solid"
import { createSignal, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { addTask } from "./atoms.ts"

export function AddTask(props: {
  readonly placeholder: string
  readonly placement: Task.Placement
  /** Shows a chip for choosing any day after this one instead of `placement`'s. */
  readonly pickDayAfter?: LocalDate.LocalDate
}) {
  const add = useAtomSet(() => addTask, { mode: "promiseExit" })
  const [title, setTitle] = createSignal("")
  const [day, setDay] = createSignal<LocalDate.LocalDate | undefined>()
  let field!: HTMLTextAreaElement

  const placement = (): Task.Placement => {
    const chosen = day()
    return props.pickDayAfter !== undefined && chosen !== undefined ? Task.scheduled(chosen) : props.placement
  }
  const shownDay = () => {
    const p = placement()
    return p._tag === "Scheduled" ? p.date : undefined
  }

  const fitHeight = () => {
    field.style.height = "auto"
    field.style.height = `${field.scrollHeight}px`
  }

  const submit = async () => {
    if (title().trim() === "") return
    const exit = await add({ title: title(), placement: placement() })
    if (exit._tag === "Success") {
      setTitle("")
      fitHeight()
    }
  }

  return (
    <form
      class="add"
      onSubmit={(e) => {
        e.preventDefault()
        submit()
      }}
    >
      <div class="add-row">
        <textarea
          ref={field}
          class="add-input"
          rows={1}
          value={title()}
          // Titles are one line; wrapping is only visual, so pasted line breaks become spaces.
          onInput={(e) => {
            setTitle(e.currentTarget.value.replace(/\s*\n\s*/g, " "))
            e.currentTarget.value = title()
            fitHeight()
          }}
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.isComposing) {
              e.preventDefault()
              submit()
            }
          }}
          placeholder={props.placeholder}
          aria-label={props.placeholder}
          enterkeyhint="done"
        />
        <button type="submit" class="add-button" disabled={title().trim() === ""} aria-label="Add task">
          +
        </button>
      </div>
      <Show when={props.pickDayAfter}>
        {(after) => (
          <label class="chip pick add-day">
            {shownDay() ? LocalDate.label(shownDay()!, after()) : "Pick day"} ▾
            <input
              type="date"
              aria-label="Day"
              min={LocalDate.addDays(after(), 1)}
              value={shownDay() ?? ""}
              onChange={(e) => {
                const value = e.currentTarget.value
                setDay(value === "" ? undefined : LocalDate.LocalDate.make(value))
              }}
            />
          </label>
        )}
      </Show>
    </form>
  )
}
