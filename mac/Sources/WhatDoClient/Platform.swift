import AppKit
import AuthenticationServices
import Foundation
import Security

extension Connection.Storage {
  /// The session in the login keychain, so signing in outlasts a relaunch and the tokens stay out of plain files.
  static let keychain = Self(
    load: {
      var item: CFTypeRef?
      let query = keychainItem.merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
      guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
        return nil
      }
      return try? JSONDecoder().decode(Session.self, from: data)
    },
    save: { session in
      SecItemDelete(keychainItem as CFDictionary)
      guard let session, let data = try? JSONEncoder().encode(session) else { return }
      let item = keychainItem.merging([
        kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
      ]) { $1 }
      SecItemAdd(item as CFDictionary, nil)
    }
  )
}

private var keychainItem: [CFString: Any] {
  [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: "com.junebash.whatdo",
    kSecAttrAccount: "session",
  ]
}

/// Opens the server's sign-in page in a browser sheet and waits for it to come back to the app's scheme. It shares
/// Safari's cookies, so a Mac already signed in to WhatDo in Safari goes straight to Allow.
@MainActor
final class WebAuthenticator: NSObject, ASWebAuthenticationPresentationContextProviding {
  private var session: ASWebAuthenticationSession?

  static func authenticate(_ url: URL) async throws -> URL {
    try await WebAuthenticator().run(url)
  }

  private func run(_ url: URL) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      // @Sendable, so it isn't main-actor-isolated: AuthenticationServices calls it on an XPC queue.
      let session = ASWebAuthenticationSession(url: url, callback: .customScheme(Connection.callbackScheme)) {
        @Sendable url, error in
        if let url {
          continuation.resume(returning: url)
        } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
          continuation.resume(throwing: CancellationError())
        } else {
          continuation.resume(throwing: error ?? WhatDoError.server("Signing in didn't finish."))
        }
      }
      session.presentationContextProvider = self
      self.session = session
      session.start()
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
  }
}
