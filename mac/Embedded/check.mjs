// Loads the Embedded build of WhatDoCore and checks its probe and the shared vectors. Usage: node check.mjs WhatDoCore.wasm
import { readdirSync, readFileSync } from "node:fs"

const module = await WebAssembly.compile(readFileSync(process.argv[2]))
const imports = WebAssembly.Module.imports(module).map((i) => `${i.module}.${i.name}`)
const instance = await WebAssembly.instantiate(module, {
  wasi_snapshot_preview1: { random_get: () => 0 }
})
instance.exports._initialize?.()

// One digit each: the three, done today, leftovers, check back, later days, waiting, due, ready, coming up, and 1
// for "Buy milk @Errands" splitting right and tomorrow being 29 Feb 2028.
const expected = 1111111111
const got = instance.exports.probe()
console.log(`imports: ${imports.join(", ")}`)
console.log(`probe: ${got} (expected ${expected})`)
if (got !== expected) process.exit(1)

// Every shared vector (/vectors), checked by the same code as the Mac's VectorTests.
const vectors = new URL("../../vectors/", import.meta.url)
const files = readdirSync(vectors, { recursive: true, encoding: "utf8" }).filter((f) => f.endsWith(".json")).sort()
let failed = 0
for (const file of files) {
  const bytes = readFileSync(new URL(file, vectors))
  const at = instance.exports.vectorBuffer(bytes.length)
  new Uint8Array(instance.exports.memory.buffer, at, bytes.length).set(bytes)
  const differences = instance.exports.vectorCheck(bytes.length)
  if (differences === 0) continue
  failed++
  const report = new Uint8Array(instance.exports.memory.buffer, instance.exports.vectorReport(), instance.exports.vectorReportSize())
  console.log(`${file}: ${differences} differences\n${new TextDecoder().decode(report)}`)
}
console.log(`vectors: ${files.length - failed} of ${files.length} pass`)
if (failed > 0) process.exit(1)
