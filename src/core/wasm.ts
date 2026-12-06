/**
 * The Swift core (swift/Sources/WhatDoCore), built with Embedded Swift as `whatdo-core.wasm` by swift/Embedded/build.sh.
 * Its exports are declared in swift/Embedded/Sources/WhatDoWeb/Exports.swift. Loaded once, before anything imports
 * the domain, so every call is synchronous.
 *
 * Requests and answers are UTF-8 through two buffers in the module's memory; days cross as yyyymmdd integers.
 */

interface Exports {
  readonly memory: WebAssembly.Memory
  readonly _initialize: () => void
  readonly core_input: (size: number) => number
  readonly core_output: () => number
  readonly core_output_size: () => number
  readonly core_apply: (book: number, size: number) => number
  readonly core_release: (book: number) => void
  readonly core_query: (book: number, query: number, today: number, since: number) => number
  readonly core_routine: (today: number, size: number) => number
  readonly core_days_put_off: (firstPlanned: number, scheduled: number, today: number) => number
  readonly core_add_days: (date: number, days: number) => number
  readonly core_days_between: (from: number, to: number) => number
  readonly core_weekday: (date: number) => number
  readonly core_start_of_month: (date: number, months: number) => number
  readonly core_normalize: (size: number) => number
  readonly core_extract: (size: number) => void
  readonly store_open: () => number
  readonly store_input: (store: number, size: number) => number
  readonly store_close: (store: number) => void
}

const url = new URL("./whatdo-core.wasm", import.meta.url)

// In the browser Vite makes the URL an asset of the build, which the service worker precaches. In tests (Node)
// it's the file next to this one, which fetch can't read in Node.
const bytes = url.protocol === "file:"
  ? process.getBuiltinModule("node:fs").readFileSync(url)
  : await (await fetch(url)).arrayBuffer()

const { instance } = await WebAssembly.instantiate(bytes, {
  // The only import Embedded Swift needs: Dictionary's hashing asks for a random seed.
  wasi_snapshot_preview1: {
    random_get: (pointer: number, length: number) => {
      crypto.getRandomValues(new Uint8Array(core.memory.buffer, pointer, length))
      return 0
    }
  }
})
const core = instance.exports as unknown as Exports
core._initialize()

const encoder = new TextEncoder()
const decoder = new TextDecoder()

// Any call into the core can grow its memory, which detaches the `ArrayBuffer` read before it: read
// `core.memory.buffer` only after the calls that return pointers into it.

/** Writes `text` into the input buffer and answers its size in bytes. */
const send = (text: string): number => {
  const encoded = encoder.encode(text)
  const at = core.core_input(encoded.length)
  new Uint8Array(core.memory.buffer, at, encoded.length).set(encoded)
  return encoded.length
}

const received = (): string => {
  const at = core.core_output()
  const size = core.core_output_size()
  return decoder.decode(new Uint8Array(core.memory.buffer, at, size))
}

const fail = (what: string): never => {
  throw new Error(`The Swift core couldn't read ${what}`)
}

/** `YYYY-MM-DD` as the integer yyyymmdd. */
export const pack = (date: string): number => Number(date.slice(0, 4) + date.slice(5, 7) + date.slice(8, 10))

export const unpack = (packed: number): string => {
  const digits = String(packed).padStart(8, "0")
  return `${digits.slice(0, 4)}-${digits.slice(4, 6)}-${digits.slice(6, 8)}`
}

/** Books are held by the core under handles. 0 is the empty book, which is never released. */
export const emptyBook = 0

/**
 * Applies events (in their decoded shape, as JSON) to a book and answers the new book's handle, along with its
 * tasks, projects and routines in order: an id alone for one that didn't change, the whole record otherwise.
 */
export const apply = (book: number, events: ReadonlyArray<unknown>): { readonly book: number; readonly changes: unknown } => {
  const next = core.core_apply(book, send(JSON.stringify(events)))
  if (next < 0) fail("an event")
  return { book: next, changes: JSON.parse(received()) }
}

export const release = (book: number): void => core.core_release(book)

/** Numbered as `Query` in Exports.swift. */
export const Query = {
  scheduledOn: 0,
  doneOn: 1,
  leftovers: 2,
  upcoming: 3,
  backlog: 4,
  waiting: 5,
  checkBack: 6,
  inbox: 7,
  contexts: 8,
  projects: 9,
  routines: 10,
  routinesDoneOn: 11,
  doneBefore: 12,
  routinesOnToday: 13
} as const

export const query = (book: number, which: number, today?: string, since?: string): unknown => {
  if (!core.core_query(book, which, today === undefined ? 0 : pack(today), since === undefined ? 0 : pack(since))) {
    fail("a query")
  }
  return JSON.parse(received())
}

/** A routine's status on `today` and its lateness, from its rhythm, days and put-off. */
export const routine = (record: unknown, today: string): { readonly status: unknown; readonly lateness?: number } => {
  if (!core.core_routine(pack(today), send(JSON.stringify(record)))) fail("a routine")
  return JSON.parse(received())
}

export const daysPutOff = (firstPlanned: string | undefined, scheduled: string | undefined, today: string): number =>
  core.core_days_put_off(
    firstPlanned === undefined ? 0 : pack(firstPlanned),
    scheduled === undefined ? 0 : pack(scheduled),
    pack(today)
  )

export const addDays = (date: string, days: number): string => unpack(core.core_add_days(pack(date), days))
export const daysBetween = (from: string, to: string): number => core.core_days_between(pack(from), pack(to))
export const weekday = (date: string): number => core.core_weekday(pack(date))
export const startOfMonth = (date: string, months: number): string =>
  unpack(core.core_start_of_month(pack(date), months))

export const normalize = (raw: string): string | undefined => core.core_normalize(send(raw)) ? received() : undefined

export const extract = (text: string): { readonly title: string; readonly context?: string } => {
  core.core_extract(send(text))
  return JSON.parse(received())
}

/** A new device store, empty and loading, by handle. */
export const storeOpen = (): number => core.store_open()
export const storeClose = (store: number): void => core.store_close(store)

/**
 * Feeds a device store (WhatDoSync.Store, declared in swift/Embedded/Sources/WhatDoWeb/StoreExports.swift) one
 * input. Answers the commands to run, in order, and, when its book changed, the new book's handle and changes as
 * `apply` reports them.
 */
export const storeInput = (store: number, input: unknown): {
  readonly commands: ReadonlyArray<unknown>
  readonly book?: { readonly book: number; readonly changes: unknown }
} => {
  const handle = core.store_input(store, send(JSON.stringify(input)))
  if (handle < 0) fail("a store input")
  const answer = JSON.parse(received()) as { commands: ReadonlyArray<unknown>; changes?: unknown }
  return handle === 0 ? { commands: answer.commands } : { commands: answer.commands, book: { book: handle, changes: answer.changes } }
}
