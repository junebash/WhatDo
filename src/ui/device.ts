import { Schema } from "effect"
import * as Atom from "effect/reactivity/Atom"
import * as LocalDate from "../domain/LocalDate.ts"
import * as Task from "../domain/Task.ts"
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

/** What Today's "which three matter" has been told on this device today. Each day starts with neither. */
export interface TodayLine {
  /** Picked three or said not now, so it isn't asked again today. */
  readonly answered: boolean
  /** What comes after the three is folded away. */
  readonly folded: boolean
}

const todayLineKey = "whatdo.todayLine"
const StoredTodayLine = Schema.Struct({ day: LocalDate.LocalDate, answered: Schema.Boolean, folded: Schema.Boolean })
const isStoredTodayLine = Schema.is(StoredTodayLine)

const readTodayLine = (): typeof StoredTodayLine.Type | undefined => {
  try {
    const stored: unknown = JSON.parse(read(todayLineKey) ?? "null")
    return isStoredTodayLine(stored) ? stored : undefined
  } catch {
    return undefined
  }
}

const storedTodayLine = Atom.make(readTodayLine()).pipe(Atom.keepAlive)

export const todayLineAtom = Atom.writable(
  (get): TodayLine => {
    const stored = get(storedTodayLine)
    return stored?.day === get(todayAtom) ? stored : { answered: false, folded: false }
  },
  (ctx, change: Partial<TodayLine>) => {
    const next = { ...ctx.get(todayLineAtom), ...change, day: ctx.get(todayAtom) }
    write(todayLineKey, JSON.stringify(next))
    ctx.set(storedTodayLine, next)
  }
)

/** The timer started from Today's Now card: which task, and when its time is up (epoch milliseconds). */
export interface NowTimer {
  readonly id: Task.TaskId
  readonly endsAt: number
}

const nowTimerKey = "whatdo.nowTimer"
const isNowTimer = Schema.is(Schema.Struct({ id: Task.TaskId, endsAt: Schema.Number }))

const readNowTimer = (): NowTimer | undefined => {
  try {
    const stored: unknown = JSON.parse(read(nowTimerKey) ?? "null")
    return isNowTimer(stored) ? stored : undefined
  } catch {
    return undefined
  }
}

const storedNowTimer = Atom.make(readNowTimer()).pipe(Atom.keepAlive)

/** Kept on this device, so a reload keeps the clock running. Undefined while no timer is running. */
export const nowTimerAtom = Atom.writable(
  (get) => get(storedNowTimer),
  (ctx, timer: NowTimer | undefined) => {
    write(nowTimerKey, timer === undefined ? undefined : JSON.stringify(timer))
    ctx.set(storedNowTimer, timer)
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
