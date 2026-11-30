// swift-tools-version: 6.2
// WhatDoCore built with Embedded Swift for Wasm, the target the PWA will load. Sources/WhatDoCore links to the Mac's
// module, so this checks the same files the app builds. Run build.sh.
import PackageDescription

let embedded: [SwiftSetting] = [.enableExperimentalFeature("Embedded")]

let package = Package(
  name: "WhatDoCoreEmbedded",
  targets: [
    .target(name: "WhatDoCore", swiftSettings: embedded),
    // Calls every query, so Embedded compiles them all rather than only type-checking what's public.
    .executableTarget(
      name: "Probe",
      dependencies: ["WhatDoCore"],
      swiftSettings: embedded,
      // A reactor module exports _initialize and no main. Context's Unicode properties need the stdlib's tables.
      linkerSettings: [
        .unsafeFlags(["-Xclang-linker", "-mexec-model=reactor", "-Xlinker", "-lswiftUnicodeDataTables"])
      ]
    ),
  ]
)
