import { Schema } from "effect"
import { addDays, daysBetween, type LocalDate } from "./LocalDate.ts"
import type { Title } from "./Task.ts"

export const HabitId = Schema.String.pipe(Schema.brand("HabitId"))
export type HabitId = typeof HabitId.Type

const Days = Schema.Int.pipe(Schema.check(Schema.isBetween({ minimum: 1, maximum: 3650 })))

/**
 * How often a habit is meant to happen: a window after the last time, from `min` days (the soonest it's worth doing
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
export interface Habit {
  readonly id: HabitId
  readonly name: Title
  readonly rhythm: Rhythm | undefined
  /** Every day it was done, the latest first. */
  readonly days: ReadonlyArray<LocalDate>
  readonly putOff: PutOff | undefined
  /** No longer kept track of. Hidden everywhere, history included. */
  readonly archived: boolean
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

export const status = (habit: Habit, today: LocalDate): Status => {
  const { rhythm, putOff } = habit
  if (rhythm === undefined) return { _tag: "Whenever" }
  const last = habit.days.find((day) => day <= today)
  if (putOff !== undefined && putOff.until > today && (last === undefined || putOff.on > last)) {
    return { _tag: "PutOff", until: putOff.until }
  }
  // Days ahead of today, logged by a clock that ran fast, don't count yet.
  const counted = habit.days.filter((day) => day <= today)
  if (counted.length === 0) return { _tag: "Due" }
  const anchor = counted[(rhythm.times ?? 1) - 1]
  // Done fewer times than it counts: the next one is welcome now, and due a window after the oldest.
  if (anchor !== undefined) {
    const readyAt = addDays(anchor, rhythm.min)
    if (today < readyAt) return { _tag: "Resting", until: readyAt }
  }
  if (rhythm.max === undefined) return { _tag: "Ready", dueBy: undefined }
  const dueBy = addDays(anchor ?? counted[counted.length - 1]!, Math.max(rhythm.max, rhythm.min))
  if (today > dueBy) return { _tag: "Late", days: daysBetween(dueBy, today) }
  return today === dueBy ? { _tag: "Due" } : { _tag: "Ready", dueBy }
}

export const isDue = (status: Status): boolean => status._tag === "Due" || status._tag === "Late"

/**
 * How far past its last day a habit is, counted in its own gaps rather than in days: 9 days late every other day is
 * 4.5, two weeks late every two months is about 0.23. Ready habits count down to 0 the same way, so a week left of a
 * month is -0.25. Undefined when it can't be late, or isn't waiting to be done.
 */
export const lateness = (habit: Habit, today: LocalDate): number | undefined => {
  const { rhythm } = habit
  if (rhythm === undefined) return undefined
  // The usual gap between two times: "3× a week" is a time every 7/3 days.
  const gap = Math.max(rhythm.max ?? rhythm.min, rhythm.min) / (rhythm.times ?? 1)
  const s = status(habit, today)
  switch (s._tag) {
    case "Late":
      return s.days / gap
    case "Due":
      return 0
    case "Ready":
      return s.dueBy === undefined ? undefined : -daysBetween(today, s.dueBy) / gap
    default:
      return undefined
  }
}

/** Sorts habits latest first by `lateness`, those that can't be late last. */
export const byLateness = (today: LocalDate) => (a: Habit, b: Habit): number => {
  const x = lateness(a, today) ?? -Infinity
  const y = lateness(b, today) ?? -Infinity
  return x === y ? 0 : x > y ? -1 : 1
}
