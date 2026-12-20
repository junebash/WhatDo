import Foundation
import Testing

/// WhatDoCore gives the original domain's answers for every shared vector (see vectors/README.md).
struct VectorTests {
  #if SWIFT_PACKAGE
  static let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    .deletingLastPathComponent().appending(path: "../../../vectors").standardizedFileURL
  #else
  /// /vectors, copied into the test bundle by Project.swift.
  static let root = Bundle(for: BundleToken.self).resourceURL!.appending(path: "vectors")
  #endif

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
