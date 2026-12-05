import Foundation
import Server

// whatdo-server            serve (configured by the environment, see Configuration)
// whatdo-server import …   load an exported journal into an empty database (see Import.swift)
// whatdo-server copy <dest.db>, whatdo-server export <dir>   back up DB_SWIFT (see Backup.swift)
let arguments = Array(CommandLine.arguments.dropFirst())
do {
  if arguments.first == "import" {
    try Import.run(Array(arguments.dropFirst()), config: .fromEnvironment())
  } else if arguments.first == "copy", arguments.count == 2 {
    try Backup.copy(Configuration.fromEnvironment().database, to: arguments[1])
  } else if arguments.first == "export", arguments.count == 2 {
    print(try Backup.export(Configuration.fromEnvironment().database, into: arguments[1]))
  } else if let first = arguments.first {
    throw Import.Failure(description: "unknown command \(first): use import, copy <dest.db> or export <dir>")
  } else {
    try await buildApplication(.fromEnvironment()).runService()
  }
} catch {
  FileHandle.standardError.write(Data("whatdo-server: \(error)\n".utf8))
  exit(1)
}
