---
id: FU-04
title: "SyncRejectionReason: degrade unknown wire reasons to .other"
priority: high
status: done
source: P5 code review
created: 2026-07-02
resolved: 9d63dc8
resolved-date: 2026-07-05
tags: [sync, wire-compat, api, codable]
---

# FU-04 · SyncRejectionReason: degrade unknown wire reasons to `.other`

## Problem

The enum's doc promises unknown future reasons "round-trip through `other(_:)`",
but it uses **synthesized** `Codable`, which throws `DecodingError` on an
unknown case key instead of falling back. P5 added `.missingParent`, exercising
the gap.

- `Sources/SharedAPI/SyncError.swift:43`

## Failure scenario

A pre-P5 client pulls a response whose reason is `.missingParent` from a newer
server → the whole response fails to decode rather than degrading to `.other`.
Bites on any client/server version skew.

## Done when

A custom `Codable` maps unknown reasons to `.other(<detail>)` (matching the
documented tagged-string wire form), with a test decoding a synthetic unknown
case; existing `rejectionReasonRoundTrip` still green.
