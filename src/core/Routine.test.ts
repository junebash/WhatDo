import { describe, expect, it } from "@effect/vitest"
import * as Routine from "./Routine.ts"
import { addDays, LocalDate } from "./LocalDate.ts"
import { Title } from "./Task.ts"

const today = LocalDate.make("2026-11-28")
const ago = (n: number) => addDays(today, -n)

const routine = (rhythm: Routine.Rhythm | undefined, daysAgo: ReadonlyArray<number>, putOff?: Routine.PutOff): Routine.Routine => ({
  id: Routine.RoutineId.make("h"),
  name: Title.make("Clean espresso machine"),
  rhythm,
  days: daysAgo.map(ago),
  putOff,
  archived: false,
  createdAt: 0
})

describe("Routine.status", () => {
  it("rests, then is ready, due on its last day, then late, inside a window", () => {
    const window = { min: 30, max: 90 }
    expect(Routine.status(routine(window, [29]), today)).toEqual({ _tag: "Resting", until: addDays(today, 1) })
    expect(Routine.status(routine(window, [30]), today)).toEqual({ _tag: "Ready", dueBy: addDays(today, 60) })
    expect(Routine.status(routine(window, [90]), today)).toEqual({ _tag: "Due" })
    expect(Routine.status(routine(window, [93]), today)).toEqual({ _tag: "Late", days: 3 })
  })

  it("is due the day a fixed rhythm comes round, with no ready stretch before it", () => {
    expect(Routine.status(routine({ min: 7, max: 7 }, [6]), today)._tag).toBe("Resting")
    expect(Routine.status(routine({ min: 7, max: 7 }, [7]), today)).toEqual({ _tag: "Due" })
  })

  it("is never late without a limit", () => {
    expect(Routine.status(routine({ min: 30 }, [400]), today)).toEqual({ _tag: "Ready", dueBy: undefined })
  })

  it("counts N times a week from the Nth-last time, not the last", () => {
    const thrice = { min: 7, max: 7, times: 3 }
    // Done 1, 2 and 6 days ago: the third-last is 6 days back, so it's ready again tomorrow.
    expect(Routine.status(routine(thrice, [1, 2, 6]), today)).toEqual({ _tag: "Resting", until: addDays(today, 1) })
    // Done 1, 2 and 9 days ago: only two in the last week.
    expect(Routine.status(routine(thrice, [1, 2, 9]), today)).toEqual({ _tag: "Late", days: 2 })
    // Done twice so far: a third is welcome now, and due a week after the first.
    expect(Routine.status(routine(thrice, [0, 1]), today)).toEqual({ _tag: "Ready", dueBy: addDays(today, 6) })
    expect(Routine.status(routine(thrice, [0, 8]), today)).toEqual({ _tag: "Late", days: 1 })
    // Never done: due.
    expect(Routine.status(routine(thrice, []), today)).toEqual({ _tag: "Due" })
  })

  it("waits while put off, and doing it clears the put-off", () => {
    const weekly = { min: 7, max: 7 }
    const putOff = { until: addDays(today, 3), on: ago(1) }
    expect(Routine.status(routine(weekly, [10], putOff), today)).toEqual({ _tag: "PutOff", until: addDays(today, 3) })
    // Done after it was put off: the put-off no longer counts.
    expect(Routine.status(routine(weekly, [0], putOff), today)._tag).toBe("Resting")
    // Its day has come: due again.
    expect(Routine.status(routine(weekly, [10], putOff), addDays(today, 3))._tag).toBe("Late")
  })

  it("ignores days ahead of today", () => {
    expect(Routine.status(routine({ min: 7, max: 7 }, [-2, 10]), today)).toEqual({ _tag: "Late", days: 3 })
  })

  it("never comes due without a rhythm", () => {
    expect(Routine.status(routine(undefined, [500]), today)).toEqual({ _tag: "Whenever" })
  })
})

describe("Routine.byLateness", () => {
  const named = (name: string, rhythm: Routine.Rhythm | undefined, daysAgo: ReadonlyArray<number>) => ({
    ...routine(rhythm, daysAgo),
    name: Title.make(name)
  })
  const order = (routines: ReadonlyArray<Routine.Routine>) => [...routines].sort(Routine.byLateness(today)).map((h) => h.name)

  it("ranks lateness against each routine's rhythm, not in days", () => {
    // 9 days late on every other day is 4.5 gaps; 14 days late on every other month is under a quarter of one.
    const dishes = named("Dishes", { min: 2, max: 2 }, [11])
    const filter = named("HVAC filter", { min: 60, max: 60 }, [74])
    expect(Routine.status(dishes, today)).toEqual({ _tag: "Late", days: 9 })
    expect(Routine.status(filter, today)).toEqual({ _tag: "Late", days: 14 })
    // 3× a week is a time every 7/3 days, so 2 days late is most of a gap.
    const gym = named("Gym", { min: 7, max: 7, times: 3 }, [1, 2, 9])
    const dueToday = named("Due today", { min: 7, max: 7 }, [7])
    expect(order([dueToday, filter, gym, dishes])).toEqual(["Dishes", "Gym", "HVAC filter", "Due today"])
  })

  it("puts ready routines nearest the end of their window first, and never-late ones last", () => {
    // 3 of 7 days left is further from late than 10 of 90.
    const weekly = named("Weekly", { min: 1, max: 7 }, [4])
    const quarterly = named("Quarterly", { min: 30, max: 90 }, [80])
    const open = named("No limit", { min: 30 }, [400])
    expect(order([open, weekly, quarterly])).toEqual(["Quarterly", "Weekly", "No limit"])
  })
})
