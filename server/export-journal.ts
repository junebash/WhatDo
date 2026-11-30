/**
 * Exports the account's journal from a running Bun server, for the Swift server to import (`whatdo-server import`).
 *
 * It does what the MCP endpoint does: reads the account's sync key from the server's database, syncs over /sync into
 * an in-memory journal, and decodes each entry with the event schemas, so Effect's own code does the decryption. It
 * writes `journal.ndjson` (one `{"id","at","event"}` per entry, events in the decoded shape the Swift core reads) and
 * `book.json` (the book the Swift core makes from them here, which the import checks it makes too).
 *
 *   DB=whatdo.db WHATDO_ACCOUNT_USER=<login> APP_PORT=3001 bun server/export-journal.ts <out-dir>
 *
 * Reads only: the server and its database are left as they were.
 */
import { Database } from "bun:sqlite"
import { mkdirSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { Effect, Layer, Schema } from "effect"
import * as EventJournal from "effect/eventlog/EventJournal"
import * as EventLog from "effect/eventlog/EventLog"
import * as TaskBook from "../src/core/TaskBook.ts"
import { TaskEvents } from "../src/core/TaskEvents.ts"
import * as Storage from "../src/store/Storage.ts"
import { TaskStore } from "../src/store/TaskStore.ts"

const out = process.argv[2]
const user = process.env.WHATDO_ACCOUNT_USER
if (!out || !user) {
  console.error("usage: DB=whatdo.db WHATDO_ACCOUNT_USER=<login> APP_PORT=3001 bun server/export-journal.ts <out-dir>")
  process.exit(2)
}
const port = process.env.APP_PORT ?? process.env.PORT ?? "3000"
const row = new Database(process.env.DB ?? "whatdo.db", { readonly: true })
  .query<{ sync_key: string }, [string]>("SELECT sync_key FROM whatdo_account WHERE user = ?")
  .get(user)
if (!row) throw new Error(`No account row for ${user}`)

// Done once the journal stops growing for this long, after at least this long: the server sends the whole store
// right after the socket opens, so a quiet stretch means it has all arrived.
const quietFor = 5_000
const atLeast = 3_000

const program = Effect.gen(function*() {
  const journal = yield* EventJournal.EventJournal
  const started = Date.now()
  let count = -1
  let changedAt = started
  while (true) {
    const now = (yield* journal.entries).length
    if (now !== count) [count, changedAt] = [now, Date.now()]
    if (Date.now() - started >= atLeast && Date.now() - changedAt >= quietFor) break
    yield* Effect.sleep("500 millis")
  }
  const entries = yield* journal.entries
  const lines: Array<string> = []
  const history: Array<TaskBook.Recorded> = []
  let unreadable = 0
  for (const entry of entries) {
    const event = TaskEvents.events[entry.event]
    const payload = event === undefined
      ? undefined
      : yield* Schema.decodeUnknownEffect(event.payloadSchemaBinary)(entry.payload).pipe(Effect.option)
    if (payload === undefined || payload._tag === "None") {
      // The app skips these too (TaskStore's decodeEntry), so the book has never included them.
      unreadable++
      console.error(`skipping unreadable entry ${entry.idString} (${entry.event})`)
      continue
    }
    const decoded = { _tag: entry.event, payload: payload.value } as TaskBook.Recorded["event"]
    lines.push(JSON.stringify({ id: entry.idString, at: entry.createdAtMillis, event: decoded }))
    history.push({ event: decoded, at: entry.createdAtMillis })
  }
  const book = TaskBook.replay(history)
  mkdirSync(out, { recursive: true })
  writeFileSync(join(out, "journal.ndjson"), lines.join("\n") + (lines.length ? "\n" : ""))
  writeFileSync(
    join(out, "book.json"),
    JSON.stringify({ tasks: [...book.tasks.values()], projects: [...book.projects.values()], habits: [...book.habits.values()] })
  )
  console.log(
    `exported ${lines.length} events (${unreadable} unreadable skipped): ${book.tasks.size} tasks, ` +
      `${book.projects.size} projects, ${book.habits.size} habits`
  )
})

await Effect.runPromise(
  program.pipe(
    Effect.provide(
      Storage.syncTo(Effect.succeed(`ws://127.0.0.1:${port}/sync`)).pipe(
        Layer.provideMerge(TaskStore.layer),
        // provideMerge, so the program reads the same journal the sync fills.
        Layer.provideMerge(
          Layer.merge(EventJournal.layerMemory, Layer.succeed(EventLog.Identity, EventLog.decodeIdentityString(row.sync_key)))
        )
      )
    ),
    Effect.scoped
  )
)
process.exit(0)
