import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { type Accessor, createSignal, For, type JSX, Show } from "solid-js"
import * as Context from "../domain/Context.ts"
import * as LocalDate from "../domain/LocalDate.ts"
import type { ProjectId } from "../domain/Project.ts"
import * as Task from "../domain/Task.ts"
import { addTask, planAtom, startProject } from "./atoms.ts"

/** A one-line box with a + button. Empties itself once `onAdd` reports success. */
function AddBox(props: {
  readonly placeholder: string
  readonly label: string
  readonly onAdd: (text: string) => Promise<boolean>
  /** Shown under the box. `replace` swaps what's typed and puts the caret back in the box. */
  readonly children?: (text: Accessor<string>, replace: (text: string) => void) => JSX.Element
}) {
  const [text, setText] = createSignal("")
  let field!: HTMLTextAreaElement

  const fitHeight = () => {
    field.style.height = "auto"
    field.style.height = `${field.scrollHeight}px`
  }
  const replace = (next: string) => {
    setText(next)
    fitHeight()
    field.focus()
  }

  const submit = async () => {
    const sent = text()
    if (sent.trim() === "") return
    // Only what was sent is cleared, not something typed while it was being saved.
    if (await props.onAdd(sent) && text() === sent) {
      setText("")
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
          value={text()}
          // Titles are one line; wrapping is only visual, so pasted line breaks become spaces.
          onInput={(e) => {
            setText(e.currentTarget.value.replace(/\s*\n\s*/g, " "))
            e.currentTarget.value = text()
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
        <button type="submit" class="add-button" disabled={text().trim() === ""} aria-label={props.label}>
          +
        </button>
      </div>
      {props.children?.(text, replace)}
    </form>
  )
}

/** Adds a task. Ending what's typed with "@errands" gives it that context, creating the context if it's new. */
export function AddTask(props: {
  readonly placeholder: string
  readonly placement: Task.Placement
  /** Shows a chip for choosing any day after this one instead of `placement`'s. */
  readonly pickDayAfter?: LocalDate.LocalDate
  /** The context a task gets when none is typed. */
  readonly context?: Context.Context | undefined
  readonly project?: ProjectId | undefined
}) {
  const add = useAtomSet(() => addTask, { mode: "promiseExit" })
  const plan = useAtomValue(() => planAtom)
  const [day, setDay] = createSignal<LocalDate.LocalDate | undefined>()

  const placement = (): Task.Placement => {
    const chosen = day()
    return props.pickDayAfter !== undefined && chosen !== undefined ? Task.scheduled(chosen) : props.placement
  }
  const shownDay = () => {
    const p = placement()
    return p._tag === "Scheduled" ? p.date : undefined
  }

  const offered = (text: string) => {
    const typed = Context.typing(text)
    if (typed === undefined) return { known: [], fresh: undefined }
    const known = plan().contexts
    const fresh = Context.normalize(typed)
    return {
      known: known.filter((context) => context.startsWith(typed)),
      fresh: fresh !== undefined && !known.includes(fresh) ? fresh : undefined
    }
  }

  return (
    <AddBox
      placeholder={props.placeholder}
      label="Add task"
      onAdd={async (text) => {
        const { title, context } = Context.extract(text)
        const exit = await add({
          title,
          placement: placement(),
          context: context ?? props.context,
          project: props.project
        })
        return exit._tag === "Success"
      }}
    >
      {(text, replace) => (
        <>
          <Show when={offered(text()).known.length > 0 || offered(text()).fresh}>
            <div class="chips" role="group" aria-label="Contexts">
              <For each={offered(text()).known}>
                {(context) => (
                  <button type="button" class="chip sm" onClick={() => replace(Context.complete(text(), context))}>
                    @{context}
                  </button>
                )}
              </For>
              <Show when={offered(text()).fresh}>
                {(fresh) => (
                  <button
                    type="button"
                    class="chip sm dashed"
                    onClick={() => replace(Context.complete(text(), fresh()))}
                  >
                    New context @{fresh()}
                  </button>
                )}
              </Show>
            </div>
          </Show>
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
        </>
      )}
    </AddBox>
  )
}

export function AddProject() {
  const start = useAtomSet(() => startProject, { mode: "promiseExit" })
  return (
    <AddBox
      placeholder="New project"
      label="Add project"
      onAdd={async (name) => (await start({ name }))._tag === "Success"}
    />
  )
}
