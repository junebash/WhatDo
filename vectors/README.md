# Shared test vectors

Inputs to WhatDo's domain and the answers it has to give for them, as JSON. The Swift core in
`swift/Sources/WhatDoCore` is checked against every file by the native apps' `VectorTests`.

The files are fixtures. The TypeScript domain the Swift core replaced wrote them (`src/domain/vectors.ts`, removed
after commit 2bdf442), and nothing rewrites them now: they hold the answers the app gave before the switch. To cover a
new case or a deliberate change of behavior, edit or add a file by hand, in the format below, and say in the commit
why the expected answer is right.

## Conventions

- **Dates** are `YYYY-MM-DD` strings: calendar days with no time zone.
- **Optional fields are left out** when they're absent, never written as `null`. Records, payloads and statuses
  follow this rule. `context.json` is the exception: there `null` means "no context".
- **Order matters** in every array. Object keys carry no order.
- **Numbers**: `at` and `createdAt` are integer milliseconds. `lateness` is a double. Compare it exactly: it comes
  from `days / (max(max ?? min, min) / (times ?? 1))` (or `-daysUntilDueBy / gap`) in IEEE double arithmetic, and
  JSON keeps the shortest form that round-trips, so `14.999999999999998` is the expected answer, not a rounding slip.

## `book/*.json`

Each file is one event sequence, replayed from an empty book.

```jsonc
{
  "description": "What the vector is about",
  "events": [ { "at": 1790870400000, "event": { "_tag": "TaskCreated", "payload": { ... } } }, ... ],
  "book": { "tasks": [ ... ], "projects": [ ... ], "routines": [ ... ] },
  "views": [ { "today": "2026-10-21", "since": "2026-09-21", ... }, ... ]
}
```

### Events

`events` are `TaskBook.Recorded` values: `at` is when the event was recorded, and becomes the `createdAt` of what it
creates. `event._tag` names an event in `src/core/TaskEvents.ts`, and `payload` follows that event's schema in its
**decoded** form, the one the reducer receives:

- A placement is one of `{"_tag":"Inbox"}`, `{"_tag":"Backlog"}`, `{"_tag":"Canceled"}`,
  `{"_tag":"Scheduled","date":…}`, `{"_tag":"Waiting","date":…}` or `{"_tag":"Done","date":…}`.
- The journal and sync store a placement differently: the inbox as `Backlog` with `inbox: true`, and waiting as
  `Scheduled` with `waiting: true`. That mapping belongs to the TypeScript journal codec, and none of these files
  uses it.
- A missing optional field means what the event's comment says. `TaskContextSet` without `context` clears it, and
  `HabitPutOff` without `putOff` asks again now. A `TaskMoved` with `restore` takes an earlier move back.

The reducer is total. An event it can't apply, such as one for a task or routine it hasn't seen or a reorder against a
missing anchor, changes nothing. Several vectors depend on that.

Three shapes are newer than the TypeScript domain, and `routine-days.json` covers them. `HabitDayPlanned` (`date`,
`planned`) plans a routine for one day or takes that day off. `HabitDayNotesSet` (`date`, `notes`) sets a day's notes,
or clears them without `notes`. `TaskReordered` with a `date` moves the routine `id` planned for that day, and with an
`anchorDate` its `anchor` is one.

### `book`

This is the state after every event, with each collection in its order: tasks in list order (creation order as
rearranged by `TaskReordered`), and projects and routines in creation order, archived routines included. The fields match
`Task`, `Project` and `Routine` in `src/core`, except that a routine has `plannedDays`, soonest first, and `notes`, a
`{"date":…,"notes":…}` per day that has any.

### `views`

These are the queries over the final book, each read on the given `today`. Tasks, projects and routines are listed by
id.

| Field | Query |
| --- | --- |
| `scheduledOn`, `doneOn` | `TaskBook.scheduledOn` / `doneOn` for `today` |
| `leftovers`, `upcoming`, `waiting`, `checkBack` | `TaskBook.*` for `today`, sorted by date, list order within a day |
| `backlog`, `inbox` | `TaskBook.backlog` / `inbox` |
| `contexts` | `TaskBook.contexts(book)`, open tasks only |
| `contextsSince` | `TaskBook.contexts(book, since)`, which adds tasks done on or after `since` |
| `projects` | `TaskBook.projects`: open projects, each with `steps`, its open tasks in list order |
| `routines` | `TaskBook.routines` (unarchived, creation order), each with `Routine.status` and `Routine.lateness` (left out when undefined) |
| `routinesByLateness` | the same routines stably sorted by `Routine.byLateness`, so ties keep creation order |
| `routinesDoneOn` | `TaskBook.routinesDoneOn` for `today`, by name |
| `routinesOnToday` | `TaskBook.routinesOnToday` for `today`: routines with `today` in `plannedDays` that weren't done `today`, sorted as `routinesByLateness` |
| `items` | `TaskBook.items(on:)` for `today`: its open tasks by id and the routines planned for it by id and day, in list order. Left out when no routine is planned for `today`, since then it's `scheduledOn` |
| `missed` | `TaskBook.missedRoutines` for `today`: routines planned for an earlier day and not done on it or since, by id and the latest such day, sorted by day. None that's planned for `today`, and never for a day `HabitPlanned` planned. Left out when empty |
| `doneBefore` | `TaskBook.doneBefore` for `today`: one entry per day, latest first, with tasks in list order and routines by name |
| `daysPutOff` | `Task.daysPutOff` for every task in the book, keyed by id |

Routines "by name" sort the way JavaScript's `localeCompare` does, not by code point: `apple` comes before `Bike`.
`done-before.json` covers this.

A status uses the shape of `Routine.Status`: `{"_tag":"Whenever"}`, `{"_tag":"Resting","until":…}`,
`{"_tag":"PutOff","until":…}`, `{"_tag":"Ready","dueBy":…}` (no `dueBy` when it can't be late), `{"_tag":"Due"}` or
`{"_tag":"Late","days":…}`.

## `local-date.json`

Calendar arithmetic, one list per function in `src/core/LocalDate.ts`. Each entry has the arguments and the
`result`:

- `addDays` (`date`, `days`)
- `daysBetween` (`from`, `to`), signed
- `weekday` (`date`), 0 for Sunday through 6 for Saturday
- `startOfMonth` (`date`, `months`)
- `daysOfMonth` (`date`), every day of that month

Left out: `fromDate`, `today` and `millisUntilNextDay`, which depend on the clock and time zone, and `display`,
`label` and `ago`, which depend on the locale.

## `context.json`

`normalize` (`raw` → `result`) and `extract` (`text` → `title`, `context`) from `src/core/Context.ts`.
