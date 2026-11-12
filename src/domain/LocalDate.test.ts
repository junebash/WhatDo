import { describe, expect, it } from "@effect/vitest"
import * as LocalDate from "./LocalDate.ts"

const d = (s: string) => LocalDate.LocalDate.make(s)

describe("LocalDate", () => {
  it("adds days across month, year and leap-day boundaries", () => {
    expect(LocalDate.addDays(d("2026-01-31"), 1)).toBe("2026-02-01")
    expect(LocalDate.addDays(d("2026-12-31"), 1)).toBe("2027-01-01")
    expect(LocalDate.addDays(d("2028-02-28"), 1)).toBe("2028-02-29")
    expect(LocalDate.addDays(d("2026-03-01"), -1)).toBe("2026-02-28")
  })

  it("is unaffected by daylight-saving transitions", () => {
    expect(LocalDate.addDays(d("2026-03-07"), 2)).toBe("2026-03-09")
    expect(LocalDate.daysBetween(d("2026-11-01"), d("2026-11-02"))).toBe(1)
  })

  it("lays out a month: its days, the weekday it starts on, and the months around it", () => {
    expect(LocalDate.daysOfMonth(d("2028-02-10"))).toHaveLength(29)
    expect(LocalDate.daysOfMonth(d("2026-11-12")).at(0)).toBe("2026-11-01")
    expect(LocalDate.daysOfMonth(d("2026-11-12")).at(-1)).toBe("2026-11-30")
    // 1 November 2026 is a Sunday, 1 December a Tuesday.
    expect(LocalDate.weekday(d("2026-11-01"))).toBe(0)
    expect(LocalDate.weekday(d("2026-12-01"))).toBe(2)
    // From the 31st, so a month with fewer days isn't skipped.
    expect(LocalDate.startOfMonth(d("2027-01-31"), 1)).toBe("2027-02-01")
    expect(LocalDate.startOfMonth(d("2027-01-31"), -1)).toBe("2026-12-01")
  })

  it("reads the local calendar day, not the UTC one", () => {
    expect(LocalDate.fromDate(new Date(2026, 9, 21, 23, 59))).toBe("2026-10-21")
  })

  it("rejects malformed dates", () => {
    expect(() => d("2026-1-1")).toThrow()
  })

  it("counts down to local midnight", () => {
    expect(LocalDate.millisUntilNextDay(new Date(2026, 9, 21, 23, 0))).toBe(60 * 60 * 1000)
  })
})
