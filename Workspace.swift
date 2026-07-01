import ProjectDescription

// One workspace opens the whole project.
//
// For now it contains only the Tuist-generated macOS app project. The local
// SPM package (SharedModels / ... / server) is added here once it exists so a
// single workspace builds both the app and the shared/server code.
let workspace = Workspace(
  name: "WhatDo",
  projects: [
    "."
  ]
)
