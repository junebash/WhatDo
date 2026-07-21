import ProjectDescription

// The WhatDo Tuist project generates three schemes into one workspace:
//
//   • `WhatDo` — the macOS app: a thin SwiftUI shell that will host `AppFeature`
//     from the local SPM package once that module lands. For now it renders an
//     empty window so the workspace has something runnable.
//   • `WhatDo-iOS` (DO-16, roadmap P14) — the iOS app: an equally thin shell
//     over the SAME `AppFeature`/`AppView` the macOS app uses (see
//     `App/iOS/Sources/WhatDoApp.swift`'s header for what's shared vs. what
//     differs). Its own bundle id and entitlements file, but the identical
//     App Group, so it opens the identical on-disk store DO-90/DO-100/DO-13
//     already made safe for multi-process, iOS-locked-device access.
//   • `server` — a macOS command-line tool that reuses the package's
//     `Sources/server` entry point and links `ServerCore`. This gives Xcode a
//     first-class, shared `server` scheme for local dev/run. The SPM package
//     remains the single source of truth for the server: `swift build` / `swift
//     run server` build the same code on Linux for deploy.
//
// Every target depends on products from the local SPM package (declared at the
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
        // 22X3GA956P is the "June Bash" personal team's real ID (the OU in the
        // development certs). NOT "A9CHM3ED66" — that string is the *name
        // suffix* of the development certificates ("Apple Development: June
        // Bash (A9CHM3ED66)"), which identifies the cert, not the team.
        // Getting this wrong cost two debugging sessions: Xcode reported the
        // literally-true "No Account for Team A9CHM3ED66", a manual Team-picker
        // fix in Xcode patched only the *generated* pbxproj, and the next
        // `tuist generate` faithfully restored the bad value. See
        // docs/troubleshooting.md.
        "DEVELOPMENT_TEAM": "22X3GA956P",
        "CODE_SIGN_STYLE": "Automatic",
        // Tuist's generated project defaults every target to ad-hoc local
        // signing (`CODE_SIGN_IDENTITY = "-"`), which can't carry the
        // App-Group entitlement (DO-90) — override it here so automatic
        // signing actually picks a Development certificate + profile.
        "CODE_SIGN_IDENTITY": "Apple Development",
      ])
    ),
    .target(
      name: "WhatDo-iOS",
      destinations: .iOS,
      product: .app,
      // Suffixed, not shared with the macOS target's `com.junebash.WhatDo`:
      // these are two separate Tuist targets/products, and giving them
      // identical bundle ids risks Xcode/App-Store-Connect ambiguity for no
      // benefit at this stage (no universal-purchase App Store listing
      // exists yet). App Group membership — the thing that actually matters
      // for shared-store access — comes from the entitlement below, not the
      // bundle id.
      bundleId: "com.junebash.WhatDo.iOS",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "WhatDo",
        "UILaunchScreen": [:]
      ]),
      sources: ["App/iOS/Sources/**"],
      entitlements: .file(path: "App/iOS/Resources/WhatDo.entitlements"),
      dependencies: [
        .package(product: "AppFeature"),
        // DO-12: embed the Share Extension into the iOS app's `PlugIns`.
        // Declaring it as a dependency of the host app is what makes Tuist
        // copy + sign the `.appex` into the app bundle; without this the
        // extension builds but never ships inside the app.
        .target(name: "WhatDoShareExtension"),
      ],
      settings: .settings(base: [
        // Mirrors the macOS target's settings block — see its comment for
        // why each of these three lines is required (the same team/signing
        // pitfall applies to every target in this project, not just `WhatDo`).
        "DEVELOPMENT_TEAM": "22X3GA956P",
        "CODE_SIGN_STYLE": "Automatic",
        "CODE_SIGN_IDENTITY": "Apple Development"
      ])
    ),
    .target(
      // DO-12 (roadmap P15): the Share Extension. Accepts shared text/URLs and
      // writes a Triage action into the SAME App-Group store the iOS app reads
      // (DO-13/DO-16), offline-first — the app syncs it up later. Links only
      // `CaptureFeature` (+ transitive `SyncEngine`) and `DatabaseClient`, not
      // the whole client stack, to stay inside an extension's memory ceiling
      // (DO-100). Its own bundle id — a suffix of the host app's, as iOS
      // requires for an embedded extension — but the identical App Group.
      name: "WhatDoShareExtension",
      destinations: .iOS,
      product: .appExtension,
      bundleId: "com.junebash.WhatDo.iOS.Share",
      deploymentTargets: .iOS("26.0"),
      infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "WhatDo",
        "NSExtension": [
          "NSExtensionPointIdentifier": "com.apple.share-services",
          // Module-qualified on purpose: a bare `ShareViewController` won't
          // resolve at launch and the extension silently fails to appear.
          "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ShareViewController",
          "NSExtensionAttributes": [
            // Offer WhatDo in the share sheet only for the content it can
            // actually capture: selected text, a web URL, or a web page.
            "NSExtensionActivationRule": [
              "NSExtensionActivationSupportsText": true,
              "NSExtensionActivationSupportsWebURLWithMaxCount": 1,
              "NSExtensionActivationSupportsWebPageWithMaxCount": 1,
            ]
          ],
        ],
      ]),
      sources: ["App/iOS/ShareExtension/Sources/**"],
      entitlements: .file(path: "App/iOS/ShareExtension/Resources/ShareExtension.entitlements"),
      dependencies: [
        .package(product: "CaptureFeature"),
        .package(product: "DatabaseClient"),
      ],
      settings: .settings(base: [
        // Every target in this project needs the same team/signing block —
        // see the macOS `WhatDo` target's comment for the A9CHM3ED66 trap.
        "DEVELOPMENT_TEAM": "22X3GA956P",
        "CODE_SIGN_STYLE": "Automatic",
        "CODE_SIGN_IDENTITY": "Apple Development"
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
