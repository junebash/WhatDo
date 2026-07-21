// DesignSystem
//
// The macOS-app design tokens and shared UI primitives translated from the
// design handoff (`design_handoff_whatdo_macos/`, DO-97/DO-98): color, type,
// spacing, radius, and the Lucide→SF Symbols icon mapping, plus the small
// component set (``StatusPill``, ``PriorityFlag``, ``EnergyMeter``,
// ``UrgencyScore``) built against them.
//
// Paid once, reused by every later UI phase (P10 UrgencyLedger + Inspector,
// P12 Engage, P13 Planning): every value here traces back to a specific line
// in `design_handoff_whatdo_macos/README.md` or
// `design_reference/WhatDo-macOS-prototype.html`'s inlined `:root` CSS custom
// properties, so a reviewer can check any token against the handoff by eye.
//
// One deliberate deviation from the handoff, called out per-file where it
// matters: **the handoff is light-mode only** ("Dark tokens are planned but
// unbuilt" — DESIGN_SYSTEM_README.md). DO-97 requires both appearances, so the
// dark palette here is this module's own derivation, not a handoff value —
// flagged for June's design review, same as DO-99's preset-editor gap. See
// `DesignColor.swift`'s header comment for the derivation rule.
//
// This module knows about ``SharedModels`` (``Priority``,
// ``ActionStatusCategory``, ``ProjectStatusCategory``, ``AreaStatusCategory``)
// so the domain→presentation mapping for ``StatusStyle`` lives in exactly one
// place, rather than scattered across every feature that wants a status pill.
// It otherwise stays a leaf module: no ``DatabaseClient``, no ``SyncEngine``,
// no feature-module knowledge, so it can be adopted by Engage, Planning, and
// the Inspector alike without pulling in unrelated dependencies.
