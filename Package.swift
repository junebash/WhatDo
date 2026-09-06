// swift-tools-version: 6.2

import PackageDescription

// Swift is retained only for the Linux-capable sync backend. The browser client and its domain
// behavior live under typescript/.
let package = Package(
  name: "WhatDoServer",
  products: [.executable(name: "server", targets: ["server"])],
  dependencies: [
    .package(url: "https://github.com/pointfreeco/swift-parsing", from: "0.15.0"),
    .package(url: "https://github.com/pointfreeco/swift-url-routing", from: "0.6.2"),
    .package(url: "https://github.com/pointfreeco/swift-case-paths", from: "1.1.0"),
    .package(url: "https://github.com/pointfreeco/swift-tagged", from: "0.10.0"),
    .package(url: "https://github.com/pointfreeco/swift-dependencies", from: "1.14.1"),
    .package(url: "https://github.com/hummingbird-project/hummingbird", from: "2.25.0"),
    .package(url: "https://github.com/vapor/postgres-nio", from: "1.33.0"),
    .package(url: "https://github.com/apple/swift-log", from: "1.14.0"),
  ],
  targets: [
    .target(
      name: "SharedUtilities",
      dependencies: [
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "Tagged", package: "swift-tagged"),
      ]
    ),
    .target(
      name: "SharedModels",
      dependencies: ["SharedUtilities", .product(name: "Tagged", package: "swift-tagged")]
    ),
    .target(
      name: "ViewSpec",
      dependencies: [
        "SharedModels", "SharedUtilities",
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "Tagged", package: "swift-tagged"),
      ]
    ),
    .target(
      name: "SharedMutations",
      dependencies: [
        "SharedModels", "SharedUtilities", "ViewSpec",
        .product(name: "Tagged", package: "swift-tagged"),
      ]
    ),
    .target(
      name: "SharedAPI",
      dependencies: [
        "SharedMutations", "SharedUtilities", .product(name: "Parsing", package: "swift-parsing"),
        .product(name: "URLRouting", package: "swift-url-routing"),
        .product(name: "CasePaths", package: "swift-case-paths"),
        .product(name: "Tagged", package: "swift-tagged"),
      ]
    ),
    .target(
      name: "ServerDatabase",
      dependencies: [
        "SharedModels", "SharedMutations", "SharedUtilities", "ViewSpec",
        .product(name: "PostgresNIO", package: "postgres-nio"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "Tagged", package: "swift-tagged"),
      ]
    ),
    .target(
      name: "ServerCore",
      dependencies: [
        "ServerDatabase", "SharedAPI", "SharedMutations", "SharedUtilities",
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "Logging", package: "swift-log"),
        .product(name: "URLRouting", package: "swift-url-routing"),
      ]
    ),
    .executableTarget(
      name: "server",
      dependencies: [
        "ServerCore", "ServerDatabase", .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "Logging", package: "swift-log"),
      ]
    ), .testTarget(name: "SharedModelsTests", dependencies: ["SharedModels", "SharedUtilities"]),
    .testTarget(
      name: "SharedMutationsTests",
      dependencies: [
        "SharedMutations", "SharedModels", "SharedUtilities", "ViewSpec",
        .product(name: "Dependencies", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "SharedAPITests",
      dependencies: [
        "SharedAPI", "SharedMutations", "SharedModels", "SharedUtilities",
        .product(name: "URLRouting", package: "swift-url-routing"),
      ]
    ), .testTarget(name: "SharedUtilitiesTests", dependencies: ["SharedUtilities"]),
    .testTarget(
      name: "ViewSpecTests",
      dependencies: [
        "ViewSpec", "SharedModels", "SharedUtilities",
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "DependenciesTestSupport", package: "swift-dependencies"),
      ]
    ),
    .testTarget(
      name: "ServerDatabaseTests",
      dependencies: [
        "ServerDatabase", "SharedModels", "SharedMutations", "SharedUtilities", "ViewSpec",
        .product(name: "Dependencies", package: "swift-dependencies"),
        .product(name: "Tagged", package: "swift-tagged"),
      ]
    ),
    .testTarget(
      name: "ServerCoreTests",
      dependencies: [
        "ServerCore", "ServerDatabase", "SharedAPI", "SharedMutations", "SharedModels",
        "SharedUtilities", .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "HummingbirdTesting", package: "hummingbird"),
      ]
    ),
  ]
)
