# Handoff: WhatDo — macOS app

## Overview
**WhatDo** is a cross-platform (macOS + iOS) GTD application that pairs rigorous GTD capture/clarify/organize structure with a deterministic, **explainable** urgency engine. It answers one question — *"what do I do right now?"* — with a single defensible, traceable ranking. This handoff covers the **macOS app, v0.5 (MVP)**: the five core surfaces (Engage, Planning, Inbox/Triage, Review, and the urgency Inspector) plus quick-capture.

The product thesis: maximum expressive power at **planning** time, so the world collapses to one obvious next action at **engage** time — and the engine always *shows its work* so the ranking can be trusted.

## About the design files
The files in `design_reference/` are **design references created in HTML/React** — a clickable prototype showing the intended look and behavior. **They are not production code to copy directly.**

Per the WhatDo PRD, the real target is **end-to-end Swift / SwiftUI** (a native macOS app, shared Swift domain package, server-authoritative sync). Your task is to **recreate these designs natively in SwiftUI** using Apple-platform patterns (List/OutlineGroup, `.inspector()`, `NSToolbar`/`.toolbar`, SF Symbols, etc.), reading the HTML as the source of truth for layout, spacing, color, typography, and interaction — not as code to port line-by-line.

To view the reference: open `design_reference/WhatDo-macOS-prototype.html` in a browser — a **single self-contained file** (the runnable prototype with all components, tokens, and sample data inlined; no server or network needed). Use ⌘N to trigger quick-capture, click any row to expand its fields, and toggle the **(i)** toolbar button to open the urgency Inspector.

## Fidelity
**High-fidelity (hifi).** Final colors, typography, spacing, and interactions are all specified. Recreate the UI faithfully. The one translation you should make deliberately is **fonts**: the reference uses *Space Grotesk* (sans) + *Space Mono* (the ledger/numerals). On macOS you may either bundle those two Google fonts or, if you prefer native, substitute **SF Pro** + **SF Mono** — but keep the *roles* identical (mono for every number, date, coefficient, and the urgency ledger; tabular figures everywhere numbers align).

---

## Screens / Views

The app is a three-region layout: **left sidebar** (fixed ~248px) · **main view** (flexible) · **inspector** (~372px, toggled). The window is a standard macOS window; content sits on a near-white canvas (`--bg-app` `#fafafb`) with white surfaces separated by **hairline borders**, not shadows.

### 1. Sidebar (left rail, always visible)
- **Purpose:** navigation between top-level views, saved engage presets, and the area/project tree. Quick-capture lives here too.
- **Layout:** vertical stack, ~248px wide, `--surface` white with a right hairline border. Top: traffic-light window controls + a prominent **Capture** button (full-width, `+` icon, ⌘N hint). Then three groups, each with an ALL-CAPS section label (`--text-2xs`, `--tracking-label`, `--text-faint`):
  - **Views:** Engage (`Zap` icon), Planning (`ListTree`), Inbox (`Inbox`, with triage count badge), Review (`CircleCheck`, with review-due badge).
  - **Areas + projects tree:** **Areas use a hexagon outline glyph** (`Hexagon`, `--text-tertiary`); **projects use a box glyph** (`Box`, `--text-tertiary`; dimmer `--text-faint` when on-hold). Nesting via indentation. Counts right-aligned in mono. *No status dots anywhere here* — status is conveyed by icon dimming.
  - Collapsible groups with a chevron.
- **Bottom-left:** the **sync indicator** — the ONLY dot in the entire app (a small green `--active-fg` filled circle) + "Synced" label in `--text-tertiary`.
- **Selected item:** indigo-tinted row background (`--accent-tint-faint` `#f2f3ff`) + 2px inset indigo left bar (`--accent`).

### 2. Engage — "what now?"
- **Purpose:** the flat, urgency-sorted answer. The top item is a trustworthy answer, not a suggestion among equals.
- **Header:** title "Engage" + a **preset bar** (one-tap saved views: Today, At desk, Quick wins, etc. — pill buttons, active = indigo tint). Toolbar right side: a **3-way SegmentedControl** to switch layout — **Ledger / Focus / Ranked** — then an **(i) IconButton** (toggles the Inspector; `active` state when open), then a Sort IconButton. Below: a **filter row** (context/tag chips, energy, time-available) ending in an `EyeOff` icon chip meaning "deferred & blocked are hidden."
- **Layout A — Ledger (default):** a dense list. Each row: checkbox · expand chevron · title (+ `PriorityFlag` if high) · meta line (area path, due/planned dates, time) + tags · `EnergyMeter` · right-aligned `UrgencyScore` (bar variant). Row height ~comfortable (the engage register is calmer than planning). **Clicking a row expands it inline** (see *Inline fields* below). The expanded row gets a subtle `--bg-subtle` fill + inset indigo bar.
- **Layout B — Focus:** a single hero card for the #1 action — big title, full ledger preview, primary **Mark done** + secondary **Plan** buttons — with the rest as a compact list beneath.
- **Layout C — Ranked:** a numbered list (1, 2, 3…) emphasizing rank order; #1 numeral is indigo, the rest `--zinc-300`.
- **Empty state:** declarative, no emoji — e.g. "Nothing available right now."

### 3. Planning — the structure
- **Purpose:** the outline/tree of everything, including items engage hides (deferred, blocked, on-hold).
- **Header:** title "Planning" + a SegmentedControl (All / Available) + the **(i) Inspector toggle** + a collapse-all IconButton.
- **Layout:** an indented `OutlineGroup`-style tree on white surface. **Container rows** (areas = `Hexagon`, projects = `Box`): caret · icon · name (semibold) · `StatusPill` dot variant · trailing `+` to add a child; on-hold containers show a quiet `EyeOff`. **Action rows:** caret · checkbox · title · tags · right side shows either an `UrgencyScore` (if engage-visible) or a muted pill naming why it's excluded (e.g. `Ban` "blocked by Draft API spec", `Clock` "defers tomorrow").
- **Inline expand:** identical `InlineFields` panel as Engage. Excluded actions show a "Hidden from engage — {reason}" banner above their fields.

### 4. Inbox (Triage)
- **Purpose:** all captured-but-unprocessed items. Capture never forces organizing; **clarify = assign a parent**.
- **Layout:** header "Inbox" + count "N to triage." A flat list of Triage actions, each with a checkbox, title, and a **Clarify bar** (a `CornerDownRight` "file into…" parent `Select` + a "Convert to project" affordance). Empty state: centered "⌘N to capture."

### 5. Review
- **Purpose:** keep the system trustworthy without nagging. A "needs review" list off the sidebar badge. **Review contributes no urgency and is never pushed.**
- **Layout:** header "Review" + "N due." Two sections — **Due for review** and **Up to date** — each a stack of cards. A card: type icon (`Hexagon`/`Box`) · node name · `StatusPill` dot · breadcrumb path (e.g. "Personal › Health") · review frequency ("every 14d") · last-reviewed. A "due now" amber pill or "due in Nd." **Clicking a card expands** a flat checklist of prompted questions (checkboxes) + a **Mark reviewed** button that advances the next-review date by the frequency (card fades to 66% and shows "Next in Nd"). Review is **per-node and flat** in v0.5 — each area *and* project reviews independently; nothing cascades.

### 6. Inspector (the urgency breakdown) — toggled by (i)
- **Purpose:** the engine *showing its work*. This is the product's soul.
- **Behavior:** a right-hand pane (~372px) toggled by the toolbar **(i)** in Engage/Planning. When an action is open inline, the inspector shows ITS breakdown; when nothing's open, an empty state ("Open an action to see its full urgency breakdown here.").
- **Contents:** the action title + breadcrumb (Hexagon area → Box project), a **field grid** (Status with a `Workflow` glyph — *not* a circle — Priority, Energy, Time, Tags, Due/Defer/Planned dates), and the **`UrgencyLedger`** — the signature component (see below).

### Inline fields panel (shared by Engage + Planning)
Expanding any action row reveals an **OmniFocus-style editable field panel** (NOT the urgency breakdown — that's the inspector's job):
- A 2-column grid: **Status** (`StatusPill` solid), **Priority** (`PriorityFlag` + label), **Energy** (`EnergyMeter` + label), **Time** (human-friendly, e.g. "2h", "30m"), **Defer / Due / Planned** (each a date chip — solid if set, dashed "Set …" button if not; Due tinted `--urgency-high` when set), **Tags** (full width, `Tag` chips + a dashed "+ tag").
- A **Notes** textarea below (inset shadow, resizable).

---

## The signature component: UrgencyLedger

`urgency = Σ (coefficient × term)`, laid out like a **bookkeeping ledger**. This is the single most important thing to get right — an opaque score would be abandoned regardless of correctness.

**One axis only: hotter = more urgent.** Critically, the ledger does **not** use green-credit/red-debit semantics (that would clash with the heat ramp where red = most urgent). Instead:
- Each trace line shows a **label**, an optional **detail/calc** (e.g. "available 6d ago", "×2.0"), and a **contribution value** in mono.
- A term that **builds** urgency renders in strong neutral ink (`--ledger-add` `#18181b`); a term that **eases it off** renders in quiet gray (`--ledger-reduce` `#8a8f98`); silent/zero terms are faint.
- **Only the running TOTAL takes a heat color** (mapped through the urgency ramp). So green/red are never pinned to "good/bad."
- Lines that need it show inherited coefficients by name: *"inherited from area Health (+3.0)"*, *"blocking Draft API spec (+N)"*.

Term sources (all configurable coefficients): due-date proximity · age (accrues from the *available* date, not creation) · per-tag coefficients · priority · blocking-status boost · specific-node coefficients (flow down the containment chain) · planned-date (silent → boost on the day → capped growth after) · Triage/inbox modifier (defaulted high).

---

## Interactions & behavior
- **⌘N** anywhere → quick-capture sheet (modal over a scrim, blurred). Title-only is required; an "Add details — optional" disclosure reveals tags + date selects. **⏎** saves → creates an Action in **Triage**, parentless → toast "Captured to Inbox." **Esc** cancels.
- **Click a row** → expands its inline fields; clicking again collapses. The same action drives the Inspector.
- **(i) toolbar button** → toggles the Inspector pane in/out (independent of inline expand).
- **Layout SegmentedControl** (Engage) → swaps Ledger / Focus / Ranked.
- **Esc** → closes capture, collapses the open row, and closes the inspector.
- **Mark done / Plan** buttons in the inline panel and Focus hero. (Note: there is deliberately **no "Start"/in-progress state** for actions — a well-formed GTD action is one-sitting-sized.)
- **Review card** → expand → check prompts → **Mark reviewed** advances next-review date.

### Motion (Linear-grade restraint — quick, confident, no bounce)
- Durations 80–420ms (default ~180ms). Default easing `--ease-out` `cubic-bezier(0.16, 1, 0.3, 1)`.
- Caret rotation on expand (`rotate(-90deg)` → `0`), subtle row fill on hover/select. Sheet entrance animates **transform only** (never opacity from 0 — that can strand content invisible). Honor `prefers-reduced-motion` (collapse durations to 0).
- **Hover** = subtle surface fill (`--surface-hover`) or accent darken. **Press** = a further darken (no scale/shrink on dense controls). **Focus** = 3px indigo ring (`--focus-ring`), never a removed outline.

## State management
Mirror these in your SwiftUI view models (the PRD specifies a server-authoritative, offline-first sync model — see it for the real data layer):
- `currentView` (engage/planning/inbox/review)
- `selectedActionID` (drives inline expand + inspector contents)
- `inspectorOpen` (bool, toolbar toggle)
- `engageLayout` (ledger/focus/ranked)
- `captureOpen` (bool)
- transient `toast`
- Per-view: tree open/closed map (Planning), review checklist + reviewed state (Review).
- **Urgency and availability are derived, never stored/synced** — pure functions of synced inputs + the clock. Don't persist them.

## Design tokens
All design tokens are reproduced in full in the **Design tokens** section above. The complete CSS source (one file per concern) lives in the main design-system project under `tokens/*.css`.

**Neutrals (warm-cool zinc):** `#fafafb` `#f4f4f6` `#ededf0` `#e4e4e8` `#d3d3da` `#a8a8b3` `#8a8f98` `#62636c` `#44454d` `#2a2a30` `#18181b` `#0e0e10`.
**Accent (indigo — the only signature hue, used sparingly):** accent `#5b6bff` · hover `#4a54eb` · active `#3a42c9` · tint `#e7e9ff` · faint tint `#f2f3ff`.
**Surfaces:** canvas `#fafafb` · subtle `#f4f4f6` · surface `#ffffff` · scrim `rgba(24,24,27,0.32)`.
**Borders (carry structure):** hairline `#e4e4e8` · base `#d3d3da` · strong `#a8a8b3`.
**Text:** primary `#18181b` · secondary `#62636c` · tertiary `#8a8f98` · faint `#a8a8b3` · accent `#4a54eb`.
**Status (fg / bg pairs, muted):** Triage `#b5710c`/`#faf1dd` · Backlog `#6b6f78`/`#f1f1f3` · To Do `#4a54eb`/`#ecedff` · Active `#0e9a5e`/`#e2f5ec` · On Hold `#7c8694`/`#eff1f4` · Done `#3e8e43`/`#ebf4ec` · Cancelled `#b84b5e`/`#faecef` · Retired `#837398`/`#f2eef8`.
**Urgency heat ramp (cool→hot):** none `#a8a8b3` · low `#8a8f98` · med `#d9a21b` · high `#e07b1a` · crit `#e5484d`.
**Ledger:** add (builds) `#18181b` · reduce (eases) `#8a8f98` · rule `#d3d3da`.
**Priority (ascending bars, NOT triangles):** high `#e5484d` · med `#e0930f` · low `#8a8f98`. Encoded by both filled-count (3/2/1) AND ascending height, so it's legible at 12px.
**Energy:** high `#0e9a5e` · med `#d9a21b` · low `#8a8f98` (3 equal bars, distinct from priority's ascending bars).

**Typography:** Space Grotesk (sans/display/numerals) · Space Mono (ledger/dates/coefficients). Scale: 11/12/13/14/15/17/20/24/32/42/56px. Body lives at 13–14px. Weights 400/500/600/700. Tracking: display −0.03em, all-caps labels +0.04em. **Use tabular/monospaced figures wherever numbers align.**

**Radius:** sm 4px · **md 6px (default)** · lg 8px (cards/popovers) · xl 12px (sheets) · pill 999px.
**Spacing:** 4px base grid. Page gutter 24px, pane padding 16px. Planning row ~34px (dense), Engage row ~44px (calm).
**Shadows (restrained — only for things that truly float):** xs/sm barely register; popover + sheet are the only assertive ones; inputs use an inset hairline.

## Iconography
**Lucide** (lucide.dev), 24×24 grid, **2px stroke**, round caps/joins, no fill — loaded from CDN in the reference. On macOS, map to the nearest **SF Symbols** (e.g. `Hexagon`→`hexagon`, `Box`→`shippingbox`/`cube`, `Zap`→`bolt`, `ListTree`→`list.bullet.indent`, `Inbox`→`tray`, `CircleCheck`→`checkmark.circle`, `Info`→`info.circle`, `Workflow`→a lifecycle glyph, `EyeOff`→`eye.slash`, `CalendarClock`→`calendar.badge.clock`). Keep stroke weight consistent. **No emoji anywhere.** The only filled dot in the app is the green sync indicator.

## Content & tone
Quietly confident and declarative (Linear's register). **Sentence case** everywhere except ALL-CAPS micro-labels. Address the user as **you**; the app refers to itself as WhatDo. Numbers are first-class and precise (a score is "24.4", never "high"). Explain engine decisions by naming the reason ("available 3d ago", "blocking Draft API spec"). **No nag, no streaks, no celebration, no emoji.** Notifications are only the reminders the user set (due/planned/defer) — the system never initiates contact.

## Assets
- `design_reference/assets/logomark.svg` — the brand mark (an indigo rounded square holding a 3-row list; the top row is bright + bullet-marked = "the one chosen action," rows beneath dim away). Lockup pairs it with "What**Do**" (Do bold) in Space Grotesk. *(Located in the project's `assets/` — copy in if needed.)*
- Fonts: Space Grotesk + Space Mono (Google Fonts). Bundle them, or substitute SF Pro + SF Mono keeping the mono role intact.

## Files
In `design_handoff_whatdo_macos/`:
- `README.md` — **this file** — a self-sufficient spec (every screen, token, interaction, and the SwiftUI/SF-Symbols translation notes).
- `design_reference/WhatDo-macOS-prototype.html` — **open this** — the full interactive prototype as a single self-contained file (Engage · Planning · Inbox · Review · Inspector · ⌘N capture; all components, tokens, icons, and sample data inlined).
- `design_reference/DESIGN_SYSTEM_README.md` — the full design-system guide (content fundamentals, visual foundations, iconography).
- `design_reference/assets/logomark.svg` — the brand mark.

The per-screen component source (`Sidebar.jsx`, `Engage.jsx`, `Planning.jsx`, `Inbox.jsx`, `Review.jsx`, `Detail.jsx`, `QuickCapture.jsx`), the token CSS, and the compiled component bundle all live in the **main WhatDo Design System project** (`ui_kits/macos/`, `tokens/`, `_ds_bundle.js`) if you want to read the un-inlined originals.
