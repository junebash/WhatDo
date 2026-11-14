import { useAtomSet } from "@effect/atom-solid"
import { createEffect, on } from "solid-js"
import type * as Task from "../domain/Task.ts"
import { setTaskNotes } from "./atoms.ts"

/**
 * A task's notes as a field that grows with what's written (up to its max-height) and saves when it's left, which
 * closing the sheet or card it's on also does.
 */
export function NotesField(props: {
  readonly task: Task.Task
  readonly class: string
  readonly placeholder: string
}) {
  const setNotes = useAtomSet(() => setTaskNotes)
  let field!: HTMLTextAreaElement

  // Measured a frame later, once what holds it is on screen.
  const fit = () => {
    field.style.height = "auto"
    field.style.height = `${field.scrollHeight + field.offsetHeight - field.clientHeight}px`
  }
  createEffect(on(() => props.task.notes, () => requestAnimationFrame(fit)))

  const commit = () => {
    if (field.value.trim() !== (props.task.notes ?? "")) setNotes({ id: props.task.id, notes: field.value })
  }

  return (
    <textarea
      class={props.class}
      ref={field}
      rows={1}
      value={props.task.notes ?? ""}
      maxLength={5000}
      aria-label="Notes"
      placeholder={props.placeholder}
      onInput={fit}
      onChange={commit}
    />
  )
}
