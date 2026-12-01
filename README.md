# WhatDo

A daily to-do PWA. Capture anything without deciding, plan today on purpose,
push things to another day or the backlog, and each morning decide what happens
to whatever didn't get done.

<table>
  <tr>
    <td align="center"><a href="docs/screenshots/today.png"><img src="docs/screenshots/today.png" width="120" alt="Today, with the Now card"></a><br><sub>Today</sub></td>
    <td align="center"><a href="docs/screenshots/inbox.png"><img src="docs/screenshots/inbox.png" width="120" alt="Sorting the Inbox one card at a time"></a><br><sub>Inbox</sub></td>
    <td align="center"><a href="docs/screenshots/later.png"><img src="docs/screenshots/later.png" width="120" alt="Later, by day"></a><br><sub>Later</sub></td>
    <td align="center"><a href="docs/screenshots/projects.png"><img src="docs/screenshots/projects.png" width="120" alt="Later, by project"></a><br><sub>Projects</sub></td>
    <td align="center"><a href="docs/screenshots/habits.png"><img src="docs/screenshots/habits.png" width="120" alt="Habits grouped by Due and Coming up"></a><br><sub>Habits</sub></td>
    <td align="center"><a href="docs/screenshots/task.png"><img src="docs/screenshots/task.png" width="120" alt="A task's sheet"></a><br><sub>Task</sub></td>
  </tr>
  <tr>
    <td align="center" colspan="6"><a href="docs/screenshots/board.png"><img src="docs/screenshots/board.png" width="480" alt="Later as a board on a wide window"></a><br><sub>Later as a board, 960px and wider</sub></td>
  </tr>
</table>

Click a screenshot for the full size.

The **capture bar** at the bottom of every screen is the one place to add a
task. It asks nothing and files the task to the **Inbox**, says so, and offers
"Do today" for the one just captured. The field keeps focus, so a brain dump is
type, Enter, type, Enter. On Android and desktop Chrome, the installed app's
icon menu has a "Capture" shortcut (`/?capture`) that opens the app with the
field focused. iOS has no manifest shortcuts.

Above its field, the bar has tabs for the app's three places, and Habits:

- **Inbox** is everything that wants a decision, as one queue: tasks left over
  from earlier days, then waiting tasks whose day to check back has come, then
  captured tasks with no placement yet, then projects with no next action. Its
  tab counts them.
- **Today** is what's planned for today, and what got done. "Show earlier days"
  under it lists what got done on the days before, latest first, seven days
  at a time (skipping days with nothing done). Unchecking a task finished on
  an earlier day sends it to the Backlog, with Undo. Past five tasks, counting
  what's done, its first three are the ones that matter: a line follows them,
  with the rest under "If there's time", which folds away. Dragging a task
  across the line swaps it in, and each task done today takes one of the three.
  Today also asks once a day which three matter; picking them puts them first,
  and "Not now" asks again tomorrow. Narrowed to a context, it's one list.
  Today's first task is the **Now** card. Start runs a 10-minute timer, kept
  on the device; while it runs the rest of Today folds away, and the other
  places show it above their tabs. Too big asks for the first physical step and
  puts it at the top of the task's notes. Not now offers Later today (down the
  three), Tomorrow, Pick day, or Waiting; a task put off a week or more asks what's in
  the way instead. Dragging a task onto the card, or arrow up from the first
  one, makes it Now. Narrowed to a context with nothing of it on Today, Now
  offers one of its tasks from Later. Its title, or Details, opens the task's
  sheet, as a row does, for everything else, Drop included.
- **Later** is what comes after: the days ahead, the backlog and what's
  waiting, listed by day or by project. Each row has a "Today" button that
  pulls its task into today ("Ready" on a waiting task). In a window 960px
  wide or more, by day is a board instead: a column for each day starting with
  today (with its line and fold), then the backlog and what's waiting. A task
  is dragged by its handle to any day, the backlog, or waiting (which asks when
  to check back), or moved with the arrow keys on its handle. Today and the
  Inbox stay one column at any width. "+ Add task" under a day, the backlog
  or waiting (in either layout) adds a task right there, `@context` included;
  one added to waiting asks when to check back first. Narrower, the list
  shows the coming week's days even when nothing is planned on them.

- **Habits** is for things done now and then, kept for "when did I last do that?".
  Each row says how long ago it was last done, with **Did it** to log it today.
  A habit can have a rhythm: Daily, Every other day, Every 3 days, 2× or 3× a week
  (counted over any 7 days in a row), Weekly, Every 2 weeks, Monthly, or a
  window ("at least a month, at most three", or no limit). It is then grouped
  as Due, Ready, Coming up, or Whenever (no rhythm). Due and Ready put the
  latest first, measured against each habit's rhythm rather than in days: dishes
  every other day 9 days late come before a filter every other month two weeks
  late, and a Ready habit nearer the end of its window comes first. A due habit offers **Not
  yet**, which asks again in 2 days to 2 weeks without logging it. Tapping a
  habit opens its sheet: log any of the last seven days or an earlier day, set
  its rhythm, see and remove past times, or stop tracking it. Habits are never
  planned, never in the Inbox and have no streaks; while any is due, Today shows
  one line ("2 habits due") that opens Habits. Done today and "Show earlier
  days" list habits done that day with a ↺ instead of a checkbox, and the ↺
  takes the day back off, with Undo.

Tapping a task opens its sheet, where it is renamed, given notes, moved (Today,
Tomorrow, Pick day, Backlog, Waiting), given a context or a project, made its project's
next action, or dropped. Notes hold what the title can't, such as a phone number
or the first step; they save when you leave the field. Their first line shows
under the task's title in lists, and its Inbox card shows them in full, where
they can be written or edited too. Finishing, moving and dropping a task can each be undone
from the line that confirms it.

- **Waiting** is for a task you can't act on yet but will later. It asks when
  to check back (in 3 days, next week, or a picked day), keeps the task off
  every day until then, and doesn't count the wait as putting it off. What
  it's waiting on goes in its notes. On the day, it comes back to the Inbox
  asking "Can you do it now?", with "Still waiting" to pick a new day.

- **Contexts** say where a task gets done, and are optional. End a captured
  task with `@errands` to tag it, or pick one under "Where" in the task's
  sheet or on its Inbox card; a new name makes a new context. The header's "@ All" chip narrows
  every place to one context: the Inbox goes through only that context's tasks (its tab still
  counts everything), and Later → By project shows only the projects with steps there, and those steps.
- **Projects** group tasks. A project's next action is its first open task;
  Later → By project shows that one, folds the later steps away, and flags a
  project that has none.

**Sorting.** The Inbox goes one card at a time: Today, Tomorrow, Pick day,
Backlog, Did it, Drop or Waiting, with Undo for every decision. A card given a
day, the Backlog or a day to check back stays up, showing where it went, so its context can still be set under
"Where"; Next moves on. "Skip for now" leaves the task
where it is and asks again after the others; "Think it through" walks one card
through whether it's still wanted, its first physical step, and when. A project
with no next action gets a card that asks for one. "Inbox as a list" under the
header's ⋯ shows the queue as a list instead, and each device remembers which.
After 7 days away (`welcomeBackAfterDays` in `src/ui/device.ts`), Today first
offers to send what piled up to the Backlog.

```sh
npm install
npm run dev        # http://localhost:5173
npm test           # includes the shared vectors (vectors/) through the Swift core
npm run build      # typecheck + production build with service worker
npm run server     # sync server on :3000 (bun); `npm run dev` proxies /sync to it
npm start          # build, then serve the app and sync from one process
```

## Running the server

`bun server/main.ts` is the whole backend: one process that serves `dist/` and a
websocket at `/sync`, storing everything in one SQLite file. Run it anywhere
Bun runs (a headless Mac, a small VPS, a Fly machine with a volume). Put it
behind HTTPS (e.g. Tailscale Serve or Caddy) so the PWA can install.

- `PORT` (default `3000`), `DB` (SQLite path, default `whatdo.db`)
- Back up by copying the `DB` file.
- `HOST` (default `0.0.0.0`) to bind only to loopback behind a proxy.
- Entries are encrypted with a sync key before they leave a device; the sync
  store can't be read without it. It does accept a new store from anyone who can
  reach it, so keep it on a private network or behind auth.
- `WHATDO_ACCOUNT_USER`: the GitHub login of the one account (see Production). Unset,
  each device keeps its own key and store.

## Production

Production runs behind oauth2-proxy, with GitHub sign-in as the auth gate.
`deploy/start.sh` starts the app server on loopback and oauth2-proxy as the only
public listener, admitting only the GitHub login in `WHATDO_ACCOUNT_USER`
(`deploy/oauth2-proxy.yaml`); it refuses to start without it.

Sign in with GitHub on any device and you see the same tasks. The server makes
one sync key for `WHATDO_ACCOUNT_USER` on first start and keeps it in SQLite.
oauth2-proxy passes the signed-in login as `X-Forwarded-User`, and
`GET /sync-key` returns the key only to that login. On launch the app fetches
it. If it differs from the device's key, the app copies the device's tasks into
the account's store and reloads, so tasks made before signing in come along
too. If the session expires, the app shows a "Sign in" banner. Never set
`WHATDO_ACCOUNT_USER` on a server reachable without the proxy: anyone could
send that header. The key sits in the same database as the encrypted entries,
so treat the `DB` file (and its backups) as readable tasks.

`deploy/start.sh` reads:

- `WHATDO_ACCOUNT_USER`: the one GitHub login admitted.
- `TZ`: your time zone, so "today" for MCP is your today.
- `OAUTH2_PROXY_CLIENT_ID` and `OAUTH2_PROXY_CLIENT_SECRET`: a GitHub OAuth
  app's credentials. Its callback URL is `https://<your-server>/oauth2/callback`.
- `OAUTH2_PROXY_COOKIE_SECRET`: 32 random bytes, e.g.
  `python3 -c 'import secrets; print(secrets.token_urlsafe(32))'`.
- `OAUTH2_PROXY_REDIRECT_URL`: that callback URL.
- `PORT` (public, default `8080`), `APP_PORT` (loopback, default `3001`), `DB`.

The `Dockerfile` builds an image that runs it, for hosts like Fly.io (mount a
volume and point `DB` at it).

### Deploying to an Amp box

`deploy/box-build.sh` builds a release with bun and oauth2-proxy in its `bin/`,
and `deploy/box-start.sh` runs `deploy/start.sh` with the box's port, its data
directory for `DB`, and a GitHub callback on the deployment URL. A
`.amp/box.yaml` for it looks like:

```yaml
build: bash deploy/box-build.sh
source: false
artifacts: [bin, deploy, dist, node_modules, package.json, server, src]
services:
  web:
    command: bash deploy/box-start.sh
    env:
      WHATDO_ACCOUNT_USER: <your GitHub login>
      TZ: <your time zone>
```

Set the `OAUTH2_PROXY_*` values above (except the redirect URL) as deployment
secrets, then run `amp boxes deploy`.

### Switching to the Swift server

`swift/Server` is the backend rewritten in Swift (Hummingbird): the same app, OAuth and MCP, with sync over its own
protocol (`swift/Sources/WhatDoSync`) instead of Effect's encrypted event log, and its own database (`whatdo-swift.db`
next to `DB`, or `DB_SWIFT`). `deploy/start.sh` runs it when `WHATDO_SERVER=swift`, and Bun otherwise. The app asks
`GET /api/v1/hello` at startup and runs the store that matches the server it finds, so one build works with either,
and switching the server switches every device on its next start. A device that switches copies in, once, the journal
it kept before, which brings along anything it never synced.

The cutover, each step on its own say-so:

1. Deploy with Bun still running and `WHATDO_BUILD_SWIFT=1`, which builds the Swift server into the release. Open the
   app once on each device.
2. Stop the service, so nothing writes to Bun from here on. Devices keep working offline and send what they wrote once
   the Swift server is up.
3. Back up, on the box, with a Bun server running on loopback only: `DB=… WHATDO_ACCOUNT_USER=… APP_PORT=… bash
   deploy/backup.sh <dir>`. It copies both databases and exports the journal from the running server, then proves the
   copy restores: a second Bun server started on it exports the same journal.
4. Import: `LD_LIBRARY_PATH=bin/lib DB_SWIFT=<data dir>/whatdo-swift.db bin/whatdo-server import <dir>/live/journal.ndjson --from <dir>/whatdo.db --expect
   <dir>/live/book.json`. It loads only into an empty database, copies the account key and OAuth grants (so Claude and
   the Mac stay connected), and refuses unless the events make the same book here as on the Bun server.
5. Switch and start the service: on an Amp box, write `swift` to `whatdo-server` in the data directory
   (`deploy/box-start.sh` reads it over `WHATDO_SERVER`); elsewhere, set `WHATDO_SERVER=swift`.

To switch back, write `bun` there (or unset `WHATDO_SERVER`) and restart: Bun finds its database as it was, and devices
go back to their Effect journal. Changes made on the Swift server in between stay only in `whatdo-swift.db`.

## MCP (Claude and other LLMs)

The server can expose a remote MCP endpoint at `/mcp`, protected by OAuth, with
these tools:

- `list_tasks` reads tasks (with their contexts, project ids and notes) and open projects.
- `add_task`, `rename_task` and `move_task` create, retitle and reschedule tasks.
  `move_task` also puts a task on hold with `{"_tag":"Waiting","date":…}`,
  the day to check back.
  `add_task` files to the Inbox unless given a `placement` (or a `project`,
  which files it to the backlog like the app's project boxes), and also takes
  an optional `context`, `project` and `notes`.
- `set_task_context`, `set_task_project` and `set_task_notes` set a task's
  context, project or notes, or clear them with `null`. Contexts are never created separately; typed text is
  normalized like in the app (`@Phone calls` becomes `phone-calls`).
- `create_project` and `close_project` start and finish a project.
- `make_next_action` moves a task ahead of its project's other open tasks, like
  "Make next action" in the app.
- `list_habits` reads habits: the days each was done, its rhythm, and where it
  stands today (Due, Late, Ready, Resting, put off, or Whenever).
- `log_habit` records a habit as done today or on a past day (or takes a day
  back off with `undone`), naming it by id or name. A name no habit has is
  refused unless `create` is true, which starts tracking it.

Projects must exist and be open to take a task; asking otherwise is refused
with a message rather than leaving a task pointing at nothing. It's on whenever
`WHATDO_ACCOUNT_USER` is set (so only behind oauth2-proxy, see Production). Also set
`TZ` to your time zone (e.g. `America/Los_Angeles`), so "today" is your today.

Then add `https://<your-server>/mcp` as a custom connector in claude.ai
(Settings → Connectors) or any MCP client. It opens WhatDo in your browser: sign
in with GitHub if you aren't already, click Allow, and the client keeps a token.
claude.ai has to reach the server, so it needs a public HTTPS address (e.g.
Tailscale Funnel, Caddy, Fly).

Clients may redirect to `https`, loopback `http`, or a native app's
reverse-domain scheme (RFC 8252), as the Mac app does with
`com.junebash.whatdo:/oauth`.

Each connection shows up under **Connected apps** in the header's ⋯ menu, with
Disconnect, which cuts the client off immediately. Access tokens last an hour;
refresh tokens rotate on every use and lapse after 90 days unused. Replaying an
old refresh token or a used code disconnects that client (only a copy gets
replayed). Clients can also revoke themselves at `/revoke` (RFC 7009).
Connections live in the `whatdo_mcp_grants` table in the `DB` file.

oauth2-proxy lets `/mcp` and the OAuth endpoints clients call directly through
without GitHub sign-in (`skip_auth_routes` in `deploy/oauth2-proxy.cfg`);
`/authorize` and `/connected-apps` keep it, and the app allows only
`WHATDO_ACCOUNT_USER` there.

The endpoint works like another device: it holds the account's sync key, keeps
its journal in memory, and syncs with the server over `/sync`.

## How it fits together

```
src/core     the domain: event schemas and TypeScript types over the Swift core (swift/Sources/WhatDoCore),
             which src/core/whatdo-core.wasm runs: the reducer that folds events into a TaskBook and its queries
src/store    TaskStore — the only module that touches persistence
src/ui       Solid components + atoms that bridge Effect into Solid
swift        the Swift core (Sources/WhatDoCore, WhatDoWire, WhatDoSync) and what builds it: the server (Server),
             the web module (Embedded) and the native Mac app (Tuist, SwiftUI; swift/README.md)
```

- **Every change is an event** (`TaskCreated`, `TaskRenamed`, `TaskMoved`,
  `TaskSkipped`, `TaskSkipUndone`, `TaskRestarted`, `TaskReordered`,
  `TaskContextSet`, `TaskProjectSet`, `TaskNotesSet`, `ProjectCreated`, `ProjectClosed`, and for habits
  `HabitCreated`, `HabitRenamed`, `HabitRhythmSet`, `HabitLogged`, `HabitPutOff`, `HabitArchived`) in a
  local journal (IndexedDB, via Effect's `eventlog`). The task list you see is
  a projection of that journal, rebuilt on startup.
- **A task's state is its placement**: `Inbox`, `Scheduled(date)`, `Backlog`,
  `Waiting(date)`, `Done(date)`, or `Canceled`. The inbox is stored as
  `Backlog` with `inbox: true`, and waiting as `Scheduled` on its day to check
  back with `waiting: true`, so a build from before them reads the task as
  backlog, or on that day, instead of failing to decode it, which would stop
  that device's sync. Moving a task to `Waiting` clears its `firstPlanned`, so
  the wait isn't counted as putting it off. Defer, carry over, backlog, drop, complete and
  reopen are all one `move`. Any placement can move to any other, so there are
  no illegal transitions to guard against.
- **Order is one list across every view.** Dragging a task's handle (or arrow
  keys on it) places it right before or after a neighbor, so a task keeps its
  place among the others when it moves between days or the backlog.
- **Contexts and next actions are queries too.** A context exists while tasks
  carry it (and for 30 days after the last one is done), so there is nothing to
  create or delete. A project's next action is whichever of its open tasks
  comes first in the list, so reordering is how you choose it.
- **A habit's status is a query too** (`Habit.status` in WhatDoCore, `src/core/Habit.ts` on the web): resting, ready, due, late
  or put off, worked out from the days it was done and its rhythm. A build from before habits has no handler for
  their events and skips them, so its sync keeps going.
- **Rollover is a query, not a job.** Open tasks scheduled before today show up
  in the Inbox, marked "From earlier", until you decide. Nothing runs at midnight
  except the date changing.
- **Skipping is counted, not moved.** "Skip for now" leaves a task where it is
  and adds one to its `skips`. A task also remembers the earliest day it was
  scheduled for (`firstPlanned`), which is where "put off N days" comes from.
  Rewriting a task as its first step (`TaskRestarted`) clears both.
- **Undo is a move that restores.** Taking back a decision writes a
  `TaskMoved` with `restore`, which puts the task back with the deferrals and
  first planned day it had, so a decision that was undone leaves no trace in
  "put off N days". A build from before `restore` reads it as a plain move.
- **Sync** works like Linear's: writes apply locally first, then upload; the
  server gives each entry a sequence number and pushes new entries to every
  connected device, and a device that was away resumes from the last sequence
  it saw. It's Effect's `EventLogRemote` + `EventLogServerEncrypted`, wired up
  in `src/store/Storage.ts` and `server/main.ts`. Concurrent edits resolve by
  replaying in timestamp order, so the newest edit wins on every device.
- **The sync key is the account.** Every device holding the same key shares a
  store. Signed-in devices get the account's key from the server
  (`server/account.ts`, `Storage.adoptAccountKey`).

## Extending

- New kind of change → add an event to `src/core/TaskEvents.ts`, the same case to `TaskEvent` and `TaskBook.apply`
  in `swift/Sources/WhatDoCore`, its JSON to `swift/Embedded/Sources/WhatDoWeb/Codec.swift`, a vector in `vectors/`,
  and rebuild the core (below). Events are stored forever: add new ones or
  optional fields, never change what an existing one means.
- New place for tasks → add a case to `Placement`. Older builds can't decode a
  tag they don't know, and a synced entry that fails to decode stops their
  sync, so store it the way the inbox and waiting are stored: as an optional
  field on an existing case (see `src/core/Task.ts`).
- New view → a query in WhatDoCore's `TaskBook.swift`, exported in `WhatDoWeb/Exports.swift` and wrapped in
  `src/core/TaskBook.ts`, plus a component. The UI never writes
  state directly; it calls `TaskStore` through the atoms in `src/ui/atoms.ts`.

## The Swift core

The web app's domain logic is the Swift package the Mac app uses, `swift/Sources/WhatDoCore`, built with Embedded Swift
into `src/core/whatdo-core.wasm` (about 300 KB, 115 KB brotli). It's committed, so `npm` builds, the Docker image and
the Amp box deploy need no Swift. After changing anything in WhatDoCore or `swift/Embedded`, rebuild it and commit
both files it writes:

```sh
swift/Embedded/setup.sh   # once: Swift 6.4.3, its Wasm SDK and binaryen (Linux x86_64)
swift/Embedded/build.sh   # writes src/core/whatdo-core.wasm and whatdo-core.wasm.sources
```

`npm test` fails while `whatdo-core.wasm.sources` doesn't match the sources, and CI also builds the module from
source and runs the suite on it. The files in `vectors/` are fixtures, checked by `src/core/vectors.test.ts` here and
by the Mac's `VectorTests`.
