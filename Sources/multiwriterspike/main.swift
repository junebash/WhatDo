// multiwriterspike — DO-91 macOS multi-writer spike entry point.
//
// A CLI harness to prove (or disprove) that two separate OS processes can
// concurrently append to the shared client SQLite store — opened via the same
// ``DatabaseClient/bootstrapDatabase(path:configuration:)`` seam the real app
// uses — without corruption or lock errors. Scope is WAL/lock contention only,
// so every write goes through the real ``DatabaseClient/enqueue(_:)`` path
// rather than poking SQLite directly.
//
// Two modes, both driven by the `spike-multi-writer` Justfile recipe:
//   - `writer`: opens the store at a given path and appends real mutations for
//     a fixed iteration count, reporting how many succeeded/failed.
//   - `verify`: opens the same store afterward and checks it is internally
//     consistent and holds every writer's expected rows.

import DatabaseClient
import Dependencies
import Foundation
import SQLiteData
import SharedModels
import SharedMutations
import SharedUtilities

// MARK: - Shared helpers

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data(("multiwriterspike: " + message + "\n").utf8))
  exit(1)
}

/// The value following `name` in `arguments` (`--flag value` style), or `nil`
/// if the flag is absent or has no following value.
func flagValue(_ name: String, in arguments: [String]) -> String? {
  guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
  return arguments[index + 1]
}

/// The GRDB lock-contention behavior under test: `stock` is GRDB's default
/// (`Configuration.busyMode = .immediateError` — a concurrent writer sees
/// `SQLITE_BUSY` immediately instead of waiting); `hardened` is exactly
/// ``WhatDoDatabase/defaultConfiguration``, the same busy-timeout hardening
/// the real app now boots with, so the spike measures precisely what
/// production runs rather than a hand-tuned duplicate of it.
enum ConfigKind: String {
  case stock
  case hardened

  var configuration: Configuration {
    switch self {
    case .stock: return Configuration()
    case .hardened: return WhatDoDatabase.defaultConfiguration
    }
  }
}

// MARK: - Entry point

let arguments = CommandLine.arguments

switch arguments.dropFirst().first {
case "writer":
  let rest = Array(arguments.dropFirst(2))
  guard let path = flagValue("--path", in: rest), let label = flagValue("--label", in: rest),
    let iterationsString = flagValue("--iterations", in: rest),
    let iterations = Int(iterationsString), iterations >= 0,
    let configString = flagValue("--config", in: rest),
    let configKind = ConfigKind(rawValue: configString)
  else {
    fail(
      "usage: multiwriterspike writer --path <path> --label <label> --iterations <non-negative n> --config <stock|hardened>"
    )
  }
  runWriter(path: path, label: label, iterations: iterations, config: configKind)

case "verify":
  let rest = Array(arguments.dropFirst(2))
  guard let path = flagValue("--path", in: rest) else {
    fail("usage: multiwriterspike verify --path <path> --expect <label>=<count> [--expect ...]")
  }
  var expectations: [(label: String, count: Int)] = []
  var seenLabels: Set<String> = []
  var index = 0
  while index < rest.count {
    guard rest[index] == "--expect", index + 1 < rest.count else {
      index += 1
      continue
    }
    let pair = rest[index + 1].split(separator: "=", maxSplits: 1)
    guard pair.count == 2, let count = Int(pair[1]), count >= 0 else {
      fail("bad --expect value (want label=non-negative count): \(rest[index + 1])")
    }
    let label = String(pair[0])
    guard seenLabels.insert(label).inserted else { fail("duplicate --expect label: \(label)") }
    expectations.append((label: label, count: count))
    index += 2
  }
  guard !expectations.isEmpty else { fail("at least one --expect label=count is required") }
  runVerify(path: path, expectations: expectations)

default: fail("usage: multiwriterspike <writer|verify> ...")
}
