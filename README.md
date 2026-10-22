# WhatDo

A daily to-do PWA. Plan today, push things to another day or the backlog, and
each morning decide what happens to whatever didn't get done.

```sh
npm install
npm run dev        # http://localhost:5173
npm test
npm run build      # typecheck + production build with service worker
```

## How it fits together

```
src/domain   pure: dates, tasks, events, and the reducer that folds events into a TaskBook
src/store    TaskStore — the only module that touches persistence
src/ui       Solid components + atoms that bridge Effect into Solid
```

- **Every change is an event** (`TaskCreated`, `TaskRenamed`, `TaskMoved`) in a
  local journal (IndexedDB, via Effect's `eventlog`). The task list you see is
  a projection of that journal, rebuilt on startup.
- **A task's state is its placement**: `Scheduled(date)`, `Backlog`,
  `Done(date)`, or `Canceled`. Defer, carry over, backlog, cancel, complete and
  reopen are all one `move`. Any placement can move to any other, so there are
  no illegal transitions to guard against.
- **Rollover is a query, not a job.** Open tasks scheduled before today show up
  under "From earlier" until you decide. Nothing runs at midnight except the
  date changing.
- **Sync later**: the journal is Effect's `EventJournal`, which already
  supports remote replicas (`EventLogRemote`). Adding sync means adding a
  remote layer in `src/store/Storage.ts`.

## Extending

- New kind of change → add an event to `src/domain/TaskEvents.ts` and a case
  to `TaskBook.applyInPlace`. Events are stored forever: add new ones or
  optional fields, never change what an existing one means.
- New place for tasks (e.g. "Waiting on someone") → add a case to `Placement`.
- New view → a query in `TaskBook.ts` plus a component. The UI never writes
  state directly; it calls `TaskStore` through the atoms in `src/ui/atoms.ts`.
