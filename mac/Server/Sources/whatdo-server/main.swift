import Foundation
import Server

// whatdo-server            serve (configured by the environment, see Configuration)
// whatdo-server import …   load an exported journal into an empty database (see Import.swift)
let arguments = Array(CommandLine.arguments.dropFirst())
do {
  if arguments.first == "import" {
    try Import.run(Array(arguments.dropFirst()), config: .fromEnvironment())
  } else {
    try await buildApplication(.fromEnvironment()).runService()
  }
} catch {
  FileHandle.standardError.write(Data("whatdo-server: \(error)\n".utf8))
  exit(1)
}
