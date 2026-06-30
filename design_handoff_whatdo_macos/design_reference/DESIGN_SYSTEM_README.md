# WhatDo — Design System

> The design language and component library for **WhatDo**, a cross-platform (macOS + iOS) GTD app that bolts a deterministic, *explainable* urgency engine onto rigorous GTD structure.

WhatDo answers one question — **"what do I do right now?"** — with a single defensible, traceable ranking. Pour arbitrary structure and nuance in at *planning* time; the world collapses to one obvious next action at *engage* time. This design system exists to make that promise legible: dense and powerful where you plan, calm and decisive where you act, and always able to **show its work**.

This is a **greenfield, single-author MVP (v0.5)**. There is no prior product, no existing codebase, and no Figma. The visual direction here was authored from the PRD and a direction interview (light-first · indigo accent · geometric-sans-with-character · soft 6px radius · flat-matte hairline surfaces · ledger-style urgency trace · quietly-confident voice). Treat it as the source of truth until real product code exists to reconcile against.

### Sources
- **PRD** — *WhatDo Product Requirements Document* (v0.5 / MVP baseline), pasted into the originating session. The domain model, status lifecycles, urgency engine, and ten-workflow acceptance checklist all come from it.
- **Codebase / Figma** — none. Nothing to import. References to "Linear-like" and "OmniFocus-like" below are *aesthetic targets*, not assets to copy.
- **Direction interview** — captured in the originating session (see the top of this file for the locked choices).

---

## Content fundamentals

The voice is **quietly confident and declarative** — Linear's register, not a coach's. The product never lectures, never nags, never celebrates. It states what is true and gets out of the way (PRD §5: *"not a methodology teacher, not a prioritization enforcer, not a nag"*).

- **Person.** Address the user as **you** in help/empty states; the system refers to itself as **WhatDo** or simply by doing, rarely as "we." Avoid first-person plural marketing ("we built…").
- **Casing.** **Sentence case everywhere** — buttons, menus, headers, titles. No Title Case. Micro-labels and eyebrows are the one exception: **ALL-CAPS with `--tracking-label`** (e.g. `URGENCY`, `TRIAGE`, `TODAY`).
- **Tone in practice.** Declarative and terse. *"Nothing in the inbox."* not *"You're all caught up! 🎉"*. *"3 actions blocked by Draft API spec."* not *"Looks like some tasks are waiting!"*.
- **Numbers are first-class.** Urgency, coefficients, counts, dates — show them precisely, in mono, tabular. Never round away the trace. A score is *"24.4"*, not *"high."*
- **Explain, never impose.** Where the engine makes a decision (rank, hide, boost), copy names the *reason*: *"available 3d ago,"* *"blocking Draft API spec,"* *"inherited from Health (+3.0)."* The breakdown is the trust mechanism (PRD Assumption 8).
- **Error / reconcile copy is honest and non-blocking.** *"Couldn't set parent — another device's change would have created a cycle; your change was undone."* Never silent, never alarmist.
- **No emoji.** Not in product copy, not in this system. The brand expresses warmth through precision, not decoration. (Unicode is used only for true typographic glyphs: `·` separators, `×` in equations, `−`/`+` in the ledger, `⌘` `⏎` in shortcuts.)
- **Notifications are reminders the user asked for.** Copy reflects this: it references the date *you set*, never invents urgency. No "come back," no streaks.

**Vocabulary** (use these exact terms): Triage (the inbox state), clarify (assign a parent), engage (act), area / project / action, defer / planned / due, coefficient (never "weight" in UI), blocks / relates-to, review, preset.

---

## Visual foundations

The aesthetic is **flat, matte, and hairline-ruled** — Linear's structural calm rendered light-first. Borders do the heavy lifting; shadows are reserved for things that genuinely float. Color is mostly absent so that the *one* signature hue (indigo) and the urgency heat ramp mean something when they appear.

### Color
- **Light-first.** Canvas is a faintly cool near-white (`--bg-app` = `#fafafb`); cards sit on pure `--surface` white, separated by **hairline borders** (`--border-hairline` = `#e4e4e8`), not shadows. Dark mode is planned but unbuilt.
- **Near-grayscale by default.** A warm-cool zinc ramp (`--zinc-50…950`) carries 95% of the UI. Text is a true near-black `--text-primary` (`#18181b`) down through three quieter grays.
- **One accent: indigo `#5b6bff`** (`--accent`). Used *sparingly* — focus rings, the primary action, the chosen/top item, selection. Hover darkens (`--accent-hover` `#4a54eb`), press darkens again (`--accent-active`). Never gradient it.
- **Status colors are muted pairs** (`--{status}-fg` + `--{status}-bg`) tuned to sit quietly in dense lists: Triage = warm amber, To Do = indigo, Active = emerald, On Hold = slate, Done = green, Cancelled = rose, Retired = violet. Low saturation by design.
- **Urgency owns saturation.** The one place color runs hot: a cool→hot heat ramp `--urgency-low` (gray) → `--urgency-med` (amber) → `--urgency-high` (orange) → `--urgency-crit` (red `#e5484d`). This is the engine's temperature; nothing else competes with it.
- **Ledger / trace.** One axis — hotter = more urgent. Trace lines stay neutral (`--ledger-add` strong ink builds urgency, `--ledger-reduce` quiet gray eases off); only the **total** takes a heat color, so green/red are never pinned to "good/bad" against the heat scale.

### Typography — the "Space" superfamily
- **Space Grotesk** — geometric sans *with character* (the distinctive `a`, `G`, and numerals). One family for everything sans: display, UI, and big urgency numerals. Weights 400/500/600/700.
- **Space Mono** — the ledger / trace / date / coefficient face. Tabular, precise, faintly ledger-like slab terminals. Anywhere numbers must align in a column, or the engine shows its work, it's mono.
- **Dense scale.** Body lives at **13–14px** (`--text-sm` / `--text-base`) for the planning tool; the type scale runs 11px → 56px. Display sizes get negative tracking (`--tracking-display` −0.03em); all-caps micro-labels get positive (`--tracking-label` +0.04em).
- ⚠️ **Fonts load from Google Fonts CDN** (`tokens/fonts.css`), not self-hosted binaries — so the compiler reports **0 fonts**. This is functional in-browser but means there are no `.woff2` files to ship to a consumer who needs offline/self-hosting. **See Caveats.**

### Shape, surface & elevation
- **Soft 6px radius** is the default (`--radius-md`) — buttons, inputs, pills. Cards/popovers 8px, sheets 12px, full pills 999px. Sharp enough to feel precise, soft enough to feel modern.
- **Borders carry structure.** A 3-tier border ramp (`--border-hairline` → `--border` → `--border-strong`) defines almost every edge. Cards are *white surface + 1px hairline*, not floating shadows.
- **Shadows are restrained and only for float.** `--shadow-xs/sm` barely register; `--shadow-popover` and `--shadow-sheet` are the only assertive ones, reserved for true overlays. Inputs may use `--shadow-inset` for a pressed hairline.

### Motion
- **Quick, confident, no bounce** — Linear-grade restraint. Durations 80–420ms; default 180ms. Easings favor a decisive `--ease-out` `cubic-bezier(0.16,1,0.3,1)`. Hover/press are near-instant; popovers and list reorders use the base/standard curves. Honors `prefers-reduced-motion` (durations collapse to 0).
- **Hover** = subtle surface fill (`--surface-hover`) or accent darken; **press** = a further darken (no scale/shrink on dense controls — precision over playfulness). Focus is a 3px indigo ring (`--ring-accent`), never a removed outline.

### Layout & density
- **Two registers, one system.** *Planning* is dense (34px rows, `--row-height`, outline/tree, tight gutters) — built to hold deep structure. *Engage* is calmer (44px rows, `--row-height-lg`, generous, decisive) — built to be acted on. Same tokens, different rhythm.
- **4px spacing grid** (`--space-*`), 24px page gutter, 16px pane padding. Semantic rhythm tokens (`--row-height`, `--gutter`, `--pane-pad`) keep panes consistent.

---

## Iconography

- **Lucide** (lucide.dev) is the icon system — 24×24 grid, **2px stroke**, round caps/joins, no fill. It matches the geometric-but-warm feel of Space Grotesk and stays legible at the 16px dense-UI default. Loaded from CDN; the macOS UI kit wraps each glyph in a pure-React `<Icon>` (see `ui_kits/macos/lib.jsx`) so icons survive re-renders.
- **Stroke, not fill.** Icons are line icons throughout. The one filled exception is *state dots* (status/urgency) — small solid circles, drawn as CSS/SVG, that read as indicators rather than icons.
- **No emoji, ever.** Status and energy are communicated with color + label + a dot, not emoji.
- **Typographic glyphs** stand in for some "icons": `⌘ ⏎ ⌥` in keyboard hints (`<Kbd>`), `·` as a separator, `× + −` in the ledger math.
- **Brand mark** — `assets/logomark.svg`: an indigo rounded square holding a three-row list where the **top row is bright and bullet-marked** (the one chosen action) and the rows beneath dim away. It *is* the product thesis in 32px. Lockup pairs it with "What**Do**" (Do in bold) in Space Grotesk.

---

## Index / manifest

**Root**
- `styles.css` — the single entry point consumers link. `@import` manifest only.
- `readme.md` — this file.
- `SKILL.md` — Agent-Skills-compatible front matter for use in Claude Code.
- `_ds_bundle.js`, `_ds_manifest.json`, `_adherence.oxlintrc.json` — **generated**, do not edit.

**`tokens/`** — CSS custom properties, one file per concern, all reachable from `styles.css`:
`fonts.css` · `colors.css` · `status.css` (status/urgency/ledger/priority/energy) · `typography.css` · `spacing.css` · `radius.css` · `shadow.css` · `motion.css` · `base.css` (resets).

**`components/`** — reusable React primitives (namespace `window.WhatDoDesignSystem_71f91d`). Each has `.jsx` + `.d.ts` + `.prompt.md`, one `@dsCard` per directory:
- `forms/` — Button · IconButton · Input · Select · Checkbox · SegmentedControl
- `data/` — StatusPill · Tag · PriorityFlag · EnergyMeter · UrgencyScore · Badge
- `navigation/` — Tabs · SidebarItem
- `feedback/` — Banner · Tooltip
- `ledger/` — **UrgencyLedger** ← the signature component; the engine showing its work.

**`guidelines/`** — foundation specimen cards (Design System tab): brand logo, color (accent / neutrals / status / urgency), type (display / body / mono-ledger), spacing, radius, elevation, priority+energy fields.

**`ui_kits/macos/`** — high-fidelity, **interactive** recreation of the WhatDo macOS app; open `index.html` (⌘N to capture, click any row for the breakdown). Screens: `Sidebar` · `Engage` (3 directions — **Ledger / Focus / Ranked**, switchable in the header) · `Planning` (outline tree, shows deferred/blocked/on-hold muted with the reason) · `Inbox` (triage + clarify bar) · `Review` (flat checklist + badge, no-nag) · `Detail` (the full **UrgencyLedger**) · `QuickCapture` (the ⌘N sheet). Wired by `app.jsx`; shared `lib.jsx` (Icon, Kbd) + `data.js` (sample domain data).

**`assets/`** — `logomark.svg` (brand mark).

---

## Caveats & open items
- **Fonts are CDN-linked, not self-hosted** → compiler reports 0 fonts; no offline binaries. If you need self-hosting, drop `.woff2` into `tokens/fonts/` and swap the `@import` in `tokens/fonts.css` for `@font-face` rules.
- **No iOS UI kit yet** (PRD scope includes iOS); macOS is built first.
- **Light mode only.** Dark tokens are planned but unbuilt.
