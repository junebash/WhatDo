import { z } from "zod";

// Match Foundation's canonical UUID wire spelling without imposing RFC
// version/variant bits. Normalize because Foundation compares UUID bytes.
const uuid = z
  .string()
  .regex(/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i)
  .transform((value) => value.toUpperCase());
const instant = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/)
  .refine((value) => !Number.isNaN(Date.parse(value)), "Invalid timestamp");
const priority = z.enum(["none", "low", "medium", "high"]);
const status = z.enum(["triage", "backlog", "toDo", "done", "cancelled"]);
const optionalPayload = <T extends z.ZodType>(value: T) =>
  z.strictObject({ _0: value.nullable().optional() });
const parent = z.union([
  z.strictObject({ project: z.strictObject({ _0: uuid }) }),
  z.strictObject({ area: z.strictObject({ _0: uuid }) }),
]);

export const actionSchema = z.strictObject({
  id: uuid,
  title: z.string(),
  notes: z.string().nullable().optional(),
  status,
  priority,
  parent: parent.nullable().optional(),
  dueDate: instant.nullable().optional(),
  deferDate: instant.nullable().optional(),
  plannedDate: instant.nullable().optional(),
  createdAt: instant,
  timeAvailable: z.number().int().nullable().optional(),
  energy: uuid.nullable().optional(),
});

const fieldSchemas = {
  title: z.strictObject({ title: z.strictObject({ _0: z.string() }) }),
  notes: z.strictObject({ notes: optionalPayload(z.string()) }),
  status: z.strictObject({ status: z.strictObject({ _0: status }) }),
  priority: z.strictObject({ priority: z.strictObject({ _0: priority }) }),
  parent: z.strictObject({ parent: optionalPayload(parent) }),
  dueDate: z.strictObject({ dueDate: optionalPayload(instant) }),
  deferDate: z.strictObject({ deferDate: optionalPayload(instant) }),
  plannedDate: z.strictObject({ plannedDate: optionalPayload(instant) }),
  timeAvailable: z.strictObject({
    timeAvailable: optionalPayload(z.number().int()),
  }),
  energy: z.strictObject({ energy: optionalPayload(uuid) }),
} as const;

const actionFieldChangeSchema = z.union(Object.values(fieldSchemas));
type ActionFieldChange = z.infer<typeof actionFieldChangeSchema>;

const operationSchema = z.union([
  z.strictObject({ createAction: z.strictObject({ _0: actionSchema }) }),
  z.strictObject({
    setFields: z.strictObject({
      _0: z.array(actionFieldChangeSchema).superRefine((fields, context) => {
        const keys = fields.map((field) => Object.keys(field)[0]);
        if (new Set(keys).size !== keys.length) {
          context.addIssue({
            code: "custom",
            message: "Duplicate field write",
          });
        }
      }),
    }),
  }),
  z.strictObject({ delete: z.strictObject({}) }),
]);

export const actionSliceMutationV1Schema = z
  .strictObject({
    id: uuid,
    entityID: uuid,
    entityKind: z.literal("action"),
    author: uuid,
    timestamp: instant,
    operation: operationSchema,
    sequence: z.number().int().positive().nullable().optional(),
  })
  .superRefine((mutation, context) => {
    if (
      "createAction" in mutation.operation &&
      mutation.operation.createAction._0.id !== mutation.entityID
    ) {
      context.addIssue({
        code: "custom",
        message: "Create payload ID does not match mutation entityID",
        path: ["operation", "createAction", "_0", "id"],
      });
    }
  });

export const actionSlicePullResponseV1Schema = z
  .strictObject({
    mutations: z.array(actionSliceMutationV1Schema),
    cursor: z.strictObject({
      lastSequence: z.number().int().positive().nullable().optional(),
    }),
  })
  .superRefine((response, context) => {
    let previous = 0;
    response.mutations.forEach((mutation, index) => {
      if (mutation.sequence == null || mutation.sequence <= previous) {
        context.addIssue({
          code: "custom",
          message: "Pull mutations must have strictly increasing sequences",
          path: ["mutations", index, "sequence"],
        });
      } else {
        previous = mutation.sequence;
      }
    });
    if (
      response.mutations.length > 0 &&
      (response.cursor.lastSequence == null ||
        response.cursor.lastSequence < previous)
    ) {
      context.addIssue({
        code: "custom",
        message: "Pull cursor must include the final mutation",
        path: ["cursor", "lastSequence"],
      });
    }
  });

export type Action = z.infer<typeof actionSchema>;
export type ActionSliceMutationV1 = z.infer<typeof actionSliceMutationV1Schema>;
export type ActionSlicePullResponseV1 = z.infer<
  typeof actionSlicePullResponseV1Schema
>;

export const actionSliceCapabilities = {
  protocol: "action-slice-v1",
  operations: ["createAction", "setFields", "delete"],
  persistence: false,
  liveSync: false,
} as const;

// The caller must pass a validated pull's already sequenced, ordered mutations.
export function foldActionSlice(mutations: ActionSliceMutationV1[]) {
  const actions = new Map<string, Action>();
  const tombstonedActionIDs = new Set<string>();

  for (const mutation of mutations) {
    if (tombstonedActionIDs.has(mutation.entityID)) continue;
    if ("createAction" in mutation.operation) {
      if (!actions.has(mutation.entityID)) {
        actions.set(mutation.entityID, {
          ...mutation.operation.createAction._0,
        });
      }
    } else if ("setFields" in mutation.operation) {
      const action = actions.get(mutation.entityID);
      if (!action) continue;
      for (const field of mutation.operation.setFields._0)
        applyField(action, field);
    } else {
      actions.delete(mutation.entityID);
      tombstonedActionIDs.add(mutation.entityID);
    }
  }

  return {
    liveActions: [...actions.values()],
    tombstonedActionIDs: [...tombstonedActionIDs],
  };
}

function applyField(action: Action, field: ActionFieldChange) {
  const [key, payload] = Object.entries(field)[0] as [
    keyof Action,
    { _0?: unknown },
  ];
  Object.assign(action, { [key]: payload._0 ?? undefined });
}
