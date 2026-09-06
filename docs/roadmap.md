# WhatDo roadmap

This is the authoritative backlog for the TypeScript/PWA product. Completed implementation is
summarized in [project readiness](../PROJECT-READINESS.md); architecture constraints live in
[architecture](architecture.md).

## P0 — Keep the Linux gate green

- [x] Make TypeScript formatting, types, lint, unit tests, and production build required on Ubuntu.
- [x] Run retained Swift backend tests on Ubuntu.
- [x] Run Postgres fold parity, live TypeScript↔Swift protocol compatibility, and six Playwright
      workflows against a production preview on Ubuntu.
- [ ] Confirm the new workflow on GitHub Actions after this migration reaches the remote repository.

**Exit:** the remote default branch has a green run of both CI jobs.

## P1 — Choose and harden the deployment model

- [ ] Decide between private single-user hosting and a publicly reachable account-scoped service.
- [ ] For either choice, document backup, restore, upgrade, and rollback procedures and test them
      with representative data.
- [ ] Configure HTTPS and the production same-origin `/api` proxy.
- [ ] If public: enforce authenticated ownership at the mutation log, cursor, and projection
      boundaries; add cross-account isolation tests.
- [ ] If private: add the minimum authenticated gateway and bind the backend away from public
      interfaces.

**Exit:** a staged deployment survives backup/restore and rejects unauthorized reads and writes.

## P2 — Target-device PWA acceptance

- [ ] Test install, launch, offline reload, update waiting/activation, and retained drafts on each
      supported desktop and mobile browser.
- [ ] Test Web Share Target registration and title/text/URL capture on real Android and supported
      desktop browsers; document the iOS share path that the chosen browsers actually support.
- [ ] Test storage persistence/eviction behavior and provide clear recovery guidance around export
      and unsynced changes.
- [ ] Decide whether browser capture is sufficient. Add a platform shell only for a demonstrated,
      release-blocking capability gap.

**Exit:** supported browser/OS combinations and their known limitations are documented and pass a
repeatable device checklist.

## P3 — Accessibility and interaction acceptance

- [ ] Complete keyboard-only navigation and visible-focus coverage for every workflow.
- [ ] Audit semantic names, announcements, modal focus, and dynamic updates with target screen
      readers.
- [ ] Verify contrast, 200% zoom, reduced motion, touch targets, and narrow layouts.
- [ ] Add only focused regressions for defects found during the audit.

**Exit:** core workflows pass keyboard, screen-reader, zoom, and contrast checks.

## P4 — Decide reminder reliability

- [ ] Confirm whether best-effort open-app reminders satisfy the personal MVP.
- [ ] If reliable closed-app delivery is required, choose web push/scheduled infrastructure or a
      justified platform integration; define timezone, permission, deduplication, and offline rules
      before implementation.
- [ ] Verify due, planned, and defer toggles on target devices.

**Exit:** reminder guarantees are explicit and tested; the UI does not imply stronger delivery
than the implementation provides.

## P5 — Scale and durability thresholds

- [ ] Define representative mutation-log size, client count, startup budget, and sync latency.
- [ ] Run long-log replay, concurrent-tab/client, rejection, interrupted-sync, and quota/error soak
      checks.
- [ ] Keep the atomic snapshot design unless measurements demonstrate a need for indexed tables or
      compaction.

**Exit:** the accepted personal dataset stays within measured startup/sync budgets without lost or
silently dropped mutations.

## P6 — Product acceptance

- [ ] Walk the ten PRD workflows end to end with real data.
- [ ] Tune urgency coefficients against daily use while keeping each score explainable.
- [ ] Complete 30 consecutive days without opening OmniFocus; reset the count after a workflow
      failure that forces a return.

**Exit:** all ten workflows pass and the 30-day daily-driver criterion is complete.

## Later, only with evidence

- Named statuses, goals, custom fields, recurring actions, and review inheritance remain deferred
  product scope.
- A TypeScript backend is optional, not a migration phase. Reconsider only for a measured benefit.
- Electron/native shells remain out of scope unless browser capability testing finds a concrete
  blocker that cannot be solved by the PWA/platform.
