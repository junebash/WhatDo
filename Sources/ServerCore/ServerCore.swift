// ServerCore
//
// The Hummingbird HTTP application that hosts the sync endpoints (PRD §8.10).
//
// ``buildApplication(mutationStore:logger:configuration:)`` assembles a
// Hummingbird `Router`/`Application` wired to a ``ServerDatabase/MutationStore``.
// The pieces:
//
//   • `GET /health`        — liveness probe (``HealthHandler``).
//   • `POST /sync/push`    — upload a batch of mutations (``SyncEndpoints``).
//   • `POST /sync/pull`    — read the ordered log after a cursor.
//
// The push/pull handlers never hand-decode JSON bodies themselves: every
// incoming request is converted to a `URLRequestData` (``requestData(for:context:)``)
// and run through the *same* `SharedAPI.syncRouter` the client uses to print its
// requests, so request shape and dispatch can never drift between the two
// sides. Response payloads are the shared `PushResponse`/`PullResponse` DTOs,
// encoded with `JSONEncoder.whatDo` — the identical wire format the client
// decodes.
