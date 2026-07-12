import ProjectDescription

// The WhatDo Tuist project generates two schemes into one workspace so app and
// server open together:
//
//   • `WhatDo` — the macOS app: a thin SwiftUI shell that will host `AppFeature`
//     from the local SPM package once that module lands. For now it renders an
//     empty window so the workspace has something runnable.
//   • `server` — a macOS command-line tool that reuses the package's
//     `Sources/server` entry point and links `ServerCore`. This gives Xcode a
//     first-class, shared `server` scheme for local dev/run. The SPM package
//     remains the single source of truth for the server: `swift build` / `swift
//     run server` build the same code on Linux for deploy.
//
// Both targets depend on products from the local SPM package (declared at the
// repo root in Package.swift), which pulls the whole package into the generated
// workspace.
let project = Project(
  name: "WhatDo",
  organizationName: "June Bash",
  packages: [
    .local(path: ".")
  ],
  targets: [
    .target(
      name: "WhatDo",
      destinations: .macOS,
      product: .app,
      bundleId: "com.junebash.WhatDo",
      deploymentTargets: .macOS("26.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "WhatDo",
        "LSMinimumSystemVersion": "26.0"
      ]),
      sources: ["App/Sources/**"],
      entitlements: .file(path: "App/Resources/WhatDo.entitlements"),
      dependencies: [
        .package(product: "AppFeature")
      ],
      settings: .settings(base: [
        "DEVELOPMENT_TEAM": "A9CHM3ED66",
        "CODE_SIGN_STYLE": "Automatic",
        // Tuist's generated project defaults every target to ad-hoc local
        // signing (`CODE_SIGN_IDENTITY = "-"`), which can't carry the
        // App-Group entitlement (DO-90) — override it here so automatic
        // signing actually picks a Development certificate + profile.
        "CODE_SIGN_IDENTITY": "Apple Development",
      ])
    ),
    .target(
      name: "server",
      destinations: .macOS,
      product: .commandLineTool,
      bundleId: "com.junebash.WhatDo.server",
      deploymentTargets: .macOS("26.0"),
      sources: ["Sources/server/**"],
      dependencies: [
        .package(product: "ServerCore")
      ]
    )
  ]
)
