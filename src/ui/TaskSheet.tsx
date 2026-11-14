import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { createEffect, createSignal, on, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
import { decideTask, openTaskAtom, planAtom, renameTask, reorderTask } from "./atoms.ts"
import { CheckBack } from "./CheckBack.tsx"
import { DayPicker } from "./DayPicker.tsx"
import { NotesField } from "./NotesField.tsx"
import { Sheet } from "./Sheet.tsx"
import { ContextChips, ProjectChips } from "./TagChips.tsx"

/**
 * Everything that can be changed about one task: its title, when it happens, where, and which project it belongs
 * to. There is one for the whole app, opened by tapping a task's row (see `openTaskAtom`).
 */
export function TaskSheet(props: { readonly today: LocalDate.LocalDate }) {
  const [task, open] = useAtom(() => openTaskAtom)
  const close = () => open(undefined)
  return (
    <Sheet open={task() !== undefined} label={task()?.title ?? "Task"} onClose={close}>
      <Show when={task()}>{(task) => <Details task={task()} today={props.today} close={close} />}</Show>
    </Sheet>
  )
}

function Details(props: {
  readonly task: Task.Task
  readonly today: LocalDate.LocalDate
  readonly close: () => void
}) {
  const decide = useAtomSet(() => decideTask)
  const rename = useAtomSet(() => renameTask)
  const reorder = useAtomSet(() => reorderTask)
  const plan = useAtomValue(() => planAtom)

  const tomorrow = () => LocalDate.addDays(props.today, 1)
  const day = () => (props.task.placement._tag === "Scheduled" ? props.task.placement.date : undefined)
  // A day past the two that have a chip of their own, which the "Pick day" chip then names.
  const picked = () => {
    const on = day()
    return on !== undefined && on > tomorrow() ? on : undefined
  }
  const isAt = (to: Task.Placement) => {
    const at = props.task.placement
    return at._tag === to._tag && (to._tag !== "Scheduled" || day() === to.date)
  }
  // Waiting asks when to check back before it moves anything; a waiting task shows when it will.
  const [holding, setHolding] = createSignal(props.task.placement._tag === "Waiting")

  // The project's next action, when this task could take its place.
  const ahead = () => {
    const first = plan().projects.find((entry) => entry.project.id === props.task.project)?.steps[0]
    return first === undefined || first.id === props.task.id ? undefined : first
  }

  // A move takes the task out of the list it was opened from, so the sheet goes with it, and it can be undone.
  // Closing comes last: once the sheet is closed there is no task here to read.
  const moveTo = (to: Task.Placement) => {
    if (!isAt(to)) decide({ task: props.task, to, today: props.today })
    props.close()
  }
  const when = (label: string, to: () => Task.Placement) => (
    <button class="chip" aria-current={isAt(to()) ? "true" : undefined} onClick={() => moveTo(to())}>
      {label}
    </button>
  )

  let title!: HTMLTextAreaElement
  // The whole title shows, on as many lines as it takes. Measured a frame later, once the sheet is on screen.
  const fitTitle = () => {
    title.style.height = "auto"
    title.style.height = `${title.scrollHeight}px`
  }
  createEffect(on(() => props.task.title, () => requestAnimationFrame(fitTitle)))

  const commitTitle = () => {
    const typed = title.value.trim()
    if (typed !== "" && typed !== props.task.title) rename({ id: props.task.id, title: typed })
    else title.value = props.task.title
  }

  return (
    <>
      <div class="sheet-head">
        <textarea
          class="sheet-title"
          ref={title}
          rows={1}
          value={props.task.title}
          maxLength={500}
          aria-label="Title"
          enterkeyhint="done"
          // Titles are one line; wrapping is only visual, so pasted line breaks become spaces.
          onInput={() => {
            title.value = title.value.replace(/\s*\n\s*/g, " ")
            fitTitle()
          }}
          onKeyDown={(e) => {
            if (e.key === "Enter" && !e.isComposing) {
              e.preventDefault()
              title.blur()
            }
            // Escape closes the sheet, and leaving the field would otherwise save what was typed.
            if (e.key === "Escape") title.value = props.task.title
          }}
          onChange={commitTitle}
        />
        {/* Takes the focus when the sheet opens. The title would bring the keyboard up over the choices. */}
        <button class="chip" autofocus onClick={props.close}>Close</button>
      </div>
      <label>
        <span class="sheet-label">Notes</span>
        <NotesField
          task={props.task}
          class="sheet-notes"
          placeholder={holding() ? "What's it waiting on?" : "A number, an address, the first step"}
        />
      </label>
      <Show when={Task.isOpen(props.task.placement)}>
        <div role="group" aria-label="When">
          <span class="sheet-label">When</span>
          <div class="chips">
            {when("Today", () => Task.scheduled(props.today))}
            {when("Tomorrow", () => Task.scheduled(tomorrow()))}
            <DayPicker
              label={picked() === undefined ? "Pick day" : LocalDate.label(picked()!, props.today)}
              current={picked() !== undefined}
              today={props.today}
              min={tomorrow()}
              selected={day()}
              onPick={(day) => moveTo(Task.scheduled(day))}
            />
            {when("Backlog", () => Task.backlog)}
            <button
              class="chip"
              aria-current={props.task.placement._tag === "Waiting" ? "true" : undefined}
              aria-expanded={holding()}
              onClick={() => setHolding(!holding())}
            >
              Waiting
            </button>
          </div>
          <Show when={holding()}>
            <span class="sheet-label">Check back</span>
            <div class="chips">
              <CheckBack task={props.task} today={props.today} class="chip" onPick={(day) => moveTo(Task.waiting(day))} />
            </div>
          </Show>
        </div>
        <div role="group" aria-label="Where">
          <span class="sheet-label">Where</span>
          <div class="chips scroll">
            <ContextChips task={props.task} />
          </div>
        </div>
        <div role="group" aria-label="Project">
          <span class="sheet-label">Project</span>
          <div class="chips scroll">
            <ProjectChips task={props.task} />
          </div>
        </div>
        <div class="sheet-foot">
          <Show when={ahead()}>
            {(first) => (
              <button class="chip" onClick={() => reorder({ id: props.task.id, anchor: first().id, side: "before" })}>
                Make next action
              </button>
            )}
          </Show>
          <button class="chip danger" onClick={() => moveTo(Task.canceled)}>Drop</button>
        </div>
      </Show>
    </>
  )
}
