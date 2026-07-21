# Preset editor — view-configuration UX (DO-99)

Status: design proposal for June's review. Feeds implementation of DO-38 (View
model), DO-35 (saveable presets), DO-34 (Today preset), and closes the DO-99
design gap.

Author: design pass (Wave 1). Nothing here is built yet; this is the surface
DO-99 says must be *designed before it can be built*.

## 1. The gap

PRD §13 workflow #8 — *"set up a new perspective/view flexibly"* — requires
create / name / edit UI across all five View axes:

- **filter predicate** (composable, over status / tags / energy / time-available
  / area / availability / dates …)
- **sort spec** (urgency default)
- **grouping**
- **display mode** (outline/tree vs. flat ranked list)
- **include-inbox flag** (default on)

The design handoff specs preset **pills** ("one-tap buttons at the top of
engage", §8.6) but never an *editor*. A pill lets you *switch* Views; nothing
lets you *build or change* one. DO-34 additionally requires the seeded Today
preset be "editable like any preset," so the editor is not optional polish — it
is on the v0.5 critical path for the acceptance checklist.

This document designs that editor, maps it onto the DO-38 View model, and flags
the model fields the editor forces into existence so the wave-3 implementer sees
them coming.

## 2. Design it twice

The one discriminating constraint is **live preview**. A preset editor is a
"tune the query, watch the results change" loop — that is its entire reason to
exist, and it is the thing OmniFocus's modal perspective editor gets wrong (you
edit blind, dismiss, then discover what you built). Live preview is also the
house style: this app "shows its work" everywhere else (the urgency ledger, the
reject banners). An editor that hides the result while you tune it would be off-
brand. So the options are scored against *"can you see the list change as you
edit?"* first, aesthetic fit second.

### Approach A — modal sheet (via the `Destination` enum)

Reuse the established sheet mechanism: add a `.presetEditor` case to
`AppModel.Destination`, present a full-width form over the content region, edit,
Save/Cancel.

- **For:** matches the existing capture / clarify / container-create machinery
  exactly; lots of room for a rich form; atomic Save/Cancel with a staged draft
  is a solved pattern here.
- **Against:** the sheet **covers the engage list** — you edit blind and only
  see the result after dismissing. That is precisely the OmniFocus pain point
  and it fights the "show its work" ethos. It also treats an *iterative tuning*
  task with the *create-one-thing* mechanism (capture/clarify are one-shot; this
  is a loop).

### Approach B — the inspector pane

Host the editor in the existing right-hand `.inspector()`. When Engage is the
active surface, the inspector shows the current View's config beside the live
list.

- **For:** sits *beside* the list, so preview is free; the pane already exists.
- **Against:** hard contention. `AppModel`'s own comments reserve the inspector
  for `ActionFields` (DO-94) and P10's urgency ledger, and `selectedActionID`'s
  `didSet` auto-opens it to the selected action's fields. "Show the View editor
  when no row is selected" means selecting any row silently swaps your editor
  away mid-edit — a mode collision that needs its own arbitration story. Also
  the inspector is a fixed 372 pt: a multi-row filter builder with field /
  operator / value on each line is cramped there.

### Approach C — inline expandable config region in the engage header ← chosen

The preset **pill bar** lives at the top of the Engage content region (where
§8.6 already says presets belong). An **Edit** affordance expands a
**full-width configuration panel** *between the pill bar and the list*. The list
stays visible below it and re-renders live as you tune. Collapsing the panel
returns to the plain pill bar. This is the Linear / Apple Mail "filter bar"
pattern.

- **For:** best fit to the discriminating constraint — full width for a
  comfortable filter builder, the list stays on screen and updates live, and it
  reuses **no** contended real estate (the inspector stays free for
  ActionFields / ledger; no new sheet-vs-sheet exclusion to reason about). It
  reads as "you are configuring *this* list," which is exactly the mental model.
- **Against:** it is a new UI region ListView doesn't have yet (its toolbar is
  just "Sync now" today), so there is genuine net-new view code — but that work
  is unavoidable under any option, since the pill bar itself is unbuilt.

**Decision: Approach C.** Live preview is the whole point of the surface;
Approach C is the only one that keeps the result visible *while* you edit,
without fighting the inspector's existing owners.

## 3. Chosen design

### 3.1 Where it lives, and the working-copy model

Engage always has one **live working View** — the View currently driving the
list. Selecting a preset pill loads that preset's spec into the working View.
Editing tunes the working View *in place*, and the list below reflects every
keystroke. This "dirty working copy" is the single mechanism behind create,
edit, and save:

- The working View is **dirty** when it deviates from the preset it was loaded
  from (or when it was started blank). A small **dot** on the active pill marks
  dirt (`Today ●`), echoing the unsaved-document convention.
- **Save** on a clean-loaded preset updates that preset in place. **Save** on a
  dirty or blank working View offers *Update "Today"* or *Save as new preset…*.
- There is no separate "new preset" modal flow: **New** simply clears the
  working View to defaults (nothing selected, empty filter, urgency sort) and
  opens the editor; the first Save names it.

This mirrors how DO-94's `ActionFieldsModel` already works (a persistent model
that writes as you go), rather than the staged-draft sheets — the difference is
that a *preset* write is explicit (Save), because unlike an action field, an
un-saved tuning of the list is a legitimate, common state (a throwaway ad-hoc
filter you never name). The working View persists across app launches as
app-local UI state (not synced); only *named presets* are the synced entity
(DO-35).

### 3.2 The pill bar

Top of the Engage region, above the list. Sentence-case pill labels; the active
pill uses the indigo accent fill, others are hairline-bordered neutral pills
(the design system's `--radius-pill`, `StatusPill`-adjacent styling).

```
┌──────────────────────────────────────────────────────────────────────┐
│  ⚡ Engage                                                    ⟳ Sync    │  ← toolbar
├──────────────────────────────────────────────────────────────────────┤
│  ( Today ● )  ( Errands )  ( At computer )  ( Reading )   … ⌄   ✎ Edit │  ← pill bar
├──────────────────────────────────────────────────────────────────────┤
│  Draft API spec                                             24.4       │
│  Email the contractor                                      18.1       │  ← live list
│  …                                                                     │
└──────────────────────────────────────────────────────────────────────┘
```

- **Active pill** = accent fill. **Dirty dot** (`●`) appears on the active pill
  when the working View deviates from it.
- **Overflow (`… ⌄`)** — when pills exceed the bar width, the rightmost collapse
  into a "more" menu (a `Menu`), newest-fit-first. (Open question O-1 on whether
  we ever scroll instead.)
- **`✎ Edit`** toggles the config panel (§3.3) open/closed for the *active*
  working View. Keyboard: **⌘E**.
- **Switching pills while dirty** prompts a small non-blocking confirm ("Discard
  unsaved changes to this view?") — consistent with the never-silent-loss ethos.
  Choosing a pill you already have selected is a no-op.
- Reorder: **drag a pill** to reorder; order persists (DO-35 reorder). A
  right-click context menu on a pill offers Rename / Duplicate / Delete /
  Move-to-front.

### 3.3 The configuration panel

Full-width, appears between the pill bar and the list, `--radius-lg`, hairline
top/bottom borders, `--surface`. Sectioned to match the five axes, each an
ALL-CAPS `--tracking-label` micro-header. The panel scrolls internally if tall;
the list below never loses its top rows.

```
┌──────────────────────────────────────────────────────────────────────┐
│  FILTER                                        Match ( all ▸ any )     │
│   • [ Status      ▾] [ is any of ▾] [ To Do ✕ ] [ Backlog ✕ ] ( + )   │
│   • [ Tag         ▾] [ is any of ▾] [ @computer ✕ ]           ( + )   │
│   • [ Time avail. ▾] [ ≤          ▾] [ 30 min          ▾ ]            │
│                                                       [ + Add filter ] │
│                                                                        │
│  SORT      [ Urgency ▾]  ( descending ▾ )                             │
│  GROUP BY  [ None ▾]                    DISPLAY  ( ranked list | tree )│
│  LIMIT     [ ● show all  ○ top [ 12 ] ]                               │
│  INBOX     [✓] Include Triage (inbox) items                          │
│                                                                        │
│  ────────────────────────────────────────────────────────────────    │
│  Showing 7 of 41 actions            [ Revert ]  [ Save ▾ ]   [ Done ] │
└──────────────────────────────────────────────────────────────────────┘
```

Each axis in detail:

#### Filter predicate — the approachable-composable axis

This is the axis with real modeling risk. DO-34's Today =
`planned-today ∪ due-today ∪ top-urgency` is a **union**, so a flat AND-of-
conditions builder — the obvious approachable default — *cannot express the
seeded preset*, contradicting "editable like any preset." The predicate model
therefore must support at least one level of boolean choice.

**Model:** a top-level **match-any / match-all** toggle over a **flat list of
condition rows** (the Things 3 / Apple Mail "any/all" pattern). This is
OR-of-conditions or AND-of-conditions — one level, not arbitrary nesting.
Arbitrary nested boolean groups are explicitly deferred to v1.x (O-4).

- One **condition row** = `[field ▾] [operator ▾] [value…]`, with a per-row
  remove (`✕`) and an `Add filter` at the bottom.
- **Field** menu lists only fields that exist in the current build (see §5 on
  graceful degradation): Status, Tag, Priority, Energy, Time available, Area,
  Availability, Due, Defer/available, Planned. Picking a field defaults the
  operator and value control to that field's natural type.
- **Operator** is field-typed:
  - set-valued fields (Status, Tag, Priority, Energy, Area): `is any of` /
    `is none of`, value = a multi-select of chips.
  - duration (Time available): `≤` / `≥` / `between`, value = human-bucketed
    duration pickers (5 / 15 / 30 min / 1 / 2 h …) mapping to stored seconds.
  - dates (Due / Defer / Planned): `is before` / `is on or before` / `is after`
    / `is within [N] days` / `is set` / `is not set`, with **relative anchors**
    (`today`, `end of week`) first-class so "due on or before today" survives
    the clock advancing.
  - Availability: `is available` / `is blocked` / `is deferred` (derived; §8.5).
- A special rank-relative condition **`Top urgency [N]`** expresses the third
  operand of Today's union. It is a membership rule ("this action is among the
  N highest-urgency available actions"), resolved *after* scoring. Listing it as
  a normal condition row is what makes Today genuinely "editable like any
  preset" — it opens showing three legible rows under **match: any**:

  ```
  Match ( any )
   • Planned   is on or before  today
   • Due       is on or before  today
   • Top urgency  12
  ```

- **Empty-filter semantics:** match-all with zero rows = *everything*
  (engage-visibility predicate still applies underneath, §8.5). match-any with
  zero rows = *nothing* — the panel shows an inline hint ("Add a filter, or
  switch to match all to show everything") rather than a silently empty list.

#### Sort spec

`[field ▾] (direction ▾)`. Fields: Urgency (default), Due date, Planned date,
Title, Date added. Direction toggles ascending/descending. v0.5 is single-key
sort; a secondary sort key is deferred (O-5). Urgency-descending is the seed
default for every new View.

#### Grouping

`[None ▾]`. Options: None, Area, Project, Priority, Energy, Due (Today /
This week / Later / None), Tag. Grouping is orthogonal to sort — within each
group, the sort spec orders rows. Grouping headers use the ALL-CAPS label
treatment.

#### Display mode

Segmented control `( ranked list | tree )` — the DO-38 outline/tree vs. flat-
ranked-list axis, and the one thing §8.6 says distinguishes planning from
engage. In the Engage surface this defaults to **ranked list**; the same editor,
reached later from Planning, defaults to **tree**. Tree mode dims the grouping
control (grouping and hierarchy compete) with a caption explaining why.

#### Limit (new axis — see §5)

`( ● show all  |  ○ top [N] )`. §8.6 is "not opinionated about one vs. N," so
the count is user-set, not fixed. Distinct from the `Top urgency [N]` *filter
condition*: Limit caps the *rendered* result of the whole View; `Top urgency` is
a *membership* rule feeding a union. (A "top 3" engage glance uses Limit; Today
uses the condition. Both can coexist.)

#### Include-inbox

`[✓] Include Triage (inbox) items` — the per-View flag, defaulted **on** for new
Views (§8.6). Unchecking is how you build a "no inbox noise" focus View; a
pinned inbox View is just filter = `Status is any of [Triage]`, resolving Q-INB
exactly as the PRD says.

### 3.4 Save / rename / delete / reorder

- **Save ▾** (footer): on a clean-loaded preset → *Update "Today"*. On a dirty
  or blank View → a menu: *Update "Today"* and *Save as new preset…* The latter
  opens a tiny inline name field (not a sheet — stays in the panel), sentence-
  case placeholder "New view name". Enter commits.
- **Rename:** context-menu on the pill, or double-click the pill label → inline
  editable text. Writes a `setPresetName` mutation.
- **Delete:** context-menu → confirm ("Delete view \"Errands\"? This can't be
  undone."). Deleting the active preset falls back to Today. **Today itself is
  not deletable** (see §3.5).
- **Reorder:** drag pills (§3.2); order is a stored per-preset sort index synced
  with the preset (DO-35).
- **Revert** (footer): discards working-copy edits back to the loaded preset's
  saved spec. Disabled when not dirty.
- **Done** (footer): collapses the panel, keeping the working View as-is
  (dirty or not) — closing the editor is not "save" and not "discard"; the
  working View simply persists.

### 3.5 The Today preset

Today ships **seeded** (DO-34) and is **editable like any other preset** — it
opens in exactly this editor showing the three-row match-any predicate above,
plus urgency-descending sort. Two guardrails distinguish it:

- It is **not deletable** (the Delete item is absent from its context menu) — it
  is the acceptance-checklist workflow #4 and the app's default landing View. It
  *is* fully editable and renameable; a user who edits it owns the result.
- **Restore default:** because Today is seeded, its context menu offers *Reset
  to default* — re-seeds the original spec. This is the safety valve that makes
  "editable" non-scary: you can tinker freely and always get the shipped Today
  back. (Non-seeded presets have no such item; there is no canonical default to
  restore.)

Seeding detail for the implementer: Today is inserted **once**, keyed by a
stable well-known preset id, on first launch / empty-preset-store — never
re-inserted if the user later deletes… but Today can't be deleted, so the seed
guard is simply "insert if the well-known id is absent," which also survives a
fresh sync onto a second client (the id is stable, so both clients converge on
one Today rather than duplicating it).

### 3.6 Keyboard interaction

- **⌘E** — toggle the config panel for the active View.
- **⌘S** — Save (opens the Save ▾ menu if the target is ambiguous, else updates
  in place).
- **⌘1 … ⌘9** — switch to the Nth preset pill.
- **Return** in a value field — commit that condition (already live-previewed;
  Return just blurs).
- **Tab / ⇧Tab** — move across field → operator → value → next row; the
  `+ Add filter` button is in the tab order last.
- **⌫** on a focused (non-editing) condition row — remove it.
- **Esc** — collapse the panel (equivalent to Done; never discards — Revert is
  the discard).

### 3.7 Empty & error states

- **No presets beyond Today:** the pill bar shows just `Today` + `✎ Edit`; no
  empty-state card needed (there is always Today).
- **Empty result (valid filter, nothing matches):** the list shows the existing
  `ContentUnavailableView` idiom with copy naming the reason — e.g. "No actions
  match this view. 41 actions are hidden by the filter." (declarative, per the
  content guidelines), plus an *Edit view* shortcut.
- **match-any with zero conditions:** inline hint in the panel (§3.3), list
  empty but explained — not a bare blank.
- **Invalid value (e.g. empty `top [N]`):** the row shows a hairline-red border
  and the footer count reads "—"; the working View holds its last valid state so
  the list never flickers to empty on a mid-edit keystroke.
- **A field referenced by a saved preset no longer exists** (e.g. a synced
  preset from a newer client using a field this build lacks): the condition row
  renders **disabled** with a caption "Unknown filter — ignored on this device"
  and is skipped in evaluation, never dropped from the stored spec (so it
  round-trips back intact). See §5.

## 4. Mapping to the DO-38 View model

The editor is a pure function of a serializable `View` value and writes a new
`View` value back. Concretely the editor requires the DO-38 tuple to be:

```
View = (
  filter:       ViewFilter,        // §4.1 — the composable predicate
  sort:         SortSpec,          // field + direction
  grouping:     Grouping,          // enum incl. .none
  displayMode:  DisplayMode,       // .rankedList | .tree
  includeInbox: Bool,              // defaulted true
  limit:        ResultLimit        // .all | .top(Int)     ← NEW, see §5
)
```

A **Preset** (DO-35) is a synced entity wrapping a `View` plus identity/config
the View itself doesn't carry:

```
Preset = (
  id:        Preset.ID,    // stable UUID; Today uses a well-known constant id
  name:      String,
  view:      View,
  sortIndex: Int,          // pill order (reorder axis)
  isSeeded:  Bool          // true for Today → enables "Reset to default"
)
```

### 4.1 The filter predicate — serializable shape

Specify it as a **typed, field-keyed enum of conditions**, *not* stringly, so it
serializes cleanly and wave-3 sees the exact shape:

```
struct ViewFilter: Codable, Equatable, Sendable {
  enum Match: Codable { case all, any }   // top-level combinator (one level)
  var match: Match
  var conditions: [Condition]
}

enum Condition: Codable, Equatable, Sendable {
  case status(SetMatch<ActionStatusCategory>)   // is any of / none of
  case tag(SetMatch<Tag.ID>)
  case priority(SetMatch<Priority>)
  case energy(SetMatch<Energy.ID>)
  case area(SetMatch<Area.ID>)
  case timeAvailable(RangeMatch<Duration>)      // ≤ / ≥ / between (seconds)
  case due(DateMatch)                           // before/onOrBefore/after/within/isSet…
  case deferred(DateMatch)
  case planned(DateMatch)
  case availability(AvailabilityMatch)          // available / blocked / deferred
  case topUrgency(count: Int)                   // rank-relative; resolved post-scoring
  case unknown(RawCondition)                    // forward-compat carrier, §3.7 / §5
}
```

Where `SetMatch<T>` is `{ op: .anyOf | .noneOf, values: [T] }`, `RangeMatch` and
`DateMatch` carry their operator + a value (dates use **relative anchors** —
`.today`, `.endOfWeek`, `.absolute(Date)` — so "due ≤ today" is evaluated
against the clock at read time, per the availability/urgency "pure function of
inputs + clock" rule, §8.5). `unknown` preserves an unrecognized serialized
condition verbatim so a preset authored on a newer client round-trips through an
older one without data loss.

### 4.2 View-model fields the editor forces — call-outs for the DO-38 implementer

1. **`limit: ResultLimit` is a NEW axis not in DO-38's five-tuple.** Both DO-34
   ("top urgency") and §8.6 ("show as many results as asked for … not
   opinionated about one vs. N") imply a count/limit, but the tuple omits it.
   Add `ResultLimit = .all | .top(Int)`. (This is separate from the
   `topUrgency(count:)` *condition*; see §3.3 Limit.)
2. **The evaluator must support rank-relative conditions.** `topUrgency(count:)`
   can only be resolved after every candidate is scored, so DO-38's evaluation
   is two-pass: filter the non-rank conditions → score → resolve rank conditions
   → apply sort/limit/grouping. Flag this so the evaluator isn't written as a
   single streaming `filter`.
2b. **Match-any/match-all is mandatory, not a nicety.** DO-38 must model the
   predicate as `(Match, [Condition])`, minimum — a bare `[Condition]`
   (implicit AND) cannot represent Today. This is a logic constraint, not a
   taste call.
3. **Relative date anchors** must be first-class in `DateMatch` (not baked to an
   absolute `Date` at save time) or Today silently rots at midnight.
4. **`unknown`/forward-compat carrier.** Presets sync (DO-35). A newer client
   can author a condition an older build can't parse. The Codable model needs a
   pass-through case so decoding never fails and never drops the condition.
5. **Preset needs `sortIndex` and `isSeeded`** beyond the raw View (reorder +
   Reset-to-default).
6. **Today's stable well-known id** — seed by constant id, "insert if absent,"
   so two clients converge rather than duplicate.

None of these are UI decisions; they are model shapes the editor's existence
requires, surfaced now so DO-38 lands them rather than DO-35/34 retrofitting.

## 5. Graceful degradation across phases

The filter fields reference tags (P8), energy (P7), area (P8) — data types that
land in later phases than the View model itself. The editor must **enumerate
whatever fields exist in the current build** and degrade cleanly:

- The Field menu is built from a runtime capability list, not a hardcoded set —
  a field whose backing type isn't in the build simply isn't offered.
- A *saved* condition over a not-yet-present field renders via the `unknown`
  carrier (§3.7): disabled row, "ignored on this device," skipped in evaluation,
  preserved in storage. This is the same mechanism that protects against a
  newer-client preset and against a field being removed — one code path.

So the editor can ship the moment DO-38 exists, offering only Status / dates /
availability / priority, and light up Tag / Energy / Area filters automatically
as P7/P8 land — no editor change required.

## 6. Open questions for June

Genuine taste calls only; everything structural is decided above so wave-3 is
not blocked.

- **O-1 — pill overflow: menu vs. scroll.** Spec'd as a "more ⌄" menu
  (newest-fit-first). A horizontal scroll strip is the alternative. Menu keeps
  the bar height fixed and calm; scroll keeps every preset one gesture away.
  Leaning menu; flagging in case you want all pills always visible.
- **O-2 — default display mode for a *new* preset created from Engage.**
  Spec'd as `ranked list` (you're in Engage; that's the engage register). If you
  think a new View should inherit whatever the *currently active* preset uses
  instead, say so.
- **O-3 — should switching pills while dirty auto-save, prompt, or silently
  discard?** Spec'd as *prompt* (never-silent-loss ethos). If the throwaway ad-
  hoc filter is common enough that a prompt every time annoys, "silently keep
  the dirty working copy per-preset" is an alternative — heavier state, no
  prompt.
- **O-4 — depth of boolean composition for v0.5.** Spec'd as **one level**
  (top-level any/all over a flat condition list), nested groups deferred to
  v1.x. This covers Today and every workflow-#8 example I can find. Confirm you
  don't need `(A and B) or (C and D)` in v0.5.
- **O-5 — secondary sort key.** Spec'd single-key for v0.5. Multi-key sort
  (urgency, then due) is a plausible want; deferred unless you say otherwise.
- **O-6 — Today's Planned/Due conditions read `≤ today`, not `= today`.**
  §8.6 literally defines Today as "planned-for-today ∪ due-today ∪ top
  urgency" — exact-day matches. §3.5's worked example (and §3.3's operator
  discussion) instead spec both conditions as `is on or before today`, an
  inclusive range that also surfaces overdue items. That's the more useful
  reading for an engage-and-go view, and it's why I chose it, but it's a
  reinterpretation of §8.6's exact-day wording, not a direct restatement.
  Confirm the inclusive range is what you want for the seeded Today preset.

## 7. Discovered issues (suggested tickets)

Unrelated gaps noticed while designing this; not addressed here.

- **DO-38 is missing a result-limit axis.** Its five-tuple has no count/limit
  field, but DO-34 and §8.6 both require one. Suggested ticket: *"View model:
  add ResultLimit (.all | .top N) axis."* (Or fold into DO-38 before it starts.)
- **The engage pill bar has no home in the current shell.** `ListView`'s only
  toolbar is "Sync now"; there is no header region for pills or the Edit
  affordance. Suggested ticket: *"Engage header: preset pill bar + config-panel
  host region."* (Prereq for DO-35's pills UI regardless of this editor.)
- **No "Reset to default" primitive for seeded entities.** Today needs it (§3.5)
  and future seeded config (default energy enum, default coefficients) will want
  the same "re-seed by well-known id" affordance. Suggested ticket: *"Seeded-
  entity reset: restore a well-known-id record to its shipped default."*
- **Preset entity needs its own sync mutations.** DO-35 says presets are a
  synced entity but the mutation set (create/rename/delete/reorder/set-view)
  isn't enumerated anywhere I found. Suggested ticket: *"Preset mutations:
  create / setName / setView / setSortIndex / delete in SharedMutations."*
