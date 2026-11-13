# Recommendations from the ADHD coach review

A review of WhatDo written on 2026-11-13 by an AI agent in [Amp][thread], asked
to take the role of a coach who helps people with ADHD do the things they need
to do, working from GTD and the original Bullet Journal method. The questions
were: what could be done better, what is missing, where does friction arise,
and what should be reworked entirely.

It describes the app at commit [`340d73f`][reviewed], and its code links point
there. It is kept as written, apart from two screenshots and a closing question
that are left out. The inbox and capture bar, step 2 of the build order, were
built right after it in [`fe2f096`][inbox].

---

WhatDo is a good organizer, and organizing is the part people with ADHD already
over-do. They get stuck at three moments: catching a thought before it's gone,
starting a task, and coming back after a bad few days. The app is weakest at
those three.

I ran it at phone width (390×844 headless Chromium, not a real phone) through a
simulated Friday: a 12-item brain dump, processing, two projects. Then I moved
the clock to Monday. I didn't test sync, the MCP endpoint, or production, and I
changed no code.

## Keep these

- **Rollover as a question.** "From earlier" is real Bullet Journal migration
  and the best idea in the app.
- **Derived next actions.** A project's next action comes from list order, and
  a project with none gets flagged.
- **No setup.** Contexts and projects exist by being used.
- **One `move` for everything**, applied locally first.

## Rework entirely

### 1. Capture: Today is doubling as the inbox

The add box belongs to whichever tab is open, and the app opens on Today. Every
stray thought becomes a commitment for today. My brain dump produced a 12-task
Today, which no one finishes, so it comes back as the next morning's leftovers.
"To process", the nominal inbox, has no add box at all.

- **One capture field on every screen**, in thumb reach, that asks nothing and
  files to an Inbox. That is a new case in [`Placement`][placement], which the
  README already anticipates.
- **Today becomes a list you fill on purpose.**
- **Make `placement` optional in MCP [`add_task`][add-task]**, so Claude can
  capture without deciding a day.
- **Add a manifest `shortcuts` entry** in [vite.config.ts][manifest] that opens
  with the field focused.

### 2. Processing: it asks the least useful question

A task counts as processed once it has a context ([`toProcess`][to-process]).
"Taxes", "Renew passport" and "Clean out garage" all passed by tapping a chip,
and were exactly as unstartable afterwards. Meanwhile every untagged row in
Today carries an "Add context" chip, which is filing homework while you're
trying to work.

Process one item at a time, asking in order:

1. Still want it? If not, drop it.
2. Under two minutes? Do it now.
3. What's the first physical step? Rewrite the title; if that isn't the whole
   job, the original becomes the project.
4. When?

Context becomes an optional chip and never the gate.

### 3. The morning review: a wall on top of what you came to do

Ten leftovers after a weekend gave me fifty buttons, with the add box and
today's list more than two screens down. ["All to today"][all-to-today] clears
it in one tap by rebuilding Friday's overloaded list. A returning user sees the
size of their failure before anything else, and this is the moment that decides
whether they keep using the app.

- **Collapse it to one line** ("10 from earlier · sort them") that never blocks
  capture or today's list.
- **Show one card at a time** with large buttons: Did it, Today, Pick day,
  Later, Drop. It can be the same component as processing.
- **Replace "All to today" with a "Fresh start"** that moves everything to
  Later with no penalty, offered after several days away.

## Missing, in order of cost

1. **A way to start.** The app is called WhatDo and never answers. Add a "Now"
   view: one task on screen, with Start (a 10-minute timer is enough), Too big
   (asks for the first step), and Not now. When Today passes about five tasks,
   ask which three matter.
2. **A way to reach you.** There are no notifications, badges or reminders
   anywhere in the code, so the app only works if you remember to open it.
   Start with one morning push and an icon badge; both work for installed PWAs
   on iOS 16.4+.
3. **Undo.** [Cancel][cancel] is red, reads as "close this menu", and removed
   my task from every view with no confirmation, undo or trace. One undo toast
   on `move` covers done, defer and drop. Rename it "Drop".
4. **A log.** Tasks I checked off Friday were gone from every view on Monday.
   The journal has them as `Done(date)`; nothing shows them. A done-list by day
   is the cheapest answer to "I got nothing done this week".
5. **Routines.** There is no recurrence, and meds, laundry and bills are most
   of the load. It fits the "query, not a job" design: due when last done plus
   interval is today or earlier, with a missed week showing one instance rather
   than seven.
6. **Hard dates versus intentions.** `Scheduled(date)` covers both "the
   pharmacy closes today" and "I'd like to". An optional due flag would make
   must-happen items look different and keep them out of bulk moves.
7. **Weekly review and waiting-for.** Nothing ever asks you to look at Backlog,
   so it will grow until it's unreadable. A guided weekly pass prevents that:
   inbox empty, every project has a next action, skim Later. A "waiting on
   someone" placement with a follow-up day keeps delegated items off Today.

## Smaller friction

- **The checkbox is 22×22 px**, the smallest target on the row; ⋯ is 40×40 and
  the drag handle 32×40. Make it at least 44 px, and acknowledge completion
  instead of silently moving the row to the bottom.
- **"pushed N×" marks the wrong behavior.** Carrying Friday's leftovers to
  Monday and then scheduling one for Saturday showed "pushed 2×", while parking
  a task in Backlog counts nothing ([`deferred`][deferred]). At the third move,
  ask instead: too big, wrong day, or not happening?
- **The context filter narrows one tab at a time.** At the pharmacy, @errands
  tasks in Today, Upcoming and Backlog are three tabs apart.
- **There is no notes field.** "Call dentist" with nowhere to put the number
  hides a first step.
- **A small bug:** after Enter creates a project from a task's ⋯ menu, the
  "Project name" field reopens empty and focused (seen in headless Chromium).

## Build order

1. Undo, "Drop", and the bigger checkbox, because they are small and remove the
   fear of touching things.
2. Inbox and the always-on capture bar.
3. The one-card decide flow for leftovers and inbox, with Fresh start.
4. The Now view and the cap on Today.
5. Morning push and badge.
6. Log, routines, weekly review.

[thread]: https://ampcode.com/threads/T-01a1d664-ebd4-70b5-93b9-eb6a287bc794
[reviewed]: https://github.com/junebash/WhatDo/tree/340d73f580c65c73d35e78f00180f9f6067576ae
[inbox]: https://github.com/junebash/WhatDo/commit/fe2f0968f9b46c455ca6947a40c10e86036b2aca
[placement]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/src/domain/Task.ts#L20
[add-task]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/server/mcp.ts#L43
[manifest]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/vite.config.ts#L13
[to-process]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/src/domain/TaskBook.ts#L125
[all-to-today]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/src/ui/App.tsx#L205
[cancel]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/src/ui/TaskRow.tsx#L197
[deferred]: https://github.com/junebash/WhatDo/blob/340d73f580c65c73d35e78f00180f9f6067576ae/src/domain/TaskBook.ts#L50
