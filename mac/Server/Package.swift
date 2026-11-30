// swift-tools-version: 6.2
// The WhatDo server (Hummingbird) and the native tests of the shared store. Sources/WhatDoCore, WhatDoWire and
// WhatDoSync link to the Mac's modules, so the server builds the same files the app and the web module do.
import PackageDescription

let package = Package(
  name: "WhatDoServer",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
    .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", from: "2.0.0"),
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
  ],
  targets: [
    .target(name: "WhatDoCore"),
    .target(name: "WhatDoWire", dependencies: ["WhatDoCore"]),
    .target(name: "WhatDoSync", dependencies: ["WhatDoCore", "WhatDoWire"]),
    .testTarget(name: "StoreTests", dependencies: ["WhatDoSync"]),
  ]
)
