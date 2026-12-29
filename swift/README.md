# WhatDo for Mac and iPhone

Native Mac and iPhone clients for the WhatDo server, each one of the account's devices. They share everything below
the views and most of the views too; only each app's shell differs (`Sources/WhatDo/Mac`, `Sources/WhatDo/iOS`). The
iPhone app (scheme `WhatDoPhone`) has the place's title at the top,
and at the bottom the Now strip, the tabs and the capture field.

The Mac app is described below; the iPhone app works the same way. It
signs in with the server's OAuth (`/authorize`, see the root README's MCP
section), keeps the account's events in SQLite using `WhatDoSync`, and syncs them live over the Swift server's
`/api/v1/device-sync` socket with its access token. It needs the Swift server
(`swift/Server`) with `WHATDO_ACCOUNT_USER` set.

It has three places. The Inbox asks one question per card. Today moves
through Plan (leftovers, the day's three), Do (the Now card and the list) and Wrap up (what got
done, then what didn't), on its own from the clock and what's left, or by hand. Later holds Days, Projects,
Backlog (oldest first, and what's waiting) and Routines. The capture field under them (⌘N) files to the
Inbox, `@context` included, with "Do Today" for the task just captured. A lone `@errands` narrows every place to
that context instead, and `@` shows everything again. Clicking a task opens its
sheet: rename it, edit its notes or context, or move it. Changes apply and save
on the Mac at once and go up whenever the server is reachable; other devices'
changes arrive as they're made. "Today" is the Mac's own day.

A routine being due and a routine being planned are two different things. Its rhythm says when it's due or late, and
until there's a plan for it Today lists it under "Routines due". Planning it for a day, from its row's menu or its
sheet, puts it in that day's list among the tasks, in whatever order they're dragged into, and its row says "Planned".
One planned for a day ahead isn't asked about before then. A plan that didn't happen waits with the leftover tasks, in
Plan and in the Inbox, until the routine is done, moved to another day or unplanned. After several missed days it's
asked about once, for the latest. Each day has its own notes.

Every row works the same way on every screen. Its ring marks it done, clicking it opens its sheet, and its other
actions are in its menu, its swipes on an iPhone and the buttons a Mac shows under the pointer. A full swipe right
is always Done, and a full swipe left always puts it off. A decided row shows its mark for a moment before it leaves.
An iPhone reorders with the Reorder button in the bar, a Mac by dragging.

```sh
cd swift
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
Sources/WhatDoCore      The domain, ported from src/domain: tasks, placements, routines
                        and their status, events and TaskBook (the reducer and its
                        queries), Context. Book is the server's snapshot read as the
                        app's places (todayPlan, inbox, later, routineGroups)
Sources/WhatDoWire      Events and records as JSON, shared with the server
Sources/WhatDoSync      The device store (a state machine with no I/O) and the sync
                        protocol, shared with the server
Sources/WhatDoClient    WhatDoClient, a swift-dependencies client; live, Connection
                        (OAuth: PKCE, rotating refresh tokens) and Device, which
                        runs WhatDoSync's store on a SQLite file (Disk) and the
                        sync socket
Sources/WhatDoFeatures  @Observable models: AppModel, SignInModel, MainModel,
                        TaskDetailModel. Every decision the app makes, no SwiftUI
Sources/WhatDo          SwiftUI views that render a model and call its methods, for both apps;
                        Mac/ and iOS/ hold each app and its MainView (sidebar or tabs)
Tests/WhatDoTests       Swift Testing, on macOS and the iOS Simulator: queries, the device (store, SQLite, socket), token refresh, models,
                        and the shared vectors (/vectors)
Tests/Vectors           The vector checks
```

- **WhatDoCore answers as the TypeScript domain does.** `VectorTests` replays
  every file in `/vectors` through `TaskBook` and compares the book and each
  query with what the TypeScript domain wrote before WhatDoCore replaced it
  on the web.

- **Views stay dumb.** A view reads a model's state and calls a method named for
  what the user did (`captureSubmitted()`, `didItButtonTapped(_:)`). Logic
  lives in the models and in `Book`'s queries, where tests reach it.
- **A row's actions are listed once.** `RowActions` in WhatDoFeatures says what each kind of row offers, and
  `.rowActions(…)` draws the swipes, the menu and the Mac's hover buttons from it. An action's words, symbol and
  color are in `RowActionViews.swift`. Add an action there, not to a view.
- **Motion is named once.** Views take their animations and transitions from `Motion`. Lists animate from
  `PlaceView`, keyed on the book, so a change from another device moves the same way as one made here.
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
- **The Mac decides what today is**, in its time zone: `MainModel` reads it
  from the `date` and `calendar` dependencies, and queries and moves use
  `Book.today`.
- **The device is the source of truth.** `WhatDoClient.updates` streams
  snapshots (the book and the sync state); a change is one event written to
  the store, and the book follows from the next snapshot. Signing out deletes
  the local file.

Run the tests with ⌘U in Xcode, or:

```sh
xcodebuild -workspace WhatDo.xcworkspace -scheme WhatDo -destination 'platform=macOS' test
```

## TestFlight

`testflight.sh` builds either app and signs it with the Apple Distribution certificate; its header lists the
credentials it needs. Don't archive for TestFlight with automatic signing: on a fresh Mac that creates another Apple
Development certificate each time, and the account has a limit.

```sh
./testflight.sh iphone 55 /tmp/iphone            # export the signed .ipa, to check it
./testflight.sh iphone 55 /tmp/iphone --upload   # build and upload it
./testflight.sh mac 56 /tmp/mac --upload
```

Use the next free build number in App Store Connect. After Apple processes the build, add it to a TestFlight group.

## Xcode Cloud

CI runs on Xcode Cloud, with the `WhatDo` scheme. `ci_scripts/ci_post_clone.sh`
generates the project with Tuist (the version in `mise.toml`), since the repo
has none. `ci_scripts/ci_post_xcodebuild.sh` publishes a release: after the
Archive action of a build started by a `mac-v<version>` tag, it exports the
archive signed with Developer ID (Xcode Cloud's own exports are for development
and the App Store), packs it into a `.dmg`, notarizes and staples it, and uploads it
with a `.zip` to that tag's GitHub release. The tag has to match
`MARKETING_VERSION` in `Project.swift`; rebuilding a tag replaces its files.

Setting it up, once:

1. Add the app (bundle ID `com.junebash.whatdo`) in App Store Connect under
   Apps → New App.
2. In Xcode, Product → Xcode Cloud → Create Workflow, and grant it the GitHub
   repository. A workflow with a Test action (macOS) on pushes to `main`, and
   one with an Archive action (macOS, Deployment Preparation: None, no Notarize
   post-action) with a **Tag Changes** start condition (not Manual Start, which
   only allows starting builds by hand) for tags beginning with `mac-v`.
3. In the release workflow's Environment, add as secrets: `GITHUB_TOKEN` (a
   fine-grained token with Contents: read and write on the repository); a
   Developer ID Application certificate exported with its private key from
   Keychain Access as `DEVELOPER_ID_P12_BASE64` (`base64 -i DeveloperID.p12`)
   and `DEVELOPER_ID_P12_PASSWORD` (API keys can't use the cloud-managed one);
   and an App Store Connect API key for notarization as
   `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` and `NOTARY_KEY_BASE64`
   (`base64 -i AuthKey_XXXX.p8`).

To release, bump `MARKETING_VERSION`, then tag and push: `git tag mac-v0.2.0 && git push origin mac-v0.2.0`.
