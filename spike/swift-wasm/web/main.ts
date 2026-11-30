// Spike page: ?variant=<name> loads one Swift core, checks it against the TS domain, and times it. With no
// variant it links each one, so every measurement starts from a fresh page.
import * as Habit from "../../../src/domain/Habit.ts"
import { addDays, daysBetween, LocalDate } from "../../../src/domain/LocalDate.ts"
import { load } from "./swiftCore.ts"

const variants = ["embedded", "stdlib", "essentials", "foundation"]
const out = document.getElementById("out")!
const variant = new URLSearchParams(location.search).get("variant")

// Deterministic habits that hit every status: windows, fixed rhythms, N-times, put-offs, future days, leap years.
const random = (seed: number) => () => ((seed = (seed * 1103515245 + 12345) % 2 ** 31) / 2 ** 31)
const makeHabits = (count: number, today: LocalDate, seed = 7) => {
  const r = random(seed)
  const int = (lo: number, hi: number) => lo + Math.floor(r() * (hi - lo + 1))
  return Array.from({ length: count }, (_, i) => {
    const min = int(1, 60)
    const rhythm = r() < 0.1 ? undefined : {
      min,
      ...(r() < 0.8 ? { max: min + int(0, 60) } : {}),
      ...(r() < 0.3 ? { times: int(2, 5) } : {})
    }
    const days = Array.from({ length: int(0, 8) }, () => addDays(today, -int(-3, 400))).sort().reverse()
    const putOff = r() < 0.2 ? { until: addDays(today, int(-5, 10)), on: addDays(today, -int(0, 30)) } : undefined
    return { id: `h${i}`, name: `Habit ${i}`, rhythm, days, putOff, archived: false, createdAt: 0 } as unknown as Habit.Habit
  })
}
const request = (today: LocalDate, habits: ReadonlyArray<Habit.Habit>) => ({
  today,
  habits: habits.map(({ rhythm, days, putOff }) => ({ rhythm, days, putOff }))
})
const median = (xs: number[]) => [...xs].sort((a, b) => a - b)[Math.floor(xs.length / 2)]!
const time = (runs: number, body: () => void) => {
  const samples: number[] = []
  for (let i = 0; i < runs; i++) {
    const t = performance.now()
    body()
    samples.push(performance.now() - t)
  }
  return median(samples)
}

const run = async (name: string) => {
  const navStart = performance.now()
  const { core, compileMs, instantiateMs, wasmBytes } = await load(`./${name}.wasm`)
  const readyMs = performance.now() - navStart

  const today = LocalDate.make("2028-02-28")
  const fifty = makeHabits(50, today)
  const t = performance.now()
  core.statuses(request(today, fifty))
  const firstCallMs = performance.now() - t

  // Parity with the TS domain on 5,000 habits and three "today"s, one across a leap day.
  let mismatches = 0
  const examples: unknown[] = []
  for (const day of ["2028-02-28", "2028-03-01", "2026-12-31"].map((d) => LocalDate.make(d))) {
    const habits = makeHabits(5000, day, day.length + Number(day.slice(-2)))
    const swift = core.statuses(request(day, habits))
    habits.forEach((habit, i) => {
      // Key order differs (JSONEncoder doesn't keep it), so compare sorted entries.
      const canonical = (value: unknown) => JSON.stringify(Object.entries(JSON.parse(JSON.stringify(value))).sort())
      const expected = canonical(Habit.status(habit, day))
      const actual = canonical(swift[i])
      if (expected !== actual) {
        mismatches++
        if (examples.length < 3) examples.push({ day, habit, expected, actual })
      }
    })
  }

  const thousand = makeHabits(1000, today)
  const results = {
    variant: name,
    userAgent: navigator.userAgent,
    wasmBytesOverWire: wasmBytes,
    compileMs: +compileMs.toFixed(1),
    instantiateMs: +instantiateMs.toFixed(1),
    readyMs: +readyMs.toFixed(1),
    firstCall50Ms: +firstCallMs.toFixed(2),
    parity: { checked: 15000, mismatches, examples },
    coarse50: {
      swiftMs: +time(200, () => core.statuses(request(today, fifty))).toFixed(3),
      tsMs: +time(200, () => fifty.map((h) => Habit.status(h, today))).toFixed(3)
    },
    coarse1000: {
      swiftMs: +time(50, () => core.statuses(request(today, thousand))).toFixed(3),
      tsMs: +time(50, () => thousand.map((h) => Habit.status(h, today))).toFixed(3)
    },
    // 100,000 tiny crossings vs the same arithmetic in TS: what a chatty interface would pay.
    fine100k: {
      swiftMs: +time(5, () => {
        for (let i = 0; i < 100_000; i++) core.daysUntil(20280228, 20290101 + (i % 28))
      }).toFixed(2),
      tsMs: +time(5, () => {
        for (let i = 0; i < 100_000; i++) daysBetween(today, LocalDate.make(`2029-01-${String(1 + (i % 28)).padStart(2, "0")}`))
      }).toFixed(2)
    },
    memoryBytes: core.memoryBytes()
  }
  ;(window as unknown as { results: unknown }).results = results
  out.textContent = JSON.stringify(results, null, 2)
  document.title = `done ${name}`
}

if (variant) {
  run(variant).catch((error) => {
    out.textContent = `FAILED: ${error?.stack ?? error}`
    document.title = `failed ${variant}`
  })
} else {
  out.innerHTML = variants.map((v) => `<a href="?variant=${v}">${v}</a>`).join(" · ")
}
