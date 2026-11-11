import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { createComputed, createEffect, createSignal, For, on, Show } from "solid-js"
import type * as LocalDate from "../domain/LocalDate.ts"
import type { ProjectId } from "../domain/Project.ts"
import * as Task from "../domain/Task.ts"
import { AddProject, AddTask } from "./AddTask.tsx"
import { closeProject, planAtom } from "./atoms.ts"
import { TaskList } from "./TaskList.tsx"
import { EachTask, TaskRow, whenLabel } from "./TaskRow.tsx"

/** Open tasks nobody has said where to do yet. The first one's contexts are out, so tagging walks down the list. */
export function ProcessView(props: { readonly today: LocalDate.LocalDate }) {
  const plan = useAtomValue(() => planAtom)
  let section!: HTMLElement

  // Tagging or finishing a task takes its row away, and keyboard focus with it. The row that moves up into
  // its place gets the focus, so the keyboard keeps walking down the list.
  let focused = -1
  createComputed(on(() => plan().toProcess, () => {
    // Runs before the rows are redrawn, while the one about to leave still has the focus.
    const rows = Array.from(section.querySelectorAll(".task"))
    focused = rows.findIndex((row) => row.contains(document.activeElement))
  }, { defer: true }))
  createEffect(on(() => plan().toProcess, () => {
    if (focused < 0 || section.contains(document.activeElement)) return
    const rows = section.querySelectorAll(".task")
    const row = rows[Math.min(focused, rows.length - 1)]
    const next = row === undefined ? section.querySelector(".empty") : row.querySelector(".meta .chip, .actions .chip")
    if (next instanceof HTMLElement) next.focus()
  }, { defer: true }))

  return (
    <section aria-label="To process" ref={section}>
      <Show
        when={plan().toProcess.length > 0}
        // Focusable only from code, as somewhere for focus to land after the last task.
        fallback={<p class="empty" tabindex="-1">Nothing to process.</p>}
      >
        <p class="hint">Tasks without a context yet.</p>
        <ul class="list">
          <EachTask tasks={plan().toProcess}>
            {(task, index) => (
              <TaskRow
                task={task()}
                today={props.today}
                meta={whenLabel(task(), props.today)}
                pinned={index() === 0 ? "where" : undefined}
              />
            )}
          </EachTask>
        </ul>
      </Show>
    </section>
  )
}

export function ProjectsView(props: { readonly today: LocalDate.LocalDate }) {
  const plan = useAtomValue(() => planAtom)
  // By id, so a project keeps its open steps and half-typed step while the book changes under it.
  const ids = () => plan().projects.map((entry) => entry.project.id)
  return (
    <section aria-label="Projects">
      <AddProject />
      <For each={ids()} fallback={<p class="empty">No projects yet.</p>}>
        {(id) => <ProjectSteps id={id} today={props.today} />}
      </For>
    </section>
  )
}

/** A project shows its next action and keeps the rest folded away, or asks for one when it has none. */
function ProjectSteps(props: { readonly id: ProjectId; readonly today: LocalDate.LocalDate }) {
  const plan = useAtomValue(() => planAtom)
  const close = useAtomSet(() => closeProject)
  const [unfolded, setUnfolded] = createSignal(false)

  const entry = () => plan().projects.find((entry) => entry.project.id === props.id)
  const steps = () => entry()?.steps ?? []
  const later = () => steps().length - 1
  const stalled = () => steps().length === 0

  return (
    <div class="project">
      <h2 class="day-heading project-head">
        <span>{entry()?.project.name}</span>
        <Show when={!stalled()} fallback={<span class="badge warn">No next action</span>}>
          <button class="chip dashed ghost" aria-expanded={unfolded()} onClick={() => setUnfolded(!unfolded())}>
            {unfolded()
              ? "Hide later steps"
              : later() === 0
              ? "Add a step"
              : `${later()} later ${later() === 1 ? "step" : "steps"}`}
          </button>
        </Show>
      </h2>
      <Show
        when={!stalled()}
        fallback={
          <>
            <AddTask placeholder="What's the next action?" placement={Task.backlog} project={props.id} />
            <button class="chip" onClick={() => close(props.id)}>Project is finished</button>
          </>
        }
      >
        <TaskList
          tasks={unfolded() ? steps() : steps().slice(0, 1)}
          today={props.today}
          meta={(task) => whenLabel(task, props.today)}
          inProject
        />
        <Show when={unfolded()}>
          <AddTask placeholder="Add a step" placement={Task.backlog} project={props.id} />
        </Show>
      </Show>
    </div>
  )
}
