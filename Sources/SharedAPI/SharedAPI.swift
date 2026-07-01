// SharedAPI
//
// The single source of truth for the client↔server sync boundary (PRD §8.12).
// Both sides import this module; neither hand-writes a URL.
//
// The pieces:
//   • SyncRoute            — the endpoints as one enum: push, pull.
//   • SyncRouter           — the swift-url-routing ParserPrinter mapping a
//                            SyncRoute to/from a URL request (see `syncRouter`).
//   • PushRequest/Response — upload a batch; get back accepted + rejected ids.
//   • PullRequest/Response — read the ordered log after a cursor; get the tail
//                            plus the new cursor.
//   • SyncRejectionReason  — why the server refused a mutation (the reject path).
//   • RejectedMutation     — a refused mutation id paired with its reason.
//
// The client embeds a `SyncRoute` to *print* an outgoing request; the server
// *parses* an incoming request back into a `SyncRoute` to dispatch it. Because
// it is the same value driving both directions, request encoding can never drift
// from route matching.
