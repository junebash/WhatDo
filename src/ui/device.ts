import { Schema } from "effect"
import * as Atom from "effect/reactivity/Atom"
import * as LocalDate from "../domain/LocalDate.ts"
import { todayAtom } from "./atoms.ts"

// What this device remembers between visits. None of it syncs: each device keeps its own.

const read = (key: string) => {
  try {
    return localStorage.getItem(key)
  } catch {
    return null
  }
}

// Storage that's full or switched off only costs the memory, never the action.
const write = (key: string, value: string | undefined) => {
  try {
    if (value === undefined) localStorage.removeItem(key)
    else localStorage.setItem(key, value)
  } catch {}
}

export type SortView = "cards" | "list"

const sortViewKey = "whatdo.sortView"
const chosenSortView = Atom.make<SortView>(read(sortViewKey) === "list" ? "list" : "cards").pipe(Atom.keepAlive)

/** Whether leftovers and the inbox are sorted one card at a time or shown as a list. */
export const sortViewAtom = Atom.writable(
  (get) => get(chosenSortView),
  (ctx, view: SortView) => {
    write(sortViewKey, view)
    ctx.set(chosenSortView, view)
  }
)

/** Days without opening the app on this device before "Welcome back" offers to clear what piled up. */
export const welcomeBackAfterDays = 7

const lastOpenedKey = "whatdo.lastOpened"
const welcomeBackKey = "whatdo.welcomeBack"
const isDay = Schema.is(LocalDate.LocalDate)

const welcomeAnswered = Atom.make(false)

/**
 * True on the day the app is opened again after `welcomeBackAfterDays` or more away, until it's set to false. The
 * day of the return is stored, so the offer survives a reload and lapses by itself the day after.
 */
export const welcomeBackAtom = Atom.writable(
  (get) => {
    const today = get(todayAtom)
    const last = read(lastOpenedKey)
    if (isDay(last) && LocalDate.daysBetween(last, today) >= welcomeBackAfterDays) write(welcomeBackKey, today)
    write(lastOpenedKey, today)
    return !get(welcomeAnswered) && read(welcomeBackKey) === today
  },
  (ctx, _: false) => {
    write(welcomeBackKey, undefined)
    ctx.set(welcomeAnswered, true)
  }
).pipe(Atom.keepAlive)
