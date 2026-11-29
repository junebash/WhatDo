# WhatDo for Mac

A native Mac client for the WhatDo server. It signs in like any MCP client
(the server's OAuth at `/authorize`, see the root README's MCP section) and
reads and changes tasks through the server's `/mcp` tools, so it's one more of
the account's devices. It needs a server with `WHATDO_ACCOUNT_USER` set.

It has the Inbox, Today (with the day's three and "If there's time"), Later
and Habits. The capture field under them (⌘N) files to the Inbox, `@context`
included, with "Do today" for the task just captured. Clicking a task opens its
sheet: rename it, edit its notes or context, or move it. It refreshes every 30
seconds and on ⌘R, since the server doesn't push to MCP clients.

```sh
cd mac
mise install          # the Tuist version in mise.toml (or: brew install tuist)
tuist install         # fetch Swift packages
tuist generate        # make WhatDo.xcworkspace and open it
```

Signing in opens the server in a browser sheet: sign in with GitHub if asked,
then Allow. The session stays in the login keychain. Give the WhatDo target your
team under Signing & Capabilities. An ad-hoc (Sign to Run Locally) build gets a
new identity each time it's built, so macOS asks for the keychain password after
every rebuild.

To try it against a local server, which has no oauth2-proxy in front of it to
sign in through, put something in front of it that sets `X-Forwarded-User` to
`WHATDO_ACCOUNT_USER` and keeps the `Host` header, and sign in to that address.

## How it fits together

```
Sources/WhatDoCore      Values: tasks, placements, habits, Book and its queries
                        (todayPlan, inbox, later, habitGroups), Context.extract
Sources/WhatDoClient    WhatDoClient, a swift-dependencies client; live, an actor
                        that does OAuth (PKCE, rotating refresh tokens) and MCP calls
Sources/WhatDoFeatures  @Observable models: AppModel, SignInModel, MainModel,
                        TaskDetailModel. Every decision the app makes, no SwiftUI
Sources/WhatDo          SwiftUI views that render a model and call its methods
Tests/WhatDoTests       Swift Testing: queries, server JSON, token refresh, models
```

- **Views stay dumb.** A view reads a model's state and calls a method named for
  what the user did (`captureSubmitted()`, `didItButtonTapped(_:)`). Logic
  lives in the models and in `Book`'s queries, where tests reach it.
- **Navigation is state.** What a model presents is one optional
  `@CasePathable enum Destination` (the task sheet, an alert), and views bind to
  its cases with swift-navigation (`.sheet(item: $model.destination.taskDetail)`,
  `.alert($model.destination.alert)`). Alerts are `AlertState`, so tests can
  inspect them. The capture field's focus is model state too, kept in step with
  `.bind(_:to:)`.
- **Child models report back through closures** (`onFinish`, `onSignedOut`,
  `onSignedIn`), which default to `unimplemented`, so a test that forgets one
  fails. Children get their parent's dependencies with
  `withDependencies(from: self)`.
- **The server is a dependency.** Tests override `WhatDoClient`'s endpoints with
  `withDependencies`; any endpoint a test doesn't override fails it.
- **The server decides what today is**, in its time zone: queries and moves use
  `Book.today`, never the Mac's clock.

Run the tests with ⌘U in Xcode, or:

```sh
xcodebuild -workspace WhatDo.xcworkspace -scheme WhatDo-Workspace -destination 'platform=macOS' test
```
