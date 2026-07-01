import ProjectDescription

// The WhatDo macOS app target: a thin SwiftUI shell that will host `AppFeature`
// from the local SPM package once that module lands. For now it renders an
// empty window so the workspace has something runnable to verify scaffolding.
let project = Project(
  name: "WhatDo",
  organizationName: "June Bash",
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
      dependencies: []
    )
  ]
)
