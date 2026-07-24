# WhatDo iOS — Visual Design Pass (2026-07-23)

Device: iPhone 17 Pro, iOS 26 sim, light mode. Eight screenshots reviewed; all
match their filenames. Anchored to the handoff (`design_handoff_whatdo_macos/README.md`)
and the shipped `Sources/DesignSystem/` tokens.

## Overall read

**The design system is faithfully built; the screens don't apply it.** The
token layer (`DesignColor.swift`, `UrgencyScore`, `PriorityFlag`, `StatusPill`,
`DesignTypography`) is a careful, correct encoding of the handoff — signature
indigo `#5B6BFF`, the cool→hot urgency ramp, ascending-bar priority, the
mono/tabular numeral role, hairline-over-shadow structure. But the *screens*
lean on default SwiftUI chrome (`List`, `Form`, `Color.accentColor`, plain
`Text` menus), so the parts of the language that make WhatDo look like WhatDo —
**indigo, mono numerals, the priority flag, the meta line** — never actually
surface. What ships right now reads as a generic system-blue iOS list app, not
the "quietly confident, numbers-first, indigo-accented" product the handoff
specifies.

The macOS→iOS translations that *are* present (bottom tab bar collapsing the
three-column split, the "More" overflow tab, grouped `Form` for Settings) are
correct platform adaptations, not fidelity misses. The gap is narrower and more
fixable than "redesign the screens": it's mostly **wiring the existing tokens
into the existing views**.

---

## Findings (severity order)

### 1. BROKEN — The signature indigo never reaches the UI; everything is system blue

**Screens:** all (Today pill, "Sync now", "Clarify", "Add", "None", tab
selection, "Reset" — every accent is `#007AFF` system blue, not indigo `#5B6BFF`).

`grep` confirms there is **no `.tint(...)` anywhere in the app tree and no
`AccentColor` asset catalog**. `App/iOS/Sources/WhatDoApp.swift` wraps
`AppTabView` in a bare `WindowGroup` with no tint. Worse, the two places that
*do* reach for accent use `Color.accentColor` (system) rather than the token:
`ListFeature.swift:1093` (`PresetPill`) and `SidebarView.swift:162–163,262–263`.
So the one hue the handoff calls "the only signature hue" is absent from the
running app.

**Why it matters:** indigo is the entire brand signal and the handoff's rule is
"used sparingly, but it *is* the accent." Falling back to system blue erases the
product's identity on every screen at once — the cheapest-to-fix, highest-impact
visual defect in the set.

**Fix (quick win, ~10 min):** apply `.tint(DesignTokens.Color.accent)` once at
the `TabView` in `AppTabView.body` (and the macOS `AppView` root). Then swap the
two literal `Color.accentColor` sites to `DesignTokens.Color.accent`. One root
modifier repaints Today, Sync now, Clarify, Add, tab selection, and the "None"
menu in the correct hue.

### 2. BROKEN/MISLEADING — Engage rows show "None" and never use `PriorityFlag`

**Screen:** ios-01-engage. Both tasks render `8.0` then a blue **"None"** then a
checkmark.

`ActionRow` (`ListFeature.swift:1148–1162`) renders priority as a `Menu` whose
label is `action.priority.rawValue.capitalized`. Every task defaults to
`.none`, so **every row says "None" in accent blue** — it reads as either data
("this task's priority is None") or a link, but it's actually a control. The
handoff instead specifies the `PriorityFlag` (ascending bars) shown **only when
set** ("PriorityFlag if high"). `PriorityFlag.swift` is fully built and
correct — and **entirely unused** by the engage row. So this is three problems
at once: a misleading label, a fidelity gap, and dead code.

**Why it matters (GTD glanceability):** the engage list is the "what now?"
answer. A column of identical blue "None"s is visual noise that competes with
the actual signal (the urgency score) and the checkbox, and buries the one case
that should stand out (a genuinely high-priority item).

**Fix:** in `ActionRow`, render `PriorityFlag(action.priority)` (it already
short-circuits `.none` to `EmptyView`) inline before the title. Move the
priority *picker* into the row's existing `.contextMenu` (or the detail
inspector), where a control belongs — not masquerading as a trailing value.

### 3. CRAMPED — Coefficient rows wrap titles to three lines

**Screen:** ios-07/08-settings. "Planned-date base boost", "Planned-date growth
per day" wrap to three lines; the value/stepper/Reset cluster is jammed right.

`CoefficientKnobRowView` (`Settings.swift:525–549`) is a single `HStack`:
title `VStack` · `Spacer` · 56 pt `TextField` · `.controlSize(.large)` `Stepper`
· always-visible `Reset`. That's four horizontal zones plus a stepper designed
for a wide macOS `Form`. At iPhone width the title is the only flexible element,
so it wraps to three lines while a permanently-disabled "Reset" eats trailing
space.

**Why it matters (tap targets + Dynamic Type):** at default type it already
wraps; at larger accessibility sizes it will be unreadable, and the 56 pt field
+ compound stepper leave sub-44 pt hit areas.

**Fix:** restructure for compact width. Use `LabeledContent` (title + "Default"
caption as the label, the editor as the value) so the title gets the row's full
width and the control drops below or right-sizes. Replace always-on `Reset` with
a leading/trailing **swipe action** (`.swipeActions`), shown only when
`isOverridden`. This is the biggest layout offender and worth a real pass, not a
one-liner.

### 4. CRAMPED — Floating tab bar overlaps the last scrollable rows

**Screens:** ios-07 (Energy "…boost" row clipped at bottom), ios-08 (Energy
"Low" row half-hidden behind the bar).

The iOS 26 floating tab bar overlays content; the `Form` in `SettingsView`
(`Settings.swift:438–468`) isn't reserving room for it, so its last section
scrolls *under* the bar and can't be fully reached.

**Why it matters:** content that can't be scrolled clear of the chrome is a
functional defect, not just cosmetics — the user cannot see or tap the last
energy option.

**Fix:** add a bottom `safeAreaInset`/`.contentMargins(.bottom, ...)` (or a
spacer footer) sized to clear the floating bar on the scroll containers in
`SettingsView` and any other tall `List`/`Form`. Verify the same on Engage once
the list grows past one screen.

### 5. INCONSISTENT — Coefficient values render in sans, not the mono role

**Screen:** ios-07/08. The `8.0` urgency badge on Engage is correctly mono
(`UrgencyScore` uses `Typography.mono` + `.monospacedDigit()`), but the Settings
value fields (`0`, `1`, `3`, `0.5`, `10`…) are plain system sans — the
`TextField("Value", …)` at `Settings.swift:537` has **no `.font`** applied.

**Why it matters:** the handoff is explicit — mono/tabular figures for "every
number, date, **coefficient**, and the urgency ledger." Coefficients are the
canonical mono case, and they're the one place it's dropped. It also breaks
vertical alignment of the value column.

**Fix (quick win):** `.font(DesignTokens.Typography.mono(...))` +
`.monospacedDigit()` on the value `TextField` (and the resolved-value display).

### 6. CRAMPED — Planning nav title truncates to "Plan…"

**Screen:** ios-02-planning.

`AppTabView` sets `.navigationBarTitleDisplayMode(.inline)` for primary tabs, so
the mechanism isn't large-title spill — it's **bar-width competition**.
`PlanningView.toolbar` (`PlanningView.swift:65–80`) puts a `.segmented` `Picker`
(All / Available) **and** a collapse-all button in the trailing bar area; the
wide segmented control shoves the inline title into a sliver that truncates to
"Plan…". (Separately, the More-tab root omits a display mode and defaults to a
large title — a minor inconsistency with the other four tabs.)

**Why it matters:** a truncated screen title in the primary chrome looks broken
and is the first thing the eye hits.

**Fix:** move the All/Available control out of the nav bar into a **content-area
filter row** at the top of the list (matching the handoff's Engage filter-row
pattern), or place it in `.principal` and shorten the collapse control. Don't
just shorten the title string — the bar is genuinely over-subscribed.

### 7. POLISH — "Sync now" is a heavy text pill competing with Capture

**Screen:** ios-01-engage. The Engage toolbar shows a bordered **"Sync now"**
pill next to the Capture glyph (`ListFeature.swift:998` adds it as a bare
`Button` in `.toolbar`). It's visually the loudest element on the primary
surface, yet sync is a background/ambient concern the handoff models as a quiet
bottom-left "Synced" indicator — never a prominent button.

**Fix:** demote to pull-to-refresh (`.refreshable`) and/or a small status
affordance; reclaim the toolbar slot so **Capture** is the unambiguous primary
action. (Needs a small product call — see decisions list.)

### 8. POLISH — Empty states are on-brand but use default-weight SF Symbols

**Screens:** ios-02/03/04/06. The `ContentUnavailableView`s ("Nothing to plan
yet", "Nothing to review", "No tags yet") are declarative, sentence-case, no
emoji — correctly matching the handoff's tone. Minor: the glyphs are default SF
Symbol weights, not the handoff's Lucide 2px-stroke look, and the Planning icon
uses `LucideIcon.listTree.systemName` (an SF mapping). Fine for MVP; note only if
a later pass bundles the Lucide/brand iconography.

---

## Quick wins (≤1h each)

- **Apply `.tint(DesignTokens.Color.accent)` at the app root** and swap the two
  `Color.accentColor` literals to the token (Finding 1). Highest impact / lowest
  cost in the whole set.
- **Mono the Settings coefficient values** (Finding 5) — one `.font` +
  `.monospacedDigit()`.
- **Bottom `safeAreaInset` to clear the floating tab bar** on `SettingsView`
  (Finding 4).
- **Render `PriorityFlag` and stop showing "None"** in `ActionRow` (Finding 2,
  view-layer half — the picker relocation is slightly more).
- **Move Planning's All/Available filter out of the nav bar** (Finding 6).

## Needs a design decision (June's call)

- **Priority as a control vs. a flag.** Confirm the intended engage-row
  interaction: flag-only display with editing in the detail/inspector (handoff's
  model), vs. an inline picker. Drives Finding 2's picker placement.
- **Sync affordance.** Keep a visible "Sync now", or go pull-to-refresh + a
  quiet status line? (Finding 7.)
- **Capture prominence.** The handoff wants a *prominent* Capture button; iOS
  currently uses a small `square.and.pencil` toolbar glyph
  (`AppTabView.captureToolbar`). Decide whether Capture deserves a stronger
  affordance (e.g. a bottom-bar accessory or a more prominent toolbar treatment).
- **Engage row meta line.** The handoff's engage row carries area path,
  due/planned dates, tags, and an `EnergyMeter`; the shipped row is title +
  score + priority only. Decide how much of that meta belongs on iPhone-compact
  rows vs. the detail sheet (scope, not just visual).
- **Tab iconography / brand mark.** Whether to bundle Space Grotesk/Space Mono
  and the Lucide stroke set, or stay on SF Pro/SF Mono + SF Symbols (the handoff
  explicitly sanctions the SF substitution — so this is "nice-to-have," not a
  bug).

---

## Accessibility

- **The tab bar is invisible to the accessibility hierarchy (real defect).**
  `AppTabView` uses the legacy `.tabItem { Label(...) }` + `.tag(...)` API
  (`AppTabView.swift:155, 252`). Tabs report no usable AX label, so VoiceOver /
  UI tests can't address them by name. **Probable fix:** migrate to the iOS 18+
  `Tab("Engage", systemImage: "bolt", value:)` builder API, which exposes each
  tab as a proper AX element. *Verify with Accessibility Inspector / an XCUITest
  before/after* — I can't confirm the mechanism from static review, only that the
  legacy API is the likely cause.
- **Urgency "8.0" badge contrast.** The score buckets via
  `UrgencyHeat(provisionalScore:)` — `5..<15` → `.med` → `urgencyMed #D9A21B`
  (amber/gold) as 12 pt mono text on a `0.12`-opacity amber fill on white
  (`UrgencyScore.swift:35–41`). Amber-on-near-white at 12 pt is well under
  WCAG AA for text. Consider darkening the *text* rung (keep the tinted fill for
  heat) or enlarging/weighting the numeral so the badge carries its own
  contrast independent of the heat hue.
- **Dynamic Type risk in coefficient rows.** Finding 3's single-line `HStack`
  already wraps titles to three lines at default size; at accessibility sizes
  the fixed 56 pt field + compound stepper + Reset will overflow or clip. The
  `LabeledContent` restructure (Finding 3) is also the Dynamic Type fix.
- **Priority menu label.** Beyond the visual "None" problem (Finding 2), a
  trailing text control labeled "None" with no accessibility hint reads
  ambiguously to VoiceOver ("None, button"). Relocating it to the context menu
  or giving it an explicit `accessibilityLabel("Priority")` resolves both.
