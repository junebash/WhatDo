import { useAtomSet, useAtomValue } from "@effect/atom-solid"
import { createSignal, For, Show } from "solid-js"
import type { Context } from "../domain/Context.ts"
import type * as LocalDate from "../domain/LocalDate.ts"
import type { ProjectId } from "../domain/Project.ts"
import * as Task from "../domain/Task.ts"
import { AddProject, AddTask } from "./AddTask.tsx"
import { closeProject, contextFilterAtom, planAtom } from "./atoms.ts"
import { TaskList } from "./TaskList.tsx"
import { whenLabel } from "./TaskRow.tsx"

/**
 * Every open project, and under them a box to start another. Narrowed to a context, only the projects with steps
 * there, and no box: a new project has none.
 */
export function ProjectsView(props: { readonly today: LocalDate.LocalDate }) {
  const plan = useAtomValue(() => planAtom)
  const filter = useAtomValue(() => contextFilterAtom)
  // By id, so a project keeps its open steps and half-typed step while the book changes under it.
  const ids = () =>
    plan().projects
      .filter((entry) => filter() === undefined || entry.steps.some((task) => task.context === filter()))
      .map((entry) => entry.project.id)
  return (
    <section aria-label="Projects">
      <For
        each={ids()}
        fallback={
          <p class="empty">{filter() !== undefined ? `No project has a step for @${filter()}.` : "No projects yet."}</p>
        }
      >
        {(id) => <ProjectSteps id={id} today={props.today} context={filter()} />}
      </For>
      <Show when={filter() === undefined}>
        <div class="new-project">
          <AddProject />
        </div>
      </Show>
    </section>
  )
}

/**
 * A project shows its next action and keeps the rest folded away, or asks for one when it has none. Given a context,
 * it shows every step in that context instead, whichever is next.
 */
export function ProjectSteps(props: {
  readonly id: ProjectId
  readonly today: LocalDate.LocalDate
  readonly context?: Context | undefined
}) {
  const plan = useAtomValue(() => planAtom)
  const close = useAtomSet(() => closeProject)
  const [unfolded, setUnfolded] = createSignal(false)

  const entry = () => plan().projects.find((entry) => entry.project.id === props.id)
  const steps = () => entry()?.steps ?? []
  const later = () => steps().length - 1
  const stalled = () => steps().length === 0
  const shown = () =>
    props.context !== undefined
      ? steps().filter((task) => task.context === props.context)
      : unfolded()
      ? steps()
      : steps().slice(0, 1)

  return (
    <div class="project">
      <h2 class="day-heading project-head">
        <span>{entry()?.project.name}</span>
        <Show when={!stalled()} fallback={<span class="badge warn">No next action</span>}>
          <Show when={props.context === undefined}>
            <button class="chip dashed ghost" aria-expanded={unfolded()} onClick={() => setUnfolded(!unfolded())}>
              {unfolded()
                ? "Hide later steps"
                : later() === 0
                ? "Add a step"
                : `${later()} later ${later() === 1 ? "step" : "steps"}`}
            </button>
          </Show>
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
          tasks={shown()}
          today={props.today}
          meta={(task) => whenLabel(task, props.today)}
          inProject
          pull
        />
        <Show when={unfolded() && props.context === undefined}>
          <AddTask placeholder="Add a step" placement={Task.backlog} project={props.id} />
        </Show>
      </Show>
    </div>
  )
}
