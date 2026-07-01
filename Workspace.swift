import ProjectDescription

// One workspace opens the whole project.
//
// It contains the Tuist-generated `WhatDo` project, which defines the `WhatDo`
// app and `server` schemes and depends on the local SPM package (declared at
// the repo root in Package.swift). Tuist resolves that dependency and pulls the
// package into the workspace, so a single workspace builds both the app and the
// shared/server code.
let workspace = Workspace(
  name: "WhatDo",
  projects: [
    "."
  ]
)
