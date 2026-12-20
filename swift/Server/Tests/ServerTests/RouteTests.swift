import HummingbirdTesting
import Server
import Testing

struct RouteTests {
  @Test func retiresTheWebAppButKeepsTheHostedAPI() async throws {
    var config = Configuration()
    config.database = ":memory:"
    config.accountUser = "test"
    let app = try buildApplication(config)
    try await app.test(.router) { client in
      try await client.execute(uri: "/?capture", method: .get) { response in
        #expect(response.status == .gone)
      }
      for path in ["/index.html", "/manifest.webmanifest", "/api/v1/unknown"] {
        try await client.execute(uri: path, method: .get) { response in
          #expect(response.status == .notFound)
        }
      }
      try await client.execute(uri: "/sw.js", method: .get) { response in
        #expect(response.status == .ok)
        #expect(response.headers[.contentType] == "text/javascript")
        #expect(String(buffer: response.body).contains("registration.unregister()"))
      }
      try await client.execute(uri: "/api/v1/hello", method: .get) { response in
        #expect(String(buffer: response.body) == #"{"protocol":1}"#)
      }
      try await client.execute(uri: "/.well-known/oauth-authorization-server", method: .get) { response in
        #expect(response.status == .ok)
        #expect(String(buffer: response.body).contains("/authorize"))
      }
      try await client.execute(uri: "/mcp", method: .post) { response in
        #expect(response.status == .unauthorized)
      }
    }
  }
}
