import { createSignal, For, Show } from "solid-js"
import * as LocalDate from "../domain/LocalDate.ts"

// 0 for Sunday. A browser that doesn't say gets Sunday.
const firstWeekday = (): number => {
  const locale = new Intl.Locale(navigator.language) as Intl.Locale & {
    readonly getWeekInfo?: () => { readonly firstDay: number }
    readonly weekInfo?: { readonly firstDay: number }
  }
  return ((locale.getWeekInfo?.() ?? locale.weekInfo)?.firstDay ?? 7) % 7
}

// The calendar opens below its chip, which near the bottom of the screen is out of view or under the capture bar
// (which is fixed there, and lifted above the keyboard while typing). Not `scrollIntoView`: iOS Safari counts what
// lies under its floating toolbar as in view.
const reveal = (el: HTMLElement) => {
  // In a sheet it's the sheet that scrolls, and the page behind it must stay put.
  if (el.closest("dialog")) return el.scrollIntoView({ block: "nearest", behavior: "smooth" })
  const { top, bottom } = el.getBoundingClientRect()
  // From the line floating above the bar while that's up; one that isn't shown has no box.
  const covering = document.querySelector(".captured")?.getClientRects()[0] ??
    document.querySelector(".capture")?.getBoundingClientRect()
  const covered = covering?.top ?? window.innerHeight
  const hidden = Math.min(bottom + 16 - Math.min(covered, window.innerHeight), top)
  if (hidden > 0) window.scrollBy({ top: hidden, behavior: "smooth" })
}

/**
 * A chip that opens a month calendar under it; tapping a day picks it.
 *
 * Not `<input type="date">`: iOS reports today as chosen the moment its picker opens and offers days before
 * `min`, and Chrome opens its picker only from the field's icon, so "the user picked a day" can't be read from
 * the input's events the same way on every platform.
 */
export function DayPicker(props: {
  readonly label: string
  /** The button's class, where a chip doesn't fit. */
  readonly class?: string | undefined
  readonly today: LocalDate.LocalDate
  /** The first day that can be picked. */
  readonly min: LocalDate.LocalDate
  /** The last day that can be picked, if any. */
  readonly max?: LocalDate.LocalDate | undefined
  readonly selected?: LocalDate.LocalDate | undefined
  /** The button stands for where things are now, among others that do: its label names the day picked earlier. */
  readonly current?: boolean | undefined
  readonly onPick: (day: LocalDate.LocalDate) => void
}) {
  // The first day of the month on show; undefined while the calendar is closed.
  const [month, setMonth] = createSignal<LocalDate.LocalDate>()
  let chip!: HTMLButtonElement
  let grid!: HTMLDivElement

  const first = firstWeekday()
  const weekdays = () => {
    const start = LocalDate.addDays(props.today, first - LocalDate.weekday(props.today))
    return Array.from({ length: 7 }, (_, i) => LocalDate.display(LocalDate.addDays(start, i), { weekday: "short" }))
  }

  const toggle = () => {
    const from = props.selected !== undefined && props.selected >= props.min ? props.selected : props.max ?? props.min
    setMonth(month() === undefined ? LocalDate.startOfMonth(from) : undefined)
  }
  // Focus goes back to the chip instead of being dropped along with the day that had it.
  const close = () => {
    setMonth(undefined)
    chip.focus()
  }
  const pick = (day: LocalDate.LocalDate) => {
    close()
    props.onPick(day)
  }
  // On the button and in the calendar, wherever the focus is while it's open. Only the calendar goes: in a sheet,
  // Escape would otherwise close the sheet as well.
  const escape = (e: KeyboardEvent) => {
    if (e.key !== "Escape" || month() === undefined) return
    e.preventDefault()
    close()
  }

  const step = (e: KeyboardEvent, day: LocalDate.LocalDate) => {
    const by = ({ ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 } as Record<string, number>)[e.key]
    if (by === undefined) return
    e.preventDefault()
    const to = LocalDate.addDays(day, by)
    if (to < props.min || (props.max !== undefined && to > props.max)) return
    setMonth(LocalDate.startOfMonth(to))
    queueMicrotask(() => grid.querySelector<HTMLElement>(`[data-day="${to}"]`)?.focus())
  }

  return (
    <>
      <button
        type="button"
        class={props.class ?? "chip"}
        ref={chip}
        aria-expanded={month() !== undefined}
        aria-current={props.current === true ? "true" : undefined}
        onClick={toggle}
        onKeyDown={escape}
      >
        {props.label}
      </button>
      <Show when={month()}>
        {(month) => (
          <div
            class="calendar"
            ref={(el) => queueMicrotask(() => reveal(el))}
            role="group"
            aria-label="Pick a day"
            onKeyDown={escape}
          >
            <div class="calendar-head">
              <span aria-live="polite">{LocalDate.display(month(), { month: "long", year: "numeric" })}</span>
              <button
                type="button"
                class="calendar-nav"
                aria-label="Previous month"
                // Nothing before the month `min` is in can be picked.
                disabled={month() <= props.min}
                onClick={() => setMonth(LocalDate.startOfMonth(month(), -1))}
              >
                ‹
              </button>
              <button
                type="button"
                class="calendar-nav"
                aria-label="Next month"
                disabled={props.max !== undefined && LocalDate.startOfMonth(month(), 1) > props.max}
                onClick={() => setMonth(LocalDate.startOfMonth(month(), 1))}
              >
                ›
              </button>
            </div>
            <div class="calendar-grid" ref={grid}>
              <For each={weekdays()}>{(name) => <span class="calendar-weekday" aria-hidden="true">{name}</span>}</For>
              <For each={LocalDate.daysOfMonth(month())}>
                {(day, i) => (
                  <button
                    type="button"
                    class="calendar-day"
                    classList={{ today: day === props.today }}
                    style={{ "grid-column-start": i() === 0 ? (LocalDate.weekday(day) - first + 7) % 7 + 1 : undefined }}
                    data-day={day}
                    disabled={day < props.min || (props.max !== undefined && day > props.max)}
                    aria-pressed={day === props.selected}
                    aria-label={LocalDate.display(day, { weekday: "long", month: "long", day: "numeric" })}
                    onClick={() => pick(day)}
                    onKeyDown={(e) => step(e, day)}
                  >
                    {Number(day.slice(8))}
                  </button>
                )}
              </For>
            </div>
          </div>
        )}
      </Show>
    </>
  )
}
