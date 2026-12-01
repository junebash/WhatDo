import Dependencies
import Foundation
import Observation
import Sharing
import WhatDoClient

@MainActor
@Observable
public final class SignInModel {
  public var serverText: String
  public private(set) var isSigningIn = false
  public private(set) var error: String?

  @ObservationIgnored public var onSignedIn: @MainActor () -> Void = unimplemented("SignInModel.onSignedIn")
  /// The last server signed in to, offered again after signing out.
  @ObservationIgnored @Shared(.appStorage("server")) private var lastServer = ""
  @ObservationIgnored @Dependency(\.whatDo) private var whatDo

  public init() {
    serverText = ""
    serverText = lastServer.isEmpty ? "https://" : lastServer
  }

  public var canSignIn: Bool { server != nil && !isSigningIn }

  /// What was typed, as a server: "whatdo.example.com" is https://whatdo.example.com.
  var server: URL? {
    let text = serverText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: text.contains("://") ? text : "https://\(text)"),
      url.scheme == "https" || url.scheme == "http", url.host() != nil
    else { return nil }
    return url
  }

  public func signInButtonTapped() async {
    guard let server, !isSigningIn else { return }
    isSigningIn = true
    error = nil
    defer { isSigningIn = false }
    do {
      try await whatDo.signIn(server)
      $lastServer.withLock { $0 = server.absoluteString }
      onSignedIn()
    } catch is CancellationError {
    } catch {
      self.error = error.localizedDescription
    }
  }
}
