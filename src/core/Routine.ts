import { Schema } from "effect"
import type { LocalDate } from "./LocalDate.ts"
import type { Title } from "./Task.ts"
import * as Core from "./wasm.ts"

export const RoutineId = Schema.String.pipe(Schema.brand("RoutineId"))
export type RoutineId = typeof RoutineId.Type

const Days = Schema.Int.pipe(Schema.check(Schema.isBetween({ minimum: 1, maximum: 3650 })))

/**
 * How often a routine is meant to happen: a window after the last time, from `min` days (the soonest it's worth doing
 * again) to `max` days (the latest it should wait). No `max` means no limit, so it's never late. With `times`, the
 * window counts from the `times`-th last time instead, which is how "3× a week" reads: three times in any 7 days.
 */
export const Rhythm = Schema.Struct({
  min: Days,
  max: Schema.optionalKey(Days),
  times: Schema.optionalKey(Schema.Int.pipe(Schema.check(Schema.isBetween({ minimum: 2, maximum: 14 }))))
})
export type Rhythm = typeof Rhythm.Type

/** "Not yet": asked again on `until`. Only counts while it's newer than the last time, so doing it clears it. */
export interface PutOff {
  readonly until: LocalDate
  /** The day it was put off. */
  readonly on: LocalDate
}

/**
 * Something done now and then, kept for "when did I last do that?". It's never planned and never on a day: its
 * rhythm only says when it's due.
 */
export interface Routine {
  readonly id: RoutineId
  readonly name: Title
  readonly rhythm: Rhythm | undefined
  /** Every day it was done, the latest first. */
  readonly days: ReadonlyArray<LocalDate>
  readonly putOff: PutOff | undefined
  /** No longer kept track of. Hidden everywhere, history included. */
  readonly archived: boolean
  /** The day it was put on Today, which it's on only that day. */
  readonly plannedFor?: LocalDate
  readonly createdAt: number
}

export type Status =
  /** No rhythm: it never comes due. */
  | { readonly _tag: "Whenever" }
  /** Too soon since the last time. */
  | { readonly _tag: "Resting"; readonly until: LocalDate }
  | { readonly _tag: "PutOff"; readonly until: LocalDate }
  /** Worth doing; `dueBy` is the last day before it's late, undefined with no limit. */
  | { readonly _tag: "Ready"; readonly dueBy: LocalDate | undefined }
  | { readonly _tag: "Due" }
  | { readonly _tag: "Late"; readonly days: number }

// Worked out by the Swift core (Routine.status and Routine.lateness), once per routine record and day: records are never
// changed in place, and a book keeps the same record for a routine that didn't change.
const worked = new WeakMap<Routine, { readonly today: LocalDate; readonly status: Status; readonly lateness: number | undefined }>()

const work = (routine: Routine, today: LocalDate) => {
  const found = worked.get(routine)
  if (found?.today === today) return found
  const { status, lateness } = Core.routine({ rhythm: routine.rhythm, days: routine.days, putOff: routine.putOff }, today)
  const answer = { today, status: status as Status, lateness }
  worked.set(routine, answer)
  return answer
}

export const status = (routine: Routine, today: LocalDate): Status => work(routine, today).status

export const isDue = (status: Status): boolean => status._tag === "Due" || status._tag === "Late"

/**
 * How far past its last day a routine is, counted in its own gaps rather than in days: 9 days late every other day is
 * 4.5, two weeks late every two months is about 0.23. Ready routines count down to 0 the same way, so a week left of a
 * month is -0.25. Undefined when it can't be late, or isn't waiting to be done.
 */
export const lateness = (routine: Routine, today: LocalDate): number | undefined => work(routine, today).lateness

/** Sorts routines latest first by `lateness`, those that can't be late last. */
export const byLateness = (today: LocalDate) => (a: Routine, b: Routine): number => {
  const x = lateness(a, today) ?? -Infinity
  const y = lateness(b, today) ?? -Infinity
  return x === y ? 0 : x > y ? -1 : 1
}
