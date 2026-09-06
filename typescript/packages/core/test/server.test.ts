import { expect, it } from "vitest";
import {
  create,
  defaultView,
  entityKey,
  fold,
  mutation,
  pullSchema,
  pushSchema,
  reference,
  setFields,
  uuid,
  type Mutation,
} from "../src/workspace";
import { nodes } from "../src/behavior";

const server = process.env.WHATDO_INTEGRATION_SERVER;
it.skipIf(!server)(
  "round-trips all entity kinds and field families through live Swift/Postgres, including idempotency and rejection",
  async () => {
    const author = uuid();
    const post = async (path: string, data: unknown) => {
      const res = await fetch(`${server}/sync/${path}`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(data),
      });
      expect(res.ok, await res.clone().text()).toBe(true);
      return res.json();
    };
    const initial = pullSchema.parse(await post("pull", { cursor: {} }));
    const area = create(author, "area", {
      title: "Wire test area",
      status: "active",
      reviewChecklist: ["Look"],
      reviewFrequency: "monthly",
      reviewDate: "2026-09-01T00:00:00.000Z",
    });
    const project = create(author, "project", {
      title: "Wire test project",
      status: "active",
      parent: reference("area", area.entityID),
      urgencyCoefficient: 3,
    });
    const energy = create(author, "energyOption", {
      name: "Wire test energy",
      sortIndex: 99,
    });
    const action = create(author, "action", {
      title: "Wire test action",
      status: "toDo",
      priority: "medium",
      parent: reference("project", project.entityID),
      energy: energy.entityID,
      timeAvailable: 1800,
    });
    const other = create(author, "action", {
      title: "Wire test other",
      status: "triage",
      priority: "none",
    });
    const tag = create(author, "tag", {
      name: "Wire test tag",
      coefficient: 1.5,
    });
    const membership = create(author, "tagMembership", {
      actionID: action.entityID,
      tagID: tag.entityID,
    });
    const blocks = create(author, "blocksLink", {
      from: reference("action", action.entityID),
      to: reference("action", other.entityID),
    });
    const related = create(author, "relatesToLink", {
      from: reference("area", area.entityID),
      to: reference("project", project.entityID),
    });
    const preset = create(author, "preset", {
      name: "Wire test preset",
      view: defaultView,
      sortIndex: 99,
      isSeeded: false,
    });
    const creates = [
      area,
      project,
      energy,
      action,
      other,
      tag,
      membership,
      blocks,
      related,
      preset,
    ];
    const send = async (ms: Mutation[]) => {
      const ack = pushSchema.parse(await post("push", { mutations: ms }));
      expect(ack.rejected).toEqual([]);
      expect(new Set(ack.accepted)).toEqual(new Set(ms.map((m) => m.id)));
      return ack;
    };
    const first = await send(creates);
    const duplicate = await send(creates);
    expect(duplicate.cursor).toEqual(first.cursor);
    const state = fold(creates.map((m, i) => ({ ...m, sequence: i + 1 })));
    const e = (m: Mutation) =>
      state.entities[entityKey(m.entityKind, m.entityID)];
    const changes = [
      setFields(author, e(area), {
        title: "Edited area",
        urgencyCoefficient: 2,
        reviewChecklist: ["One", "Two"],
        reviewFrequency: "weekly",
        reviewDate: null,
      }),
      setFields(author, e(project), {
        title: "Edited project",
        dueDate: "2026-09-07T00:00:00.000Z",
        deferDate: null,
        plannedDate: null,
        reviewChecklist: [],
        reviewFrequency: null,
        reviewDate: null,
      }),
      setFields(author, e(action), {
        title: "Edited action",
        priority: "high",
        energy: null,
        timeAvailable: null,
        dueDate: null,
        deferDate: null,
        plannedDate: null,
      }),
      setFields(author, e(tag), { name: "Edited tag", coefficient: 0 }),
      setFields(author, e(energy), { name: "Edited energy", sortIndex: 1 }),
      setFields(author, e(preset), {
        name: "Edited preset",
        view: { ...defaultView, grouping: "priority" },
        sortIndex: 2,
      }),
    ];
    await send(changes);
    const rejection = pushSchema.parse(
      await post("push", {
        mutations: [setFields(author, e(other), { status: "toDo" })],
      }),
    );
    expect(rejection.rejected[0].reason).toHaveProperty("missingParent");
    const pulled: Mutation[] = [];
    let cursor = initial.cursor;
    for (;;) {
      const page = pullSchema.parse(await post("pull", { cursor }));
      pulled.push(...page.mutations);
      cursor = page.cursor;
      if (!page.mutations.length) break;
    }
    const serverWorld = fold(pulled);
    expect(
      nodes(serverWorld, "action").find((a) => a.id === action.entityID)?.title,
    ).toBe("Edited action");
    expect(
      serverWorld.entities[entityKey("area", area.entityID)].reviewDate,
    ).toBeNull();
    expect(
      new Set(
        pulled
          .filter((m) => creates.some((c) => c.entityID === m.entityID))
          .map((m) => m.entityKind),
      ).size,
    ).toBe(9);
    await send([
      mutation(author, "action", other.entityID, { convertToProject: {} }),
    ]);
    await send([
      mutation(author, "action", action.entityID, { convertToProject: {} }),
    ]);
    const convertedPage = pullSchema.parse(await post("pull", { cursor }));
    const converted = fold([...pulled, ...convertedPage.mutations]);
    expect(
      converted.entities[entityKey("action", action.entityID)],
    ).toBeUndefined();
    expect(
      converted.entities[entityKey("project", action.entityID)],
    ).toBeDefined();
    for (const m of [membership, blocks]) {
      const key = entityKey(m.entityKind, m.entityID);
      expect(converted.entities[key]).toEqual(serverWorld.entities[key]);
    }
    await send([
      mutation(author, "project", action.entityID, { convertToAction: {} }),
    ]);
    const restoredPage = pullSchema.parse(
      await post("pull", { cursor: convertedPage.cursor }),
    );
    const restored = fold([
      ...pulled,
      ...convertedPage.mutations,
      ...restoredPage.mutations,
    ]);
    expect(
      restored.entities[entityKey("action", action.entityID)],
    ).toBeDefined();
    for (const m of [membership, blocks]) {
      const key = entityKey(m.entityKind, m.entityID);
      expect(restored.entities[key]).toEqual(serverWorld.entities[key]);
    }
    // Delete only entities this test created. The append-only history remains for inspection.
    await send(
      [membership, blocks, related, preset, tag, action, energy, project, area]
        .map((m) => mutation(author, m.entityKind, m.entityID, { delete: {} }))
        .concat(mutation(author, "project", other.entityID, { delete: {} })),
    );
  },
  30000,
);
