import Hummingbird
import Logging
import ServerDatabase

/// Assemble the WhatDo server's Hummingbird `Application`: the router (health +
/// sync endpoints), request logging, and the injected ``ServerDatabase/MutationStore``.
///
/// Doesn't start the server — call `.runService()` (or `.run()`) on the result,
/// as `server/main.swift` does.
public func buildApplication(
  mutationStore: some MutationStore,
  logger: Logger = Logger(label: "whatdo.server"),
  configuration: ApplicationConfiguration = ApplicationConfiguration(serverName: "whatdo-server")
) -> some ApplicationProtocol {
  let router = Router(context: BasicRequestContext.self)
  router.addMiddleware { LogRequestsMiddleware(.info) }

  router.get("health", use: handleHealth)

  let sync = SyncEndpoints(mutationStore: mutationStore)
  router.post("sync/push", use: sync.handlePush)
  router.post("sync/pull", use: sync.handlePull)

  return Application(router: router, configuration: configuration, logger: logger)
}
