import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { createSignal, For, Show } from "solid-js"
import * as Context from "../domain/Context.ts"
import type { ProjectId } from "../domain/Project.ts"
import type * as Task from "../domain/Task.ts"
import { planAtom, setTaskContext, setTaskProject, startProject } from "./atoms.ts"

/** The contexts a task could have. Tapping the one it has takes it off again. */
export function ContextChips(props: { readonly task: Task.Task }) {
  const plan = useAtomValue(() => planAtom)
  const set = useAtomSet(() => setTaskContext)
  const tag = (context: Context.Context | undefined) => set({ id: props.task.id, context })

  return (
    <>
      <For each={plan().contexts}>
        {(context) => (
          <button
            class="chip"
            aria-pressed={props.task.context === context}
            onClick={() => tag(props.task.context === context ? undefined : context)}
          >
            @{context}
          </button>
        )}
      </For>
      <NewChip
        label="New context"
        placeholder="@context"
        onCreate={(typed) => {
          const context = Context.normalize(typed)
          if (context !== undefined) tag(context)
        }}
      />
    </>
  )
}

export function ProjectChips(props: { readonly task: Task.Task }) {
  const plan = useAtomValue(() => planAtom)
  const set = useAtomSet(() => setTaskProject)
  const start = useAtomSet(() => startProject)
  // By id, so the chips survive the book changing under them and the tapped one keeps focus.
  const ids = () => plan().projects.map((entry) => entry.project.id)
  const name = (id: ProjectId) => plan().projects.find((entry) => entry.project.id === id)?.project.name
  const current = () => ids().find((id) => id === props.task.project)
  const file = (project: ProjectId | undefined) => {
    if (project !== current()) set({ id: props.task.id, project })
  }

  return (
    <>
      <button class="chip" aria-pressed={current() === undefined} onClick={() => file(undefined)}>
        No project
      </button>
      <For each={ids()}>
        {(id) => (
          <button class="chip" aria-pressed={current() === id} onClick={() => file(id)}>
            {name(id)}
          </button>
        )}
      </For>
      <NewChip
        label="New project"
        placeholder="Project name"
        onCreate={(name) => start({ name, task: props.task.id })}
      />
    </>
  )
}

/** A "+ New" chip that turns into a field in place, so a context or project is created by being used. */
function NewChip(props: {
  readonly label: string
  readonly placeholder: string
  readonly onCreate: (typed: string) => void
}) {
  const [typing, setTyping] = createSignal(false)
  let field!: HTMLInputElement
  let chip!: HTMLButtonElement

  // Focus goes back to the chip, so it stays in this row instead of being dropped along with the field.
  const stop = () => {
    setTyping(false)
    chip.focus()
  }
  const create = () => {
    const typed = field.value.trim()
    stop()
    if (typed !== "") props.onCreate(typed)
  }

  return (
    <Show
      when={typing()}
      fallback={
        <button class="chip dashed" ref={chip} aria-label={props.label} onClick={() => setTyping(true)}>
          + New
        </button>
      }
    >
      <input
        class="chip-input"
        ref={(el) => {
          field = el
          queueMicrotask(() => el.focus())
        }}
        placeholder={props.placeholder}
        aria-label={props.label}
        enterkeyhint="done"
        onKeyDown={(e) => {
          if (e.isComposing) return
          if (e.key === "Enter") {
            // Focus moves to the chip that comes back, and the same key press would go on to press it.
            e.preventDefault()
            create()
          }
          if (e.key === "Escape") {
            // Only the field goes. In a sheet, Escape would otherwise close the sheet as well.
            e.preventDefault()
            stop()
          }
        }}
      />
      <button class="chip" onClick={create}>Add</button>
    </Show>
  )
}
