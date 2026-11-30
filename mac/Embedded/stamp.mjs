// Prints a hash of every source the web module (src/core/whatdo-core.wasm) is built from. build.sh writes it next to
// the module, and src/core/vectors.test.ts fails when it no longer matches, so a Swift change can't ship without
// rebuilding the module. Usage: node stamp.mjs
import { createHash } from "node:crypto"
import { readdirSync, readFileSync } from "node:fs"

const here = new URL("./", import.meta.url)
const swift = (dir) =>
  readdirSync(new URL(dir, here)).filter((name) => name.endsWith(".swift")).sort().map((name) => `${dir}${name}`)
const sources = [
  ...swift("../Sources/WhatDoCore/"),
  ...swift("../Sources/WhatDoWire/"),
  ...swift("../Sources/WhatDoSync/"),
  ...swift("Sources/WhatDoWeb/"),
  "Package.swift",
  "build.sh"
]
const hash = createHash("sha256")
for (const path of sources) hash.update(`${path}\n`).update(readFileSync(new URL(path, here)))
console.log(hash.digest("hex"))
