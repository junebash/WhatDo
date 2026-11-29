import Dependencies
import DependenciesMacros
import Foundation
import WhatDoCore

/// The WhatDo server, as the app uses it. Live, it signs in with the server's OAuth and calls its MCP tools
/// (server/mcp.ts), acting as one more of the account's devices.
@DependencyClient
public struct WhatDoClient: Sendable {
  /// The server signed in to, or nil while signed out.
  public var server: @Sendable () -> URL? = { nil }
  /// Signs in through the browser, where the server asks for the account's GitHub sign-in and an Allow.
  public var signIn: @Sendable (_ server: URL) async throws -> Void
  public var signOut: @Sendable () async -> Void
  public var book: @Sendable () async throws -> Book
  /// Without a placement, the task goes to the Inbox.
  public var addTask: @Sendable (_ title: String, _ context: String?, _ placement: Placement?) async throws -> Todo.ID
  public var renameTask: @Sendable (_ id: Todo.ID, _ title: String) async throws -> Void
  public var moveTask: @Sendable (_ id: Todo.ID, _ to: Placement) async throws -> Void
  public var setNotes: @Sendable (_ id: Todo.ID, _ notes: String?) async throws -> Void
  public var setContext: @Sendable (_ id: Todo.ID, _ context: String?) async throws -> Void
  /// Records the habit as done on that day, or takes the day back off.
  public var logHabit: @Sendable (_ id: Habit.ID, _ date: LocalDate, _ undone: Bool) async throws -> Void
}

public enum WhatDoError: Error, Equatable, LocalizedError {
  /// The server no longer accepts this Mac's sign-in, or it never signed in.
  case signedOut
  /// The server refused the request, saying why.
  case rejected(String)
  /// Something between here and the server went wrong.
  case server(String)

  public var errorDescription: String? {
    switch self {
    case .signedOut: "You're signed out of WhatDo."
    case .rejected(let message), .server(let message): message
    }
  }
}

extension WhatDoClient: TestDependencyKey {
  public static let testValue = Self()
}

extension DependencyValues {
  public var whatDo: WhatDoClient {
    get { self[WhatDoClient.self] }
    set { self[WhatDoClient.self] = newValue }
  }
}
