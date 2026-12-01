import { Clock, Effect, Schema } from "effect"
import * as Core from "./wasm.ts"

/** A calendar day in the user's own time zone, as `YYYY-MM-DD`. Sorts correctly as a string. */
export const LocalDate = Schema.String.pipe(
  Schema.check(Schema.isPattern(/^\d{4}-\d{2}-\d{2}$/)),
  Schema.brand("LocalDate")
)
export type LocalDate = typeof LocalDate.Type

const pad = (n: number, width: number) => String(n).padStart(width, "0")

const format = (year: number, month: number, day: number) =>
  `${pad(year, 4)}-${pad(month, 2)}-${pad(day, 2)}` as LocalDate

export const fromDate = (date: Date): LocalDate =>
  format(date.getFullYear(), date.getMonth() + 1, date.getDate())

export const today: Effect.Effect<LocalDate> = Effect.map(
  Clock.currentTimeMillis,
  (millis) => fromDate(new Date(millis))
)

// Calendar arithmetic is the Swift core's (LocalDate in swift/Sources/WhatDoCore), which counts days, so daylight-saving
// shifts can't skip or repeat one. Only reading the clock and writing a day out for the locale happen here.

export const addDays = (date: LocalDate, days: number): LocalDate => Core.addDays(date, days) as LocalDate

export const daysBetween = (from: LocalDate, to: LocalDate): number => Core.daysBetween(from, to)

export const millisUntilNextDay = (now: Date): number => {
  const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1)
  return midnight.getTime() - now.getTime()
}

/** 0 for Sunday through 6 for Saturday. */
export const weekday = (date: LocalDate): number => Core.weekday(date)

/** The first day of the month `date` is in, or of the month `months` after it. */
export const startOfMonth = (date: LocalDate, months = 0): LocalDate => Core.startOfMonth(date, months) as LocalDate

/** Every day of the month `date` is in, in order. */
export const daysOfMonth = (date: LocalDate): ReadonlyArray<LocalDate> => {
  const first = startOfMonth(date)
  return Array.from({ length: daysBetween(first, startOfMonth(date, 1)) }, (_, i) => addDays(first, i))
}

/** The day written out for the user's locale, with the parts `options` asks for. */
export const display = (date: LocalDate, options: Intl.DateTimeFormatOptions): string => {
  const [year, month, day] = date.split("-").map(Number) as [number, number, number]
  return new Date(Date.UTC(year, month - 1, day)).toLocaleDateString(undefined, { ...options, timeZone: "UTC" })
}

/** Human label relative to `today`: "Today", "Tomorrow", "Yesterday", weekday within a week, else a short date. */
export const label = (date: LocalDate, today: LocalDate): string => {
  const offset = daysBetween(today, date)
  if (offset === 0) return "Today"
  if (offset === 1) return "Tomorrow"
  if (offset === -1) return "Yesterday"
  if (offset > 1 && offset < 7) return display(date, { weekday: "long" })
  return display(date, { weekday: "short", month: "short", day: "numeric" })
}

/** A day that isn't ahead, to end a phrase such as "Planned …": "today", "yesterday", the weekday within a week, else a short date. */
export const ago = (date: LocalDate, today: LocalDate): string => {
  const days = daysBetween(date, today)
  if (days <= 0) return "today"
  if (days === 1) return "yesterday"
  if (days < 7) return display(date, { weekday: "long" })
  return display(date, { month: "short", day: "numeric" })
}
