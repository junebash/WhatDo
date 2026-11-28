import { useAtom, useAtomSet, useAtomValue } from "@effect/atom-solid"
import { Exit, Option } from "effect"
import { type Accessor, createEffect, createSignal, For, type JSX, on, onCleanup, onMount, Show } from "solid-js"
import * as Context from "../domain/Context.ts"
import type * as LocalDate from "../domain/LocalDate.ts"
import type { ProjectId } from "../domain/Project.ts"
import * as Task from "../domain/Task.ts"
import { CheckBack } from "./CheckBack.tsx"
import { addTask, decisionAtom, failureMessage, moveTask, planAtom, startProject, undoDecision } from "./atoms.ts"

/**
 * A one-line box with a + button. It empties the moment something is sent, so what's typed next is a new entry and
 * a second Enter can't send the same text twice. A send that fails is listed under the box to try again.
 */
export function AddBox(props: {
  readonly placeholder: string
  readonly label: string
  /** Resolves with what went wrong, or undefined once it's saved. */
  readonly onAdd: (text: string) => Promise<string | undefined>
  readonly fieldRef?: ((field: HTMLTextAreaElement) => void) | undefined
  /** Takes the focus as it appears. */
  readonly autofocus?: boolean | undefined
  /** Escape, or the focus going elsewhere while the box is empty and has nothing left to save. */
  readonly onLeave?: (() => void) | undefined
  /** Shown under the box. `replace` swaps what's typed and puts the caret back in the box. */
  readonly children?: (text: Accessor<string>, replace: (text: string) => void) => JSX.Element
}) {
  const [text, setText] = createSignal("")
  // Sends that failed. Each stays, with a way to try it again, until it's saved or dismissed: sending something else
  // must not lose it. They don't go back in the box, which may be getting the next entry by then; even an empty box
  // can be one keystroke into it, and the two would merge.
  const [failed, setFailed] = createSignal<ReadonlyArray<{ readonly text: string; readonly message: string }>>([])
  // Sends not saved yet. One can wait on a question asked outside the box, such as when a waiting task checks back.
  let pending = 0
  let field!: HTMLTextAreaElement
  onMount(() => props.autofocus && field.focus())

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
    pending++
    const error = await props.onAdd(sent).finally(() => pending--)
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
      onFocusOut={(e) => {
        const to = e.relatedTarget
        if (to instanceof Node && e.currentTarget.contains(to)) return
        if (text().trim() === "" && failed().length === 0 && pending === 0) props.onLeave?.()
      }}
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
            } else if (e.key === "Escape" && props.onLeave !== undefined && failed().length === 0) {
              e.preventDefault()
              props.onLeave()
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
  /** Where it goes, or a question to ask once it's typed, such as when to check back; undefined drops it. */
  readonly placement: Task.Placement | ((title: string) => Promise<Task.Placement | undefined>)
  /** Its context when what's typed names none. */
  readonly context?: Context.Context | undefined
  readonly project?: ProjectId | undefined
  /** The task to put it right before, asked as it's sent; undefined puts it last. */
  readonly before?: (() => Task.TaskId | undefined) | undefined
  readonly onAdded?: (id: Task.TaskId, title: string) => void
  readonly fieldRef?: ((field: HTMLTextAreaElement) => void) | undefined
  readonly autofocus?: boolean | undefined
  readonly onLeave?: (() => void) | undefined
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
      autofocus={props.autofocus}
      onLeave={props.onLeave}
      onAdd={async (text) => {
        const { title, context } = Context.extract(text)
        const placement = typeof props.placement === "function" ? await props.placement(title) : props.placement
        if (placement === undefined) return undefined
        const exit = await add({
          title,
          placement,
          context: context ?? props.context,
          project: props.project,
          before: props.before?.()
        })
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

/**
 * Adds tasks right where they'll be, such as a day on Later: a link that opens an add box. The box stays open for
 * the next one, and closes on Escape or once the focus leaves it empty.
 */
export function AddHere(props: {
  readonly placeholder: string
  readonly placement: Task.Placement | ((title: string) => Promise<Task.Placement | undefined>)
  readonly context?: Context.Context | undefined
  readonly before?: (() => Task.TaskId | undefined) | undefined
  readonly onAdded?: (() => void) | undefined
}) {
  const [open, setOpen] = createSignal(false)
  let link!: HTMLButtonElement
  return (
    <div class="add-here">
      <Show
        when={open()}
        fallback={
          <button ref={link} class="link add-link" onClick={() => setOpen(true)}>
            + Add task
          </button>
        }
      >
        <AddTask
          placeholder={props.placeholder}
          placement={props.placement}
          context={props.context}
          before={props.before}
          onAdded={() => props.onAdded?.()}
          autofocus
          onLeave={() => {
            // Escape hands the focus back to the link; a click elsewhere keeps it there.
            const within = document.activeElement?.closest(".add-here") != null
            setOpen(false)
            if (within) link.focus()
          }}
        />
      </Show>
    </div>
  )
}

/** Adds tasks straight to Waiting. Each asks when to check back before it's saved; Cancel drops it. */
export function AddWaiting(props: {
  readonly today: LocalDate.LocalDate
  readonly context?: Context.Context | undefined
}) {
  const [asking, setAsking] = createSignal<{
    readonly title: string
    readonly answer: (placement: Task.Placement | undefined) => void
  }>()
  let here!: HTMLDivElement
  const answer = (placement: Task.Placement | undefined) => {
    asking()?.answer(placement)
    setAsking(undefined)
    // The chips go with the question; the box, if still open, takes the next one.
    here.querySelector<HTMLElement>(".add-input")?.focus()
  }
  return (
    <div ref={here}>
      <Show when={asking()}>
        {(asked) => (
          <div class="prompt" ref={(el) => requestAnimationFrame(() => el.scrollIntoView({ block: "nearest" }))}>
            <p class="question">Check back when?</p>
            <p class="hint">“{asked().title}” stays off every day until then.</p>
            <div class="chips">
              <CheckBack today={props.today} class="chip" onPick={(day) => answer(Task.waiting(day))} />
              <button class="chip" onClick={() => answer(undefined)}>Cancel</button>
            </div>
          </div>
        )}
      </Show>
      <AddHere
        placeholder="Waiting on…"
        context={props.context}
        placement={(title) =>
          new Promise((resolve) => {
            // A second one typed before the first is answered waits its turn behind it.
            const ask = () => setAsking({ title, answer: resolve })
            const before = asking()
            if (before === undefined) return ask()
            setAsking({
              ...before,
              answer: (placement) => {
                before.answer(placement)
                queueMicrotask(ask)
              }
            })
          })}
      />
    </div>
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
