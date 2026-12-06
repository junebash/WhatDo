import ProjectDescription

let deploymentTargets: DeploymentTargets = .multiplatform(iOS: "18.0", macOS: "15.0")

/// A layer of the app below its views. Static, so the app and the tests each link one copy.
func module(_ name: String, dependencies: [TargetDependency]) -> Target {
  .target(
    name: name,
    destinations: [.mac, .iPhone],
    product: .staticFramework,
    bundleId: "com.junebash.whatdo.\(name)",
    deploymentTargets: deploymentTargets,
    sources: ["Sources/\(name)/**"],
    dependencies: dependencies
  )
}

let project = Project(
  name: "WhatDo",
  // The team, so every generate signs with the same identity and the keychain keeps trusting the app.
  settings: .settings(base: ["SWIFT_VERSION": "6.0", "DEVELOPMENT_TEAM": "22X3GA956P"]),
  targets: [
    // Views only: each one renders a model from WhatDoFeatures and forwards what the user did to it. Sources/WhatDo
    // is both apps' views; Mac/ and iOS/ hold each one's app and its window around the places.
    .target(
      name: "WhatDo",
      destinations: .macOS,
      product: .app,
      bundleId: "com.junebash.whatdo",
      deploymentTargets: .macOS("15.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "WhatDo",
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "LSApplicationCategoryType": "public.app-category.productivity",
        // For a server on this Mac during development (http://localhost:3000).
        "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
      ]),
      sources: .sourceFilesList(globs: [.glob("Sources/WhatDo/**", excluding: ["Sources/WhatDo/iOS/**"])]),
      // The AppIcon set is rendered from AppIcon.svg.
      resources: ["Resources/**"],
      entitlements: .dictionary([
        "com.apple.security.app-sandbox": true,
        "com.apple.security.network.client": true,
      ]),
      dependencies: [
        .target(name: "WhatDoCore"),
        .target(name: "WhatDoFeatures"),
        .target(name: "WhatDoStyle"),
        .external(name: "SwiftUINavigation"),
      ],
      settings: .settings(base: [
        // The release tag must be mac-v<MARKETING_VERSION>; Xcode Cloud sets the build number itself.
        "MARKETING_VERSION": "0.1.4",
        "CURRENT_PROJECT_VERSION": "1",
        // Notarization requires it.
        "ENABLE_HARDENED_RUNTIME": "YES",
        // App Store Connect wants the 512pt @2x icon in the ICNS too, not only in Assets.car.
        "ASSETCATALOG_OTHER_FLAGS": "--standalone-icon-behavior all",
      ])
    ),
    .target(
      name: "WhatDoPhone",
      destinations: [.iPhone],
      product: .app,
      productName: "WhatDo",
      bundleId: "com.junebash.whatdo",
      deploymentTargets: .iOS("18.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "WhatDo",
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "UILaunchScreen": ["UIColorName": ""],
        "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait"],
        "ITSAppUsesNonExemptEncryption": false,
        "NSAppTransportSecurity": ["NSAllowsLocalNetworking": true],
      ]),
      sources: .sourceFilesList(globs: [.glob("Sources/WhatDo/**", excluding: ["Sources/WhatDo/Mac/**"])]),
      resources: ["Resources/**"],
      dependencies: [
        .target(name: "WhatDoCore"),
        .target(name: "WhatDoFeatures"),
        .target(name: "WhatDoStyle"),
        .external(name: "SwiftUINavigation"),
      ],
      settings: .settings(base: [
        "MARKETING_VERSION": "0.1.4",
        "CURRENT_PROJECT_VERSION": "1",
        "TARGETED_DEVICE_FAMILY": "1",
      ])
    ),
    // Observable models: every decision the app makes, with no SwiftUI.
    module("WhatDoFeatures", dependencies: [
      .target(name: "WhatDoClient"),
      .target(name: "WhatDoCore"),
      .external(name: "CasePaths"),
      .external(name: "Dependencies"),
      .external(name: "Sharing"),
      .external(name: "SwiftNavigation"),
    ]),
    // The account as a dependency: OAuth sign-in, and this Mac as a device (WhatDoSync's store in SQLite, synced
    // over the server's socket).
    module("WhatDoClient", dependencies: [
      .target(name: "WhatDoCore"),
      .target(name: "WhatDoSync"),
      .sdk(name: "sqlite3", type: .library),
      .external(name: "Dependencies"),
      .external(name: "DependenciesMacros"),
    ]),
    // Tasks, routines and the queries over them. Pure values.
    module("WhatDoCore", dependencies: []),
    module("WhatDoStyle", dependencies: []),
    // The device store and the sync protocol, and the events' JSON, shared with the web module and the server.
    module("WhatDoSync", dependencies: [.target(name: "WhatDoCore"), .target(name: "WhatDoWire")]),
    module("WhatDoWire", dependencies: [.target(name: "WhatDoCore")]),
    .target(
      name: "WhatDoTests",
      destinations: [.mac, .iPhone],
      product: .unitTests,
      bundleId: "com.junebash.whatdo.tests",
      deploymentTargets: deploymentTargets,
      // Vectors holds the Foundation-free checks against /vectors, which Embedded/ builds for Wasm too.
      sources: ["Tests/WhatDoTests/**", "Tests/Vectors/**"],
      // Copied in whole, since Xcode Cloud runs the tests where the repository isn't checked out.
      resources: [.folderReference(path: "../vectors")],
      dependencies: [
        .target(name: "WhatDoClient"),
        .target(name: "WhatDoCore"),
        .target(name: "WhatDoFeatures"),
        .target(name: "WhatDoSync"),
        .external(name: "CustomDump"),
        .external(name: "Dependencies"),
      ]
    ),
  ],
  schemes: [
    // The one scheme Xcode Cloud's Test and Archive actions use.
    .scheme(
      name: "WhatDo",
      buildAction: .buildAction(targets: ["WhatDo"]),
      testAction: .targets(["WhatDoTests"]),
      runAction: .runAction(executable: "WhatDo"),
      archiveAction: .archiveAction(configuration: .release)
    ),
    .scheme(
      name: "WhatDoPhone",
      buildAction: .buildAction(targets: ["WhatDoPhone"]),
      testAction: .targets(["WhatDoTests"]),
      runAction: .runAction(executable: "WhatDoPhone"),
      archiveAction: .archiveAction(configuration: .release)
    ),
  ]
)
