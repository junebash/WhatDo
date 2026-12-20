// swift-tools-version: 6.2
// The WhatDo server (Hummingbird) and the native tests of the shared store. Sources/WhatDoCore, WhatDoWire and
// WhatDoSync link to the native clients' modules, so the server builds the same files.
import PackageDescription

let package = Package(
  name: "WhatDoServer",
  platforms: [.macOS(.v15)],
  dependencies: [
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
    .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", from: "2.0.0"),
    .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    .package(url: "https://github.com/apple/swift-http-types.git", from: "1.0.0"),
  ],
  targets: [
    .target(name: "WhatDoCore"),
    .target(name: "WhatDoWire", dependencies: ["WhatDoCore"]),
    .target(name: "WhatDoSync", dependencies: ["WhatDoCore", "WhatDoWire"]),
    // Everything the server does, as a library so the tests drive the same code.
    .target(
      name: "Server",
      dependencies: [
        "WhatDoCore", "WhatDoWire", "WhatDoSync",
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
        .product(name: "GRDB", package: "GRDB.swift"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "HTTPTypes", package: "swift-http-types"),
      ]
    ),
    .executableTarget(name: "whatdo-server", dependencies: ["Server"]),
    .testTarget(name: "VectorTests", dependencies: ["WhatDoCore"]),
    .testTarget(name: "StoreTests", dependencies: ["WhatDoSync"]),
    .testTarget(
      name: "ServerTests",
      dependencies: [
        "Server",
        .product(name: "HummingbirdTesting", package: "hummingbird"),
        .product(name: "HummingbirdWSClient", package: "hummingbird-websocket"),
      ]
    ),
  ]
)
