import { describe, expect, it } from "vitest";
import fixture from "../fixtures/action-slice-v1.json";
import {
  configID,
  create,
  defaultView,
  entityKey,
  fold,
  mutation,
  mutationSchema,
  nextReview,
  pullSchema,
  reference,
  reviewCadenceChanges,
  setFields,
  todayView,
  uuid,
  viewSchema,
  type Entity,
  type Mutation,
  type WireCase,
} from "../src/workspace";
import {
  conversionMutations,
  deleteMutations,
  evaluate,
  exclusion,
  matches,
  nodes,
  notificationEvents,
  resolveMutations,
  score,
  urgency,
  validateBatch,
} from "../src/behavior";

const author = uuid();
const now = new Date("2026-09-06T12:00:00.000Z");
function ordered(ms: Mutation[]) {
  return ms.map((m, i) => ({ ...m, sequence: i + 1 }));
}
function setup() {
  const area = create(author, "area", { title: "Life", status: "active" });
  const project = create(author, "project", {
    title: "Launch",
    status: "active",
    parent: reference("area", area.entityID),
  });
  const action = create(author, "action", {
    title: "Ship",
    status: "toDo",
    priority: "high",
    parent: reference("project", project.entityID),
    createdAt: now.toISOString(),
  });
  const log = ordered([area, project, action]);
  const world = fold(log);
  const e = (m: Mutation) =>
    world.entities[entityKey(m.entityKind, m.entityID)];
  return { log, world, area: e(area), project: e(project), action: e(action) };
}
describe("Swift protocol and local invariants", () => {
  it("preserves plain text notes through edits, conversion and clearing", () => {
    const { log, action, project, area } = setup();
    const notes = "  First line\n<script>plain text</script> 📝\n";
    for (const entity of [action, project, area]) {
      expect(entity.notes).toBeUndefined();
      expect(() => setFields(author, entity, { notes: 42 })).toThrow();
      const edited = ordered([...log, setFields(author, entity, { notes })]);
      const key = entityKey(entity.kind, entity.id);
      const saved = fold(JSON.parse(JSON.stringify(edited))).entities[key];
      expect(saved.notes).toBe(notes);
      if (entity.kind !== "area") {
        const converted = fold(
          ordered([...edited, ...conversionMutations(author, saved)]),
        );
        expect(
          converted.entities[
            entityKey(
              entity.kind === "action" ? "project" : "action",
              entity.id,
            )
          ].notes,
        ).toBe(notes);
      }
      expect(
        fold(ordered([...edited, setFields(author, saved, { notes: null })]))
          .entities[key].notes,
      ).toBeNull();
    }
  });
  it("replays the retained Swift fixture through the full client fold", () => {
    const pull = pullSchema.parse(fixture.pullResponse);
    const w = fold(pull.mutations);
    const actions = nodes(w, "action").map(({ kind, ...e }) => e);
    expect(actions.map((e) => e.title)).toEqual(
      fixture.expected.liveActions.map((e) => e.title),
    );
    expect(w.tombstones).toEqual(
      fixture.expected.tombstonedActionIDs.map((id) => entityKey("action", id)),
    );
  });
  it("normalizes Foundation UUIDs, validates IDs, rejects wrong field kind and duplicate writes", () => {
    const { action } = setup();
    const m = setFields(author, action, { title: "Changed" });
    expect(mutationSchema.parse({ ...m, id: m.id.toLowerCase() }).id).toBe(
      m.id,
    );
    expect(() =>
      mutationSchema.parse({ ...m, entityKind: "project" }),
    ).toThrow();
    expect(() =>
      mutationSchema.parse({
        ...m,
        operation: {
          setFields: { _0: [{ title: { _0: "a" } }, { title: { _0: "b" } }] },
        },
      }),
    ).toThrow();
    expect(() =>
      mutationSchema.parse({
        ...m,
        operation: {
          createAction: { _0: { ...action, kind: undefined, id: uuid() } },
        },
      }),
    ).toThrow();
  });
  it("rejects unordered pulls and preserves future preset conditions", () => {
    const { log } = setup();
    expect(() =>
      pullSchema.parse({
        mutations: [log[1], log[0]],
        cursor: { lastSequence: 3 },
      }),
    ).toThrow();
    const view = viewSchema.parse({
      ...defaultView,
      filter: { match: "all", conditions: [{ future: 42 }] },
    });
    expect(JSON.stringify(view.filter.conditions)).toBe('[{"future":42}]');
  });
  it("server order beats timestamp; optimistic writes replay last; deletion is permanent", () => {
    const { log, action } = setup();
    const first = setFields(author, action, { title: "server" });
    const pending = setFields(author, action, { title: "local" });
    const deleted = mutation(author, "action", action.id, { delete: {} });
    const w = fold([...log, { ...first, sequence: 4 }, pending]);
    expect(nodes(w, "action")[0].title).toBe("local");
    expect(
      nodes(fold([...log, { ...deleted, sequence: 4 }, pending]), "action"),
    ).toHaveLength(0);
  });
  it("requires a container for actionable work but not capture or terminal work", () => {
    const captured = create(author, "action", {
      title: "Thought",
      status: "triage",
      priority: "none",
    });
    const log = ordered([captured]);
    const e = nodes(fold(log), "action")[0];
    expect(() =>
      validateBatch(log, [setFields(author, e, { status: "toDo" })]),
    ).toThrow(/Choose/);
    expect(() =>
      validateBatch(log, [setFields(author, e, { status: "done" })]),
    ).not.toThrow();
  });
  it("rejects containment and transitive blocking cycles", () => {
    const { log, world, area, project, action } = setup();
    expect(() =>
      validateBatch(log, [setFields(author, area, { parent: area.id })]),
    ).toThrow(/itself/);
    expect(() =>
      validateBatch(log, [
        create(author, "blocksLink", {
          from: reference("action", action.id),
          to: reference("project", project.id),
        }),
      ]),
    ).toThrow(/cycle/);
    expect(() =>
      validateBatch(log, [
        setFields(author, action, { parent: reference("area", uuid()) }),
      ]),
    ).toThrow(/container/);
    expect(nodes(world)).toHaveLength(3);
  });
  it("requires resolved descendants and generates deepest-first resolution regardless of creation order", () => {
    const { log, world, project } = setup();
    expect(() =>
      validateBatch(log, [setFields(author, project, { status: "done" })]),
    ).toThrow(/descendants/);
    const batch = resolveMutations(author, project, world);
    expect(batch.at(-1)?.entityID).toBe(project.id);
    const stamped = batch.map((m, i) => ({
      ...m,
      timestamp: new Date(+now + i).toISOString(),
    }));
    expect(() => validateBatch(log, stamped)).not.toThrow();
  });
  it("cleans tag memberships and energy references without deleting actions", () => {
    const { log, action } = setup();
    const tag = create(author, "tag", { name: "Home", coefficient: 2 });
    const energy = create(author, "energyOption", {
      name: "Focus",
      sortIndex: 0,
    });
    const full = ordered([
      ...log,
      tag,
      energy,
      create(author, "tagMembership", {
        tagID: tag.entityID,
        actionID: action.id,
      }),
      setFields(author, action, { energy: energy.entityID }),
    ]);
    let w = fold(full);
    const batch = deleteMutations(
      author,
      w.entities[entityKey("tag", tag.entityID)],
      w,
    );
    w = fold(ordered([...full, ...batch]));
    expect(nodes(w, "tagMembership")).toHaveLength(0);
    expect(nodes(w, "action")).toHaveLength(1);
    const clean = deleteMutations(
      author,
      w.entities[entityKey("energyOption", energy.entityID)],
      w,
    );
    w = fold(ordered([...full, ...batch, ...clean]));
    expect(nodes(w, "action")[0].energy).toBeNull();
  });
  it("converts at the same UUID with native field/status mappings and prevents orphan conversion", () => {
    const { log, action, project } = setup();
    const batch = conversionMutations(author, action);
    const converted = fold(ordered([...log, ...batch])).entities[
      entityKey("project", action.id)
    ];
    expect(converted.status).toBe("active");
    expect(converted.priority).toBeUndefined();
    expect(() =>
      validateBatch(log, conversionMutations(author, project)),
    ).toThrow(/child/);
    const top = create(author, "project", { title: "Top", status: "done" });
    const w = fold(
      ordered([
        top,
        mutation(author, "project", top.entityID, { convertToAction: {} }),
      ]),
    );
    expect(nodes(w, "action")[0].status).toBe("triage");
  });
  it("retains native typed relationships and memberships across conversion and back", () => {
    const { log, action, project } = setup();
    const tag = create(author, "tag", { name: "Keep", coefficient: 0 });
    const membership = create(author, "tagMembership", {
      actionID: action.id,
      tagID: tag.entityID,
    });
    const link = create(author, "relatesToLink", {
      from: reference("action", action.id),
      to: reference("project", project.id),
    });
    const original = ordered([...log, tag, membership, link]);
    const before = fold(original);
    const batch = conversionMutations(author, action);
    expect(batch).toHaveLength(1);
    validateBatch(original, batch);
    const forward = ordered([...original, ...batch]);
    const converted = fold(forward);
    const back = conversionMutations(
      author,
      converted.entities[entityKey("project", action.id)],
    );
    validateBatch(forward, back);
    const restored = fold(ordered([...forward, ...back]));
    for (const m of [membership, link]) {
      const key = entityKey(m.entityKind, m.entityID);
      expect(converted.entities[key]).toEqual(before.entities[key]);
      expect(restored.entities[key]).toEqual(before.entities[key]);
      expect(restored.tombstones).not.toContain(key);
    }
    expect(restored.entities[entityKey("action", action.id)]).toBeDefined();
  });
});
describe("urgency, availability, views, and reviews", () => {
  it("uses all eight terms and nullable coefficient reset", () => {
    const { log, world, action } = setup();
    expect(urgency(action, world, now)).toHaveLength(8);
    expect(score(action, world, now)).toBe(6);
    const override = mutation(author, "coefficientConfig", configID, {
      setFields: { _0: [{ coefficient: { _0: "high", _1: 20 } }] },
    });
    const reset = mutation(author, "coefficientConfig", configID, {
      setFields: { _0: [{ coefficient: { _0: "high" } }] },
    });
    expect(score(action, fold(ordered([...log, override])), now)).toBe(20);
    expect(score(action, fold(ordered([...log, override, reset])), now)).toBe(
      6,
    );
  });
  it("planned UTC days are silent, flat today, and capped in the past; due growth is uncapped", () => {
    const { action, world } = setup();
    const term = (patch: Partial<Entity>, name: string) =>
      urgency({ ...action, ...patch }, world, now).find((t) => t.name === name)!
        .value;
    expect(term({ plannedDate: "2026-09-07T00:00:00.000Z" }, "Planned")).toBe(
      0,
    );
    expect(term({ plannedDate: "2026-09-06T23:59:00.000Z" }, "Planned")).toBe(
      3,
    );
    expect(term({ plannedDate: "2020-01-01T00:00:00.000Z" }, "Planned")).toBe(
      10,
    );
    expect(
      term({ dueDate: "2020-01-01T00:00:00.000Z" }, "Due"),
    ).toBeGreaterThan(100);
    expect(term({ deferDate: "2027-01-01T00:00:00.000Z" }, "Age")).toBe(0);
  });
  it("gates all ancestor areas/projects, defer equality, and incoming blocks", () => {
    const { log, world, area, project, action } = setup();
    expect(exclusion(action, world, now)).toBeNull();
    expect(
      exclusion({ ...action, deferDate: now.toISOString() }, world, now),
    ).toBeNull();
    const paused = fold(
      ordered([...log, setFields(author, area, { status: "onHold" })]),
    );
    expect(exclusion(action, paused, now)).toMatch(/onHold/);
    const deferred = fold(
      ordered([
        ...log,
        setFields(author, project, { deferDate: "2027-01-01T00:00:00.000Z" }),
      ]),
    );
    expect(exclusion(action, deferred, now)).toMatch(/deferred/);
    const blocker = create(author, "action", {
      title: "Blocker",
      status: "triage",
      priority: "none",
    });
    const withBlock = ordered([
      ...log,
      blocker,
      create(author, "blocksLink", {
        from: reference("action", blocker.entityID),
        to: reference("project", project.id),
      }),
    ]);
    const blocked = fold(withBlock);
    expect(exclusion(action, blocked, now)).toMatch(/Blocker/);
    const done = setFields(
      author,
      nodes(blocked, "action").find((n) => n.id === blocker.entityID)!,
      { status: "done" },
    );
    expect(
      exclusion(action, fold(ordered([...withBlock, done])), now),
    ).toBeNull();
  });
  it("max-combines inherited coefficients, sums tags and boosts blockers not blocked work", () => {
    const { log, area, project, action } = setup();
    const t1 = create(author, "tag", { name: "One", coefficient: 2 });
    const t2 = create(author, "tag", { name: "Two", coefficient: 3 });
    const other = create(author, "action", {
      title: "Other",
      status: "triage",
      priority: "none",
    });
    const w = fold(
      ordered([
        ...log,
        setFields(author, area, { urgencyCoefficient: 4 }),
        setFields(author, project, { urgencyCoefficient: 2 }),
        t1,
        t2,
        other,
        create(author, "tagMembership", {
          actionID: action.id,
          tagID: t1.entityID,
        }),
        create(author, "tagMembership", {
          actionID: action.id,
          tagID: t2.entityID,
        }),
        create(author, "blocksLink", {
          from: reference("action", action.id),
          to: reference("action", other.entityID),
        }),
      ]),
    );
    const terms = urgency(action, w, now);
    expect(terms.find((t) => t.name === "Inheritance")?.value).toBe(4);
    expect(terms.find((t) => t.name === "Tags")?.value).toBe(5);
    expect(terms.find((t) => t.name === "Blocking")?.value).toBe(5);
  });
  it("ranks before OR filtering, limits before grouping, includes triage by explicit view flag", () => {
    const { world } = setup();
    expect(evaluate(todayView, world, now).count).toBe(1);
    const none = {
      ...defaultView,
      filter: { match: "any" as const, conditions: [] },
    };
    expect(evaluate(none, world, now).count).toBe(0);
    expect(
      evaluate({ ...defaultView, limit: { top: { _0: 0 } } }, world, now)
        .matched,
    ).toBe(1);
    expect(
      evaluate({ ...defaultView, limit: { top: { _0: 0 } } }, world, now).count,
    ).toBe(0);
  });
  it("evaluates every condition family and safely preserves unknown/malformed conditions", () => {
    const { action, world, area } = setup();
    const a = {
      ...action,
      timeAvailable: 1800,
      plannedDate: now.toISOString(),
    };
    const cases: WireCase[] = [
      { status: { _0: { op: "anyOf", values: ["toDo"] } } },
      { priority: { _0: { op: "noneOf", values: ["low"] } } },
      { area: { _0: { op: "anyOf", values: [area.id] } } },
      { energy: { _0: { op: "noneOf", values: [] } } },
      { tag: { _0: { op: "noneOf", values: [] } } },
      { availability: { _0: "available" } },
      { timeAvailable: { _0: { between: { _0: 600, _1: 1800 } } } },
      { planned: { _0: { isOnOrBefore: { _0: { today: {} } } } } },
      { due: { _0: { isNotSet: {} } } },
      { deferred: { _0: { isNotSet: {} } } },
      { topUrgency: { count: 1 } },
    ];
    for (const c of cases) expect(matches(c, a, world, now, [a])).toBe(true);
    expect(matches({ priority: { _0: "bad" } }, a, world, now, [a])).toBeNull();
    expect(
      evaluate(
        {
          ...defaultView,
          filter: { match: "all", conditions: [{ future: {} }] },
        },
        world,
        now,
      ).count,
    ).toBe(1);
  });
  it("advances reviews from completion time, clamps month ends and clears one-offs", () => {
    expect(nextReview(null, now)).toBeNull();
    expect(nextReview("weekly", now)).toBe("2026-09-13T12:00:00.000Z");
    expect(nextReview("monthly", new Date("2026-01-31T12:00:00.000Z"))).toBe(
      "2026-02-28T12:00:00.000Z",
    );
    expect(nextReview("yearly", new Date("2024-02-29T12:00:00.000Z"))).toBe(
      "2025-02-28T12:00:00.000Z",
    );
  });
  it("setting a cadence seeds the first review immediately, clearing it clears the date", () => {
    const { area } = setup();
    expect(reviewCadenceChanges(area, "weekly", now).reviewDate).toBe(
      now.toISOString(),
    );
    expect(
      reviewCadenceChanges(
        { ...area, reviewDate: now.toISOString() },
        null,
        now,
      ).reviewDate,
    ).toBeNull();
  });
  it("reminders use local 9am, independent toggles, no stale replay and no terminal actions", () => {
    const { log, action } = setup();
    const day = new Date(2026, 8, 6, 23, 30);
    const since = new Date(2026, 8, 6, 8, 59);
    const at = new Date(2026, 8, 6, 9, 0);
    const w = fold(
      ordered([
        ...log,
        setFields(author, action, {
          dueDate: day.toISOString(),
          plannedDate: day.toISOString(),
          deferDate: day.toISOString(),
        }),
      ]),
    );
    expect(
      notificationEvents(
        w,
        { dueDate: true, plannedDate: false, deferDate: true },
        since,
        at,
      ).map((n) => n.body),
    ).toEqual(["Due today", "Defer date reached"]);
    expect(notificationEvents(w, { dueDate: true }, at, day)).toEqual([]);
    expect(matches({ constructor: {} }, action, w, now, [])).toBeNull();
  });
  it("uses DST-aware local 9am with a delivery ID stable across timezone changes", () => {
    const originalTimezone = process.env.TZ;
    try {
      process.env.TZ = "America/Los_Angeles";
      const { log, action } = setup();
      const stored = new Date(2026, 2, 8, 12).toISOString();
      const w = fold(
        ordered([...log, setFields(author, action, { dueDate: stored })]),
      );
      const before = new Date(2026, 2, 8, 8, 59);
      const localNine = new Date(2026, 2, 8, 9);
      expect(localNine.toISOString()).toBe("2026-03-08T16:00:00.000Z");
      const pacific = notificationEvents(
        w,
        { dueDate: true },
        before,
        localNine,
      );
      expect(pacific).toHaveLength(1);

      process.env.TZ = "America/New_York";
      const eastern = notificationEvents(
        w,
        { dueDate: true },
        new Date(2026, 2, 8, 8, 59),
        new Date(2026, 2, 8, 9),
      );
      expect(eastern[0].id).toBe(pacific[0].id);
      expect(pacific[0].id).toContain(stored);
    } finally {
      process.env.TZ = originalTimezone;
    }
  });
});
