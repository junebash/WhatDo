import Foundation
import Testing

/// WhatDoCore gives the TypeScript domain's answers for every shared vector in /vectors (see vectors/README.md). The
/// checks live in Tests/Vectors, without Foundation, so Embedded/build.sh runs the same ones in Wasm.
struct VectorTests {
  /// /vectors, copied into the test bundle by Project.swift.
  static let root = Bundle(for: BundleToken.self).resourceURL!.appending(path: "vectors")

  static let files: [String] = {
    let found = FileManager.default.enumerator(atPath: root.path())?.compactMap { $0 as? String } ?? []
    return found.filter { $0.hasSuffix(".json") }.sorted()
  }()

  @Test func findsTheVectors() {
    #expect(Self.files.count >= 17, "No vectors at \(Self.root.path())")
  }

  @Test(arguments: files) func matchesTheTypeScriptDomain(_ file: String) throws {
    let bytes = try Data(contentsOf: Self.root.appending(path: file))
    let differences = Vectors.check(Array(bytes))
    #expect(differences.isEmpty, "\(file):\n\(differences.prefix(10).joined(separator: "\n"))")
  }
}

private final class BundleToken {}
