import CasePaths
import Dependencies
import Observation
import WhatDoClient

/// The whole app: signed out, it asks for a server; signed in, it shows the tasks.
@MainActor
@Observable
public final class AppModel {
  @CasePathable
  public enum Root {
    case signIn(SignInModel)
    case main(MainModel)
  }

  public private(set) var root: Root

  @ObservationIgnored @Dependency(\.whatDo) private var whatDo

  public init() {
    root = .signIn(SignInModel())
    if whatDo.server() == nil { showSignIn() } else { showMain() }
  }

  /// The signed-in part, for menu commands.
  public var main: MainModel? { root[case: \.main] }

  private func showSignIn() {
    let model = withDependencies(from: self) { SignInModel() }
    model.onSignedIn = { [weak self] in self?.showMain() }
    root = .signIn(model)
  }

  private func showMain() {
    let model = withDependencies(from: self) { MainModel() }
    model.onSignedOut = { [weak self] in self?.showSignIn() }
    root = .main(model)
  }
}
