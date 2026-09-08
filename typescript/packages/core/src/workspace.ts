import { z } from "zod";
import { actionSchema } from "./index";

export const idSchema = actionSchema.shape.id;
const date = actionSchema.shape.createdAt;
const optional = <T extends z.ZodType>(schema: T) =>
  schema.nullable().optional();
const number = z.number().finite();
const parent = actionSchema.shape.parent;
export const frequencies = [
  "daily",
  "weekly",
  "biweekly",
  "monthly",
  "quarterly",
  "yearly",
] as const;
const review = {
  urgencyCoefficient: optional(number),
  reviewChecklist: z.array(z.string()).default([]),
  reviewFrequency: optional(z.enum(frequencies)),
  reviewDate: optional(date),
};
const base = { id: idSchema, createdAt: date };
const container = {
  ...base,
  title: z.string(),
  notes: actionSchema.shape.notes,
  ...review,
};
const endpoint = z.union([
  z.strictObject({ action: z.strictObject({ _0: idSchema }) }),
  z.strictObject({ project: z.strictObject({ _0: idSchema }) }),
]);
const relatedEndpoint = z.union([
  endpoint,
  z.strictObject({ area: z.strictObject({ _0: idSchema }) }),
]);
export type WireCase = Record<
  string,
  { _0?: unknown; _1?: unknown; count?: number }
>;
const wireCase = z
  .record(z.string(), z.record(z.string(), z.unknown()))
  .refine((x) => Object.keys(x).length === 1, "Expected one enum case");
const single = (schema: z.ZodType) => z.strictObject({ _0: schema });
const setMatch = (schema: z.ZodType) =>
  single(
    z.strictObject({
      op: z.enum(["anyOf", "noneOf"]),
      values: z.array(schema),
    }),
  );
const anchorSchema = z.union([
  z.strictObject({ today: z.strictObject({}) }),
  z.strictObject({ endOfWeek: z.strictObject({}) }),
  z.strictObject({ absolute: single(date) }),
]);
const dateMatch = single(
  z.union([
    z.strictObject({ isBefore: single(anchorSchema) }),
    z.strictObject({ isOnOrBefore: single(anchorSchema) }),
    z.strictObject({ isAfter: single(anchorSchema) }),
    z.strictObject({ isWithinDays: single(z.number().int()) }),
    z.strictObject({ isSet: z.strictObject({}) }),
    z.strictObject({ isNotSet: z.strictObject({}) }),
  ]),
);
export const conditionPayloads: Record<string, z.ZodType> = {
  status: setMatch(actionSchema.shape.status),
  priority: setMatch(actionSchema.shape.priority),
  tag: setMatch(idSchema),
  energy: setMatch(idSchema),
  area: setMatch(idSchema),
  availability: single(z.enum(["available", "blocked", "deferred"])),
  topUrgency: z.strictObject({ count: z.number().int() }),
  timeAvailable: single(
    z.union([
      z.strictObject({ lessThanOrEqual: single(z.number().int()) }),
      z.strictObject({ greaterThanOrEqual: single(z.number().int()) }),
      z.strictObject({
        between: z.strictObject({ _0: z.number().int(), _1: z.number().int() }),
      }),
    ]),
  ),
  due: dateMatch,
  deferred: dateMatch,
  planned: dateMatch,
};
// Swift preserves unrecognized (including future scalar) conditions verbatim.
const conditionSchema = z
  .record(z.string(), z.unknown())
  .refine((x) => Object.keys(x).length === 1)
  .transform((x) => x as WireCase);
export const viewSchema = z.strictObject({
  filter: z.strictObject({
    match: z.enum(["all", "any"]),
    conditions: z.array(conditionSchema),
  }),
  sort: z.strictObject({
    field: z.enum(["urgency", "dueDate", "plannedDate", "title", "dateAdded"]),
    direction: z.enum(["ascending", "descending"]),
  }),
  grouping: z.enum([
    "none",
    "area",
    "project",
    "priority",
    "energy",
    "due",
    "tag",
  ]),
  displayMode: z.enum(["rankedList", "tree"]),
  includeInbox: z.boolean(),
  limit: z.union([
    z.strictObject({ all: z.strictObject({}) }),
    z.strictObject({ top: z.strictObject({ _0: z.number().int() }) }),
  ]),
});
export type View = z.infer<typeof viewSchema>;
export const defaultView: View = {
  filter: { match: "all", conditions: [] },
  sort: { field: "urgency", direction: "descending" },
  grouping: "none",
  displayMode: "rankedList",
  includeInbox: true,
  limit: { all: {} },
};
export const todayView: View = {
  ...defaultView,
  filter: {
    match: "any",
    conditions: [
      { planned: { _0: { isOnOrBefore: { _0: { today: {} } } } } },
      { due: { _0: { isOnOrBefore: { _0: { today: {} } } } } },
      { topUrgency: { count: 12 } },
    ],
  },
};
export const entitySchemas = {
  action: actionSchema,
  project: z.strictObject({
    ...container,
    status: z.enum(["active", "onHold", "done", "cancelled"]),
    parent,
    dueDate: optional(date),
    deferDate: optional(date),
    plannedDate: optional(date),
  }),
  area: z.strictObject({
    ...container,
    status: z.enum(["active", "onHold", "retired"]),
    parent: optional(idSchema),
  }),
  tag: z.strictObject({ ...base, name: z.string(), coefficient: number }),
  energyOption: z.strictObject({
    ...base,
    name: z.string(),
    sortIndex: z.number().int(),
  }),
  tagMembership: z.strictObject({
    ...base,
    actionID: idSchema,
    tagID: idSchema,
  }),
  blocksLink: z.strictObject({ ...base, from: endpoint, to: endpoint }),
  relatesToLink: z.strictObject({
    ...base,
    from: relatedEndpoint,
    to: relatedEndpoint,
  }),
  preset: z.strictObject({
    id: idSchema,
    name: z.string(),
    view: viewSchema,
    sortIndex: z.number().int(),
    isSeeded: z.boolean(),
  }),
};
export type Kind = keyof typeof entitySchemas;
export type NodeKind = "action" | "project" | "area";
// A UI entity is a tagged projection, not another wire model hierarchy.
export type Entity = {
  id: string;
  kind: Kind;
  title?: string;
  notes?: string | null;
  name?: string;
  createdAt?: string;
  status?: string;
  priority?: "none" | "low" | "medium" | "high";
  parent?: WireCase | string | null;
  dueDate?: string | null;
  deferDate?: string | null;
  plannedDate?: string | null;
  timeAvailable?: number | null;
  energy?: string | null;
  urgencyCoefficient?: number | null;
  coefficient?: number;
  sortIndex?: number;
  reviewDate?: string | null;
  reviewFrequency?: (typeof frequencies)[number] | null;
  reviewChecklist?: string[];
  actionID?: string;
  tagID?: string;
  from?: WireCase;
  to?: WireCase;
  view?: View;
  isSeeded?: boolean;
};
export const configID = "00000000-0000-0000-0000-00000000C0EF";
export const defaults: Record<string, number> = {
  none: 0,
  low: 1,
  medium: 3,
  high: 6,
  dueCoefficient: 0.5,
  plannedCoefficient: 1,
  plannedBaseBoost: 3,
  plannedGrowthPerDay: 0.5,
  plannedCap: 10,
  triageModifierCoefficient: 8,
  blockingMagnitudeCoefficient: 5,
};
const configFields = Object.keys(defaults).filter(
  (k) => !["none", "low", "medium", "high"].includes(k),
);
export function fieldName(kind: Kind, key: string) {
  return kind === "action" ? key : kind + key[0].toUpperCase() + key.slice(1);
}
const fields: Record<string, { kind: string; key: string; schema: z.ZodType }> =
  {};
for (const [kind, schema] of Object.entries(entitySchemas)) {
  if (["blocksLink", "relatesToLink", "tagMembership"].includes(kind)) continue;
  for (const [key, value] of Object.entries(schema.shape)) {
    if (["id", "createdAt", "isSeeded"].includes(key)) continue;
    fields[fieldName(kind as Kind, key)] = { kind, key, schema: value };
  }
}
export const mutationSchema = z
  .strictObject({
    id: idSchema,
    entityID: idSchema,
    entityKind: z.enum([
      "coefficientConfig",
      ...(Object.keys(entitySchemas) as Kind[]),
    ]),
    author: idSchema,
    timestamp: date,
    sequence: optional(z.number().int().positive()),
    operation: wireCase,
  })
  .transform((m, ctx) => {
    const fail = (message: string) => {
      ctx.addIssue({ code: "custom", message });
    };
    const [op, payload] = Object.entries(m.operation)[0];
    if (op.startsWith("create")) {
      const kind = (op.slice(6, 7).toLowerCase() + op.slice(7)) as Kind;
      if (!(kind in entitySchemas) || kind !== m.entityKind)
        fail("Wrong create kind");
      else {
        const parsed = entitySchemas[kind].safeParse(payload._0);
        if (!parsed.success) fail(parsed.error.message);
        else if (parsed.data.id !== m.entityID) fail("Create ID mismatch");
        else m.operation = { [op]: { _0: parsed.data } };
      }
    } else if (op === "setFields") {
      if (!Array.isArray(payload._0)) fail("Expected fields array");
      else {
        const seen = new Set<string>();
        const result: WireCase[] = [];
        for (const raw of payload._0) {
          const field = wireCase.safeParse(raw);
          if (!field.success) {
            fail("Invalid field");
            continue;
          }
          const [key, value] = Object.entries(field.data)[0];
          const duplicateKey = key === "coefficient" ? key + value._0 : key;
          if (seen.has(duplicateKey)) fail("Duplicate field");
          seen.add(duplicateKey);
          if (m.entityKind === "coefficientConfig") {
            const valid =
              key === "coefficient"
                ? actionSchema.shape.priority.safeParse(value._0).success &&
                  optional(number).safeParse(value._1).success
                : configFields.includes(key) &&
                  optional(number).safeParse(value._0).success;
            if (!valid || m.entityID !== configID) fail("Invalid coefficient");
            result.push(field.data);
          } else {
            const definition = fields[key];
            if (!definition || definition.kind !== m.entityKind) {
              fail("Wrong field kind");
              continue;
            }
            const parsed = definition.schema.safeParse(value._0);
            if (!parsed.success) fail(parsed.error.message);
            else result.push({ [key]: { _0: parsed.data } });
          }
        }
        m.operation = { setFields: { _0: result } };
      }
    } else if (
      op === "convertToProject"
        ? m.entityKind !== "action"
        : op === "convertToAction"
          ? m.entityKind !== "project"
          : op !== "delete" || m.entityKind === "coefficientConfig"
    )
      fail("Invalid operation");
    return m;
  });
export type Mutation = z.infer<typeof mutationSchema>;
export const pullSchema = z
  .strictObject({
    mutations: z.array(mutationSchema),
    cursor: z.strictObject({
      lastSequence: optional(z.number().int().positive()),
    }),
  })
  .superRefine((r, ctx) => {
    let previous = 0;
    for (const m of r.mutations) {
      if (!m.sequence || m.sequence <= previous)
        ctx.addIssue({ code: "custom", message: "Unordered server log" });
      previous = m.sequence ?? 0;
    }
    if (previous > (r.cursor.lastSequence ?? 0))
      ctx.addIssue({ code: "custom", message: "Cursor behind log" });
  });
export const pushSchema = z.strictObject({
  accepted: z.array(idSchema),
  rejected: z.array(
    z.strictObject({ id: idSchema, reason: z.record(z.string(), z.unknown()) }),
  ),
  cursor: z.strictObject({
    lastSequence: optional(z.number().int().positive()),
  }),
});
export type World = {
  entities: Record<string, Entity>;
  tombstones: string[];
  config: Record<string, number | null>;
};
export function entityKey(kind: string, id: string) {
  return `${kind}:${id}`;
}
export function fold(mutations: Mutation[]): World {
  const world: World = { entities: {}, tombstones: [], config: {} };
  const tombstones = new Set<string>();
  const ordered = [...mutations].sort((a, b) =>
    a.sequence != null || b.sequence != null
      ? (a.sequence ?? Infinity) - (b.sequence ?? Infinity)
      : a.timestamp.localeCompare(b.timestamp) || a.id.localeCompare(b.id),
  );
  for (const m of ordered) {
    const key = entityKey(m.entityKind, m.entityID);
    if (tombstones.has(key)) continue;
    const [op, payload] = Object.entries(m.operation)[0];
    if (op.startsWith("create")) {
      if (
        !world.entities[key] ||
        ["tagMembership", "blocksLink", "relatesToLink"].includes(m.entityKind)
      )
        world.entities[key] = {
          ...(payload._0 as Entity),
          kind: m.entityKind as Kind,
        };
    } else if (op === "delete") {
      delete world.entities[key];
      tombstones.add(key);
    } else if (op === "setFields") {
      for (const field of payload._0 as WireCase[]) {
        const [name, value] = Object.entries(field)[0];
        if (m.entityKind === "coefficientConfig")
          world.config[name === "coefficient" ? (value._0 as string) : name] =
            ((name === "coefficient" ? value._1 : value._0) as number) ?? null;
        else if (world.entities[key] && fields[name])
          Object.assign(world.entities[key], {
            [fields[name].key]: value._0 ?? null,
          });
      }
    } else {
      const source = world.entities[key];
      const kind = op === "convertToProject" ? "project" : "action";
      const destination = entityKey(kind, m.entityID);
      if (!source || tombstones.has(destination)) continue;
      const { id, title, parent, dueDate, deferDate, plannedDate, createdAt } =
        source;
      const statusMap: Record<string, string> = {
        triage: "onHold",
        backlog: "onHold",
        toDo: "active",
        active: "toDo",
        onHold: "backlog",
        done: "done",
        cancelled: "cancelled",
      };
      world.entities[destination] = {
        id,
        title,
        notes: source.notes,
        parent,
        dueDate,
        deferDate,
        plannedDate,
        createdAt,
        kind,
        status:
          kind === "action" && !parent ? "triage" : statusMap[source.status!],
        ...(kind === "action" ? { priority: "none" } : { reviewChecklist: [] }),
      };
      delete world.entities[key];
    }
  }
  world.tombstones = [...tombstones];
  return world;
}
export const uuid = () => crypto.randomUUID().toUpperCase();
export function mutation(
  author: string,
  kind: Kind | "coefficientConfig",
  id: string,
  operation: WireCase,
): Mutation {
  return mutationSchema.parse({
    id: uuid(),
    entityID: id,
    entityKind: kind,
    author,
    timestamp: new Date().toISOString(),
    operation,
  });
}
export function create(author: string, kind: Kind, data: object, id = uuid()) {
  return mutation(author, kind, id, {
    [`create${kind[0].toUpperCase()}${kind.slice(1)}`]: {
      _0: {
        id,
        ...(kind === "preset" ? {} : { createdAt: new Date().toISOString() }),
        ...data,
      },
    },
  });
}
export function setFields(
  author: string,
  entity: Entity,
  changes: Record<string, unknown>,
) {
  return mutation(author, entity.kind, entity.id, {
    setFields: {
      _0: Object.entries(changes).map(([key, value]) => ({
        [fieldName(entity.kind, key)]: { _0: value },
      })),
    },
  });
}
export function reference(kind: string, id: string): WireCase {
  return { [kind]: { _0: id } };
}
export function refID(
  ref: WireCase | string | null | undefined,
): string | undefined {
  return typeof ref === "string"
    ? ref
    : ref
      ? (Object.values(ref)[0]._0 as string)
      : undefined;
}
export function parentOf(e: Entity, world: World): Entity | undefined {
  const id = refID(e.parent);
  return id
    ? Object.values(world.entities).find(
        (n) => n.id === id && ["area", "project"].includes(n.kind),
      )
    : undefined;
}
export function ancestors(e: Entity, w: World): Entity[] {
  const result: Entity[] = [];
  const seen = new Set([e.id]);
  let p = parentOf(e, w);
  while (p && !seen.has(p.id)) {
    seen.add(p.id);
    result.push(p);
    p = parentOf(p, w);
  }
  return result;
}
export function descendants(e: Entity, w: World) {
  return Object.values(w.entities).filter((n) =>
    ancestors(n, w).some((p) => p.id === e.id),
  );
}
export const terminal = (e: Entity) =>
  ["done", "cancelled", "retired"].includes(e.status ?? "");
export function reviewCadenceChanges(
  e: Entity,
  frequency: Entity["reviewFrequency"],
  now: Date,
) {
  return {
    reviewFrequency: frequency ?? null,
    reviewDate: frequency ? (e.reviewDate ?? now.toISOString()) : null,
  };
}
export function nextReview(
  frequency: Entity["reviewFrequency"],
  now: Date,
): string | null {
  if (!frequency) return null;
  const next = new Date(now);
  const days = { daily: 1, weekly: 7, biweekly: 14 };
  if (frequency in days)
    next.setDate(next.getDate() + days[frequency as keyof typeof days]);
  else {
    const day = next.getDate();
    next.setDate(1);
    next.setMonth(
      next.getMonth() +
        { monthly: 1, quarterly: 3, yearly: 12 }[frequency as "monthly"],
    );
    const last = new Date(next.getFullYear(), next.getMonth() + 1, 0).getDate();
    next.setDate(Math.min(day, last));
  }
  return next.toISOString();
}
