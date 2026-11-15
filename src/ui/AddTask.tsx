import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { Exit, Option } from "effect"
import { type Accessor, createEffect, createSignal, For, type JSX, on, onCleanup, onMount, Show } from "solid-js"
import * as Context from "../domain/Context.ts"
import type * as LocalDate from "../domain/LocalDate.ts"
import type { ProjectId } from "../domain/Project.ts"
import * as Task from "../domain/Task.ts"
import { addTask, decisionAtom, failureMessage, moveTask, planAtom, startProject, undoDecision } from "./atoms.ts"

/**
 * A one-line box with a + button. It empties the moment something is sent, so what's typed next is a new entry and
 * a second Enter can't send the same text twice. A send that fails is listed under the box to try again.
 */
function AddBox(props: {
  readonly placeholder: string
  readonly label: string
  /** Resolves with what went wrong, or undefined once it's saved. */
  readonly onAdd: (text: string) => Promise<string | undefined>
  readonly fieldRef?: ((field: HTMLTextAreaElement) => void) | undefined
  /** Shown under the box. `replace` swaps what's typed and puts the caret back in the box. */
  readonly children?: (text: Accessor<string>, replace: (text: string) => void) => JSX.Element
}) {
  const [text, setText] = createSignal("")
  // Sends that failed. Each stays, with a way to try it again, until it's saved or dismissed: sending something else
  // must not lose it. They don't go back in the box, which may be getting the next entry by then; even an empty box
  // can be one keystroke into it, and the two would merge.
  const [failed, setFailed] = createSignal<ReadonlyArray<{ readonly text: string; readonly message: string }>>([])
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

  const send = async (sent: string) => {
    const error = await props.onAdd(sent)
    if (error !== undefined) setFailed((all) => [...all, { text: sent, message: error }])
  }
  const submit = () => {
    const sent = text()
    if (sent.trim() === "") return
    setText("")
    fitHeight()
    send(sent)
  }
  const drop = (failure: { readonly text: string }) => setFailed((all) => all.filter((f) => f !== failure))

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
          ref={(el) => {
            field = el
            props.fieldRef?.(el)
          }}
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
      <Show when={failed().length > 0}>
        <div class="add-failed" role="alert">
          <p class="add-failed-head">Not saved yet:</p>
          <ul>
          <For each={failed()}>
            {(failure) => (
              <li class="add-error">
                <span class="add-error-text">
                  {failure.text}
                  {/* A storage failure is said once, by the heading; anything else is the entry's own problem. */}
                  <Show when={failure.message !== unsaved}>{` (${failure.message})`}</Show>
                </span>
                {/* Neither button takes the focus, so the keyboard stays up for the next thought. */}
                <button
                  type="button"
                  class="chip sm"
                  onPointerDown={(e) => e.preventDefault()}
                  onClick={() => {
                    drop(failure)
                    send(failure.text)
                  }}
                >
                  Try again
                </button>
                <button
                  type="button"
                  class="dismiss"
                  aria-label={`Dismiss “${failure.text}”`}
                  onPointerDown={(e) => e.preventDefault()}
                  onClick={() => drop(failure)}
                >
                  ×
                </button>
              </li>
            )}
          </For>
          </ul>
        </div>
      </Show>
      {props.children?.(text, replace)}
    </form>
  )
}

const unsaved = "Couldn't save it."

const problem = (exit: Exit.Exit<unknown, { readonly _tag: string; readonly message?: string }>) =>
  Option.match(Exit.findErrorOption(exit), {
    onNone: () => unsaved,
    onSome: (error) => error._tag === "StorageError" ? unsaved : failureMessage(error)
  })

/** Adds a task. Ending what's typed with "@errands" gives it that context, creating the context if it's new. */
export function AddTask(props: {
  readonly placeholder: string
  readonly placement: Task.Placement
  readonly project?: ProjectId | undefined
  readonly onAdded?: (id: Task.TaskId, title: string) => void
  readonly fieldRef?: ((field: HTMLTextAreaElement) => void) | undefined
}) {
  const add = useAtomSet(() => addTask, { mode: "promiseExit" })
  const plan = useAtomValue(() => planAtom)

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
      fieldRef={props.fieldRef}
      onAdd={async (text) => {
        const { title, context } = Context.extract(text)
        const exit = await add({ title, placement: props.placement, context, project: props.project })
        if (exit._tag === "Failure") return problem(exit)
        props.onAdded?.(exit.value, title)
        return undefined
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
      onAdd={async (name) => {
        const exit = await start({ name })
        return exit._tag === "Failure" ? problem(exit) : undefined
      }}
    />
  )
}

// How far the on-screen keyboard covers the bottom of the layout viewport. Browsers that only shrink the visual
// viewport for the keyboard (iOS Safari, Chrome on Android by default) leave fixed elements under it.
//
// Counted only while a text field has the focus, since only then can a keyboard be up. The visual viewport also
// falls short of the window without one, which would lift the bar off the bottom: while a browser's toolbar slides
// away as the page scrolls, and on iOS 26 after a keyboard goes down (WebKit bug 297779).
const keyboardInset = () => {
  const [inset, setInset] = createSignal(0)
  onMount(() => {
    const viewport = window.visualViewport
    if (!viewport) return
    const update = () => {
      const typing = document.activeElement?.matches("textarea, input:not([type=checkbox])") ?? false
      setInset(typing ? Math.max(0, Math.round(window.innerHeight - viewport.height - viewport.offsetTop)) : 0)
    }
    viewport.addEventListener("resize", update)
    viewport.addEventListener("scroll", update)
    // Leaving a field doesn't always resize the visual viewport (the iOS 26 bug above), so it's counted again then.
    document.addEventListener("focusin", update)
    document.addEventListener("focusout", update)
    onCleanup(() => {
      viewport.removeEventListener("resize", update)
      viewport.removeEventListener("scroll", update)
      document.removeEventListener("focusin", update)
      document.removeEventListener("focusout", update)
    })
  })
  return inset
}

/**
 * The one place to add a task, kept at the bottom of every screen. It files to the Inbox without asking anything,
 * says where the task went, and offers to put it on today. The field keeps focus, so the next thought goes straight in.
 *
 * The line that confirms a capture floats above the bar, so it comes and goes without moving anything. It also says
 * what a decision about a task did, and offers to undo it.
 */
export function CaptureBar(props: {
  readonly today: LocalDate.LocalDate
  /** Shown above the field as part of the bar, and put away while the keyboard is up. */
  readonly children?: JSX.Element
}) {
  const move = useAtomSet(() => moveTask, { mode: "promiseExit" })
  const [captured, setCaptured] = createSignal<{ id: Task.TaskId; title: string; onToday: boolean }>()
  const [decision, setDecision] = useAtom(() => decisionAtom)
  const undo = useAtomSet(() => undoDecision)
  const inset = keyboardInset()
  // On the root, so the page also leaves room under its last row for the keyboard, not just the bar.
  createEffect(() => document.documentElement.style.setProperty("--keyboard", `${inset()}px`))
  let bar!: HTMLDivElement
  let line!: HTMLDivElement
  // The page keeps as much room under its last row as the bar covers, counted from the top of the confirmation line
  // while that's up. The bar itself grows with failed captures and the contexts it offers, and shrinks when the
  // keyboard puts its children away.
  onMount(() => {
    const observer = new ResizeObserver(() => {
      const { top, bottom } = bar.getBoundingClientRect()
      // A line that isn't shown has no box.
      const covered = bottom - (line.getClientRects()[0]?.top ?? top)
      document.documentElement.style.setProperty("--capture-height", `${Math.ceil(covered)}px`)
      // Without the line, for what fills the window down to the bar and shouldn't move as the line comes and goes.
      document.documentElement.style.setProperty("--capture-bar", `${Math.ceil(bottom - top)}px`)
    })
    observer.observe(bar)
    observer.observe(line)
    onCleanup(() => observer.disconnect())
  })
  let field!: HTMLTextAreaElement
  let timer: ReturnType<typeof setTimeout> | undefined

  // One line at a time, whichever of a capture and a decision came last, and it leaves by itself.
  const linger = () => {
    clearTimeout(timer)
    timer = setTimeout(() => {
      setCaptured(undefined)
      setDecision(undefined)
    }, 8000)
  }
  const show = (next: { id: Task.TaskId; title: string; onToday: boolean }) => {
    setDecision(undefined)
    setCaptured(next)
    linger()
  }
  createEffect(on(decision, (made) => {
    if (made === undefined) return
    setCaptured(undefined)
    linger()
  }))
  onCleanup(() => clearTimeout(timer))

  // Opened from the "Capture" shortcut. Browsers open the keyboard for this only after a tap, so on a phone it
  // places the caret and the keyboard waits for a tap on the field.
  onMount(() => {
    const url = new URL(location.href)
    if (!url.searchParams.has("capture")) return
    field.focus()
    url.searchParams.delete("capture")
    history.replaceState(history.state, "", url)
  })

  return (
    <div class="capture" ref={bar} classList={{ keyboard: inset() > 0 }}>
      <div class="capture-inner">
        <div class="captured" role="status" ref={line}>
          <Show
            when={decision()}
            fallback={
              <Show when={captured()}>
                {(task) => (
                  <>
                    <span class="captured-text">
                      <span class="captured-where">{task().onToday ? "On Today" : "Added to Inbox"}</span>
                      <span class="captured-title">{task().title}</span>
                    </span>
                    <Show when={!task().onToday}>
                      <button
                        class="chip"
                        // Keeps the field focused, so the keyboard stays up for the next thought.
                        onPointerDown={(e) => e.preventDefault()}
                        onClick={async () => {
                          const { id, title } = task()
                          const exit = await move({ id, to: Task.scheduled(props.today) })
                          if (exit._tag === "Success") show({ id, title, onToday: true })
                        }}
                      >
                        Do today
                      </button>
                    </Show>
                  </>
                )}
              </Show>
            }
          >
            {(made) => (
              <>
                <span class="captured-decision">{made().text}</span>
                <button
                  class="chip"
                  onPointerDown={(e) => e.preventDefault()}
                  onClick={(e) => {
                    // The chip goes with the line. Focus it had from the keyboard moves to the field next to it.
                    if (document.activeElement === e.currentTarget) field.focus()
                    undo(made())
                    setDecision(undefined)
                  }}
                >
                  Undo
                </button>
              </>
            )}
          </Show>
        </div>
        {props.children}
      </div>
      <div class="capture-field">
        <div class="capture-inner">
          <AddTask
            placeholder="Capture to Inbox"
            placement={Task.inbox}
            fieldRef={(el) => (field = el)}
            onAdded={(id, title) => show({ id, title, onToday: false })}
          />
        </div>
      </div>
    </div>
  )
}
