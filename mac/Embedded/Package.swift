// swift-tools-version: 6.2
// WhatDoCore built with Embedded Swift for Wasm, the target the PWA will load. Sources/WhatDoCore links to the Mac's
// module and Sources/Vectors to the Mac tests' vector checks, so this checks the same files the app builds. WhatDoWeb is
// the module the web app loads (src/core/whatdo-core.wasm). Run build.sh.
import PackageDescription

let embedded: [SwiftSetting] = [.enableExperimentalFeature("Embedded")]

let package = Package(
  name: "WhatDoCoreEmbedded",
  targets: [
    .target(name: "WhatDoCore", swiftSettings: embedded),
    // Events and records as JSON, shared by the web module, the Mac and the server.
    .target(name: "WhatDoWire", dependencies: ["WhatDoCore"], swiftSettings: embedded),
    // The device store and the sync protocol.
    .target(name: "WhatDoSync", dependencies: ["WhatDoCore", "WhatDoWire"], swiftSettings: embedded),
    // The checks the Mac's tests run against the shared vectors (Tests/Vectors).
    .target(name: "Vectors", dependencies: ["WhatDoCore"], swiftSettings: embedded),
    // Calls every query, so Embedded compiles them all rather than only type-checking what's public, and exports
    // the vector checks for check.mjs.
    .executableTarget(
      name: "Probe",
      dependencies: ["WhatDoCore", "WhatDoSync", "Vectors"],
      swiftSettings: embedded,
      // A reactor module exports _initialize and no main. Context's Unicode properties need the stdlib's tables.
      linkerSettings: [
        .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor", "-Xlinker", "-lswiftUnicodeDataTables"])
      ]
    ),
    // The web app's calls into the core, and nothing else: src/core/wasm.ts wraps its exports.
    .executableTarget(
      name: "WhatDoWeb",
      dependencies: ["WhatDoCore", "WhatDoWire"],
      // One file, which Swift would otherwise read as main.swift: its globals would be top-level code, which a reactor
      // never runs.
      swiftSettings: embedded + [.unsafeFlags(["-parse-as-library"])],
      linkerSettings: [
        .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor", "-Xlinker", "-lswiftUnicodeDataTables"])
      ]
    ),
  ]
)
