# WhatDo PRD — Amendment Notes

> Post-roast clarifications, resolutions, and new specs to be folded into the PRD proper.

---

## New Section: Review

**Core mechanic:** Each Area/Project carries a review checklist of prompted questions (not mechanical field-checks). Review frequency is also a per-node property.

**Inheritance:** CSS cascade semantics.

- Children inherit parent checklist items and review frequency
- A child may suppress, override, or append individual items
- Effective checklist for a node = parent's items (with child's overrides applied) + child's own additions

**Session behavior:** Reviewing a node presents its effective checklist (resolved inheritance chain), not the raw stored list.

**Scope:** Needs its own dedicated PRD section — not a footnote.

---

## Urgency Engine Amendments

### Areas carry specific coefficients

§8.3 lists "specific-project coefficients" as a term, but urgency breakdowns should also surface area-level inherited coefficients (e.g. `inherited from area X (+3.0)`). The spec must explicitly state that Areas, like Projects, can carry specific coefficients that flow down the inheritance chain. The term name in the formula and the breakdown display should be generalized: **specific-node coefficients**, applicable to both Areas and Projects.

### Planned date feeds urgency (Q-PD resolved)

Planned date is not purely a display field. Behavior:

- On the planned day: urgency boost applied
- As the planned day recedes into the past without completion: boost increases over time
- Exact coefficient and decay function TBD during design

### Blocking status coefficient (direction clarified)

The **blocking** task gets the urgency boost (it is preventing other work). Magnitude is user-configurable.

---

## Inbox Items Urgency (Q-INB partially resolved)

Inbox items (null-parent state) carry urgency. Resolved behavior:

- Inbox items have a user-configurable urgency modifier
- Default is set high (exact default value TBD, but intentionally surfaces inbox items prominently in engage)
- This prevents captured-but-unprocessed items from silently dying

Remaining open: does the inbox get a dedicated view, an engage preset, or both? Still a design question.

---

## Cycle Rejection — Runtime Concern (not resolved by type system)

The claim that "cycles won't even compile" does not hold at runtime. Entities are identified by UUID; `Action(parentID: someUUID)` compiles regardless of whether that UUID creates a cycle. Local cycle checks pass independently per client.

**The unresolved case:** Two clients offline independently establish A→B and B→A. Each passes its local check. They reconnect. Server reconcile receives both mutations.

This is a **runtime conflict that must be specified**, not a type-level invariant. Required spec additions:

- Server-side cycle detection on reconcile
- Defined resolution behavior: which mutation wins, and what happens to the losing one (reject + notify client? silently drop?)
- UX for the client that "loses" (their edge disappears; do they see an explanation?)

Add to open questions or resolve explicitly before design.

---

## Field Type Clarifications

### Time available

Stored as seconds. UI presents human-friendly bucketing (design concern).

### Energy

User-configurable enum. Default values: High / Medium / Low. Backed by a typed structure to allow user renaming and reordering. Filterable in engage.

### Context

Contexts are tags. No separate typed field. The GTD "context" concept is modeled entirely within the tag system.

---

## Tombstone Cascade

Deleting an entity deletes all of its children recursively. This must be:

- Made explicit in UX (confirmation language names affected children or count)
- Specified in the sync model (cascade tombstones propagate as individual mutations per child, not as a parent-only tombstone that clients must infer from)

---

## Quick Capture — Additional Spec

Available from every top-level screen on both platforms, consistent with OmniFocus behavior. Additionally: keyboard shortcut (macOS), and eventually API / Share Extension.

**Still needs spec:**

- Minimum field set in the capture sheet (title-only? title + defer date + tags?)
- Offline capture behavior (optimistic local write, syncs on reconnect — presumably consistent with rest of sync model, but confirm)
- Any behavioral differences between iOS and macOS entry points

---

## Success Criterion (updated)

"Not feel pulled to try anything else" is not a testable bar. Proposed replacement:

1. Enumerate the 10 most-used OmniFocus workflows explicitly
2. Each must pass in WhatDo
3. OmniFocus not opened for 30 consecutive days

Author to document the 10 workflows before design begins — this also functions as a requirements-completeness check.

---

## Non-Changes (roast items explicitly dismissed)

| Item                        | Resolution                                                                                             |
| --------------------------- | ------------------------------------------------------------------------------------------------------ |
| Custom sync server scope    | Intentional. Author wants to build the sync engine. CloudKit not under consideration.                  |
| Manual urgency override     | Priority field and user-defined coefficients are sufficient. No dedicated "pin/boost" mechanic needed. |
| Goal entity deferral        | Areas cover MVP needs. Goals remain deferred to v1.5.                                                  |
| Success criterion as a vibe | Partially. See updated criterion above.                                                                |