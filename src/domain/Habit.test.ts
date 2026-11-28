import { describe, expect, it } from "@effect/vitest"
import * as Habit from "./Habit.ts"
import { addDays, LocalDate } from "./LocalDate.ts"
import { Title } from "./Task.ts"

const today = LocalDate.make("2026-11-28")
const ago = (n: number) => addDays(today, -n)

const habit = (rhythm: Habit.Rhythm | undefined, daysAgo: ReadonlyArray<number>, putOff?: Habit.PutOff): Habit.Habit => ({
  id: Habit.HabitId.make("h"),
  name: Title.make("Clean espresso machine"),
  rhythm,
  days: daysAgo.map(ago),
  putOff,
  archived: false,
  createdAt: 0
})

describe("Habit.status", () => {
  it("rests, then is ready, due on its last day, then late, inside a window", () => {
    const window = { min: 30, max: 90 }
    expect(Habit.status(habit(window, [29]), today)).toEqual({ _tag: "Resting", until: addDays(today, 1) })
    expect(Habit.status(habit(window, [30]), today)).toEqual({ _tag: "Ready", dueBy: addDays(today, 60) })
    expect(Habit.status(habit(window, [90]), today)).toEqual({ _tag: "Due" })
    expect(Habit.status(habit(window, [93]), today)).toEqual({ _tag: "Late", days: 3 })
  })

  it("is due the day a fixed rhythm comes round, with no ready stretch before it", () => {
    expect(Habit.status(habit({ min: 7, max: 7 }, [6]), today)._tag).toBe("Resting")
    expect(Habit.status(habit({ min: 7, max: 7 }, [7]), today)).toEqual({ _tag: "Due" })
  })

  it("is never late without a limit", () => {
    expect(Habit.status(habit({ min: 30 }, [400]), today)).toEqual({ _tag: "Ready", dueBy: undefined })
  })

  it("counts N times a week from the Nth-last time, not the last", () => {
    const thrice = { min: 7, max: 7, times: 3 }
    // Done 1, 2 and 6 days ago: the third-last is 6 days back, so it's ready again tomorrow.
    expect(Habit.status(habit(thrice, [1, 2, 6]), today)).toEqual({ _tag: "Resting", until: addDays(today, 1) })
    // Done 1, 2 and 9 days ago: only two in the last week.
    expect(Habit.status(habit(thrice, [1, 2, 9]), today)).toEqual({ _tag: "Late", days: 2 })
    // Done twice so far: a third is welcome now, and due a week after the first.
    expect(Habit.status(habit(thrice, [0, 1]), today)).toEqual({ _tag: "Ready", dueBy: addDays(today, 6) })
    expect(Habit.status(habit(thrice, [0, 8]), today)).toEqual({ _tag: "Late", days: 1 })
    // Never done: due.
    expect(Habit.status(habit(thrice, []), today)).toEqual({ _tag: "Due" })
  })

  it("waits while put off, and doing it clears the put-off", () => {
    const weekly = { min: 7, max: 7 }
    const putOff = { until: addDays(today, 3), on: ago(1) }
    expect(Habit.status(habit(weekly, [10], putOff), today)).toEqual({ _tag: "PutOff", until: addDays(today, 3) })
    // Done after it was put off: the put-off no longer counts.
    expect(Habit.status(habit(weekly, [0], putOff), today)._tag).toBe("Resting")
    // Its day has come: due again.
    expect(Habit.status(habit(weekly, [10], putOff), addDays(today, 3))._tag).toBe("Late")
  })

  it("ignores days ahead of today", () => {
    expect(Habit.status(habit({ min: 7, max: 7 }, [-2, 10]), today)).toEqual({ _tag: "Late", days: 3 })
  })

  it("never comes due without a rhythm", () => {
    expect(Habit.status(habit(undefined, [500]), today)).toEqual({ _tag: "Whenever" })
  })
})
