import { describe, expect, it } from "@effect/vitest"
import { mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import * as TaskBook from "./TaskBook.ts"
import { reproduce, serialize, vectorFiles } from "./vectors.ts"

const root = fileURLToPath(new URL("../../vectors/", import.meta.url))
const generated = vectorFiles()

// `npm run vectors` rewrites the files from the inputs in vectors.ts, removing any it no longer makes.
if (process.env["UPDATE_VECTORS"] === "1") {
  rmSync(join(root, "book"), { recursive: true, force: true })
  for (const [path, content] of Object.entries(generated)) {
    mkdirSync(dirname(join(root, path)), { recursive: true })
    writeFileSync(join(root, path), serialize(content))
  }
}

const committed = readdirSync(root, { recursive: true, encoding: "utf8" }).filter((path) => path.endsWith(".json")).sort()
const read = (path: string): unknown => JSON.parse(readFileSync(join(root, path), "utf8"))

describe("shared test vectors", () => {
  it("are the files the inputs make, byte for byte (run `npm run vectors` after changing either)", () => {
    expect(committed).toEqual(Object.keys(generated).sort())
    for (const [path, content] of Object.entries(generated)) {
      expect(readFileSync(join(root, path), "utf8"), path).toBe(serialize(content))
    }
  })

  it.each(committed)("%s is reproduced by the domain from its inputs alone", (path) => {
    const file = read(path)
    expect(reproduce(path, file)).toEqual(file)
  })

  it.each(committed.filter((path) => path.startsWith("book/")))("%s replays to the same book one event at a time", (path) => {
    const file = read(path) as { events: ReadonlyArray<TaskBook.Recorded> }
    const all = TaskBook.replay(file.events)
    const stepped = file.events.reduce(TaskBook.apply, TaskBook.empty)
    expect([...stepped.tasks.values()]).toEqual([...all.tasks.values()])
    expect([...stepped.projects.values()]).toEqual([...all.projects.values()])
    expect([...stepped.habits.values()]).toEqual([...all.habits.values()])
  })
})
