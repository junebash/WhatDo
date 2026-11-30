// Loads the Embedded build of WhatDoCore and checks its probe. Usage: node check.mjs WhatDoCore.wasm
import { readFileSync } from "node:fs"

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
