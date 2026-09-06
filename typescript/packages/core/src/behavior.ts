import {
  ancestors,
  conditionPayloads,
  create,
  defaults,
  descendants,
  entityKey,
  fold,
  mutation,
  parentOf,
  refID,
  reference,
  setFields,
  terminal,
  type Entity,
  type Mutation,
  type View,
  type WireCase,
  type World,
} from "./workspace";

export function nodes(w: World, kind?: Entity["kind"]) {
  return Object.values(w.entities)
    .filter((e) => !kind || e.kind === kind)
    .sort(
      (a, b) =>
        (a.createdAt ?? "").localeCompare(b.createdAt ?? "") ||
        a.id.localeCompare(b.id),
    );
}
export const title = (e: Entity) => e.title ?? e.name ?? e.kind;
function endpoint(w: World, ref?: WireCase) {
  if (!ref) return undefined;
  const [kind] = Object.keys(ref);
  return w.entities[entityKey(kind, refID(ref)!)];
}
export function blockers(e: Entity, w: World) {
  return nodes(w, "blocksLink")
    .filter((l) => refID(l.to) === e.id)
    .map((l) => endpoint(w, l.from))
    .filter((n): n is Entity => !!n && !terminal(n));
}
export function exclusion(e: Entity, w: World, now: Date): string | null {
  if (e.deferDate && Date.parse(e.deferDate) > +now)
    return `Deferred until ${new Date(e.deferDate).toLocaleString()}`;
  const chain = ancestors(e, w);
  if (
    (e.parent && !parentOf(e, w)) ||
    chain.some((p) => p.parent && !parentOf(p, w)) ||
    chain.some((p) => refID(p.parent) === e.id)
  )
    return "Missing or invalid container";
  for (const n of [e, ...chain]) {
    if (n !== e && n.status !== "active") return `${title(n)} is ${n.status}`;
    if (n.kind === "project" && n.deferDate && Date.parse(n.deferDate) > +now)
      return `${title(n)} is deferred`;
    const held = blockers(n, w);
    if (held.length) return `Blocked by ${held.map(title).join(", ")}`;
  }
  return null;
}
export function urgency(e: Entity, w: World, now: Date) {
  const c = (key: string) => w.config[key] ?? defaults[key];
  const day = 86400000;
  const offset = e.plannedDate
    ? Math.floor(+now / day) - Math.floor(Date.parse(e.plannedDate) / day)
    : -1;
  const chain = ancestors(e, w);
  const coefficients = chain
    .map((p) => p.urgencyCoefficient)
    .filter((v): v is number => v != null);
  const tags = nodes(w, "tag").filter((t) =>
    nodes(w, "tagMembership").some(
      (m) => m.actionID === e.id && m.tagID === t.id,
    ),
  );
  const outgoing = (n: Entity) =>
    nodes(w, "blocksLink").some(
      (l) =>
        refID(l.from) === n.id &&
        !!endpoint(w, l.to) &&
        !terminal(endpoint(w, l.to)!),
    );
  return [
    {
      name: "Priority",
      value: c(e.priority ?? "none"),
      detail: e.priority ?? "none",
    },
    {
      name: "Age",
      value:
        0.1 *
        Math.max(0, (+now - Date.parse(e.deferDate ?? e.createdAt!)) / day),
      detail: "0.1 per day since available",
    },
    {
      name: "Due",
      value: e.dueDate
        ? c("dueCoefficient") *
          Math.max(0, 14 - (Date.parse(e.dueDate) - +now) / day)
        : 0,
      detail: "14-day ramp; overdue growth is uncapped",
    },
    {
      name: "Planned",
      value:
        offset < 0
          ? 0
          : c("plannedCoefficient") *
            (offset === 0
              ? c("plannedBaseBoost")
              : Math.min(
                  c("plannedCap"),
                  c("plannedBaseBoost") + c("plannedGrowthPerDay") * offset,
                )),
      detail: "UTC day; future plans are silent",
    },
    {
      name: "Inbox",
      value: e.status === "triage" ? c("triageModifierCoefficient") : 0,
      detail: "Needs clarification",
    },
    {
      name: "Inheritance",
      value: coefficients.length ? Math.max(...coefficients) : 0,
      detail: chain.map(title).join(" ← ") || "No container coefficient",
    },
    {
      name: "Tags",
      value: tags.reduce((s, t) => s + (t.coefficient ?? 0), 0),
      detail: tags.map(title).join(", ") || "No tags",
    },
    {
      name: "Blocking",
      value:
        outgoing(e) ||
        (!exclusion(e, w, now) &&
          chain.some((p) => p.kind === "project" && outgoing(p)))
          ? c("blockingMagnitudeCoefficient")
          : 0,
      detail: "One boost for unblocking live work",
    },
  ];
}
export const score = (e: Entity, w: World, now: Date) =>
  urgency(e, w, now).reduce((s, t) => s + t.value, 0);
const dayNumber = (date: string | Date) =>
  Math.floor(+new Date(date) / 86400000);
const unpack = (wire: unknown): [string, { _0?: unknown; _1?: unknown }] =>
  Object.entries(wire as WireCase)[0];
export function matches(
  condition: WireCase,
  e: Entity,
  w: World,
  now: Date,
  ranked: Entity[],
): boolean | null {
  const [key, raw] = Object.entries(condition)[0];
  if (!Object.hasOwn(conditionPayloads, key)) return null;
  const parsed = conditionPayloads[key]?.safeParse(raw);
  if (!parsed?.success) return null;
  const payload = parsed.data as WireCase[string];
  const value = payload._0;
  if (key === "topUrgency")
    return ranked
      .slice(0, Math.max(0, payload.count ?? 0))
      .some((n) => n.id === e.id);
  if (["status", "priority", "energy", "area", "tag"].includes(key)) {
    const { op, values } = value as { op: string; values: string[] };
    const actual =
      key === "tag"
        ? nodes(w, "tagMembership")
            .filter((m) => m.actionID === e.id)
            .map((m) => m.tagID)
        : [
            key === "area"
              ? ancestors(e, w).find((n) => n.kind === "area")?.id
              : e[key as "status"],
          ];
    const found = actual.some(
      (x) =>
        x != null && values.some((v) => v.toUpperCase() === x.toUpperCase()),
    );
    return op === "anyOf" ? found : !found;
  }
  if (key === "availability")
    return (
      value ===
      (e.deferDate && Date.parse(e.deferDate) > +now
        ? "deferred"
        : exclusion(e, w, now)
          ? "blocked"
          : "available")
    );
  if (key === "timeAvailable") {
    if (e.timeAvailable == null) return false;
    const [op, p] = unpack(value);
    const lo = p._0 as number;
    return op === "lessThanOrEqual"
      ? e.timeAvailable <= lo
      : op === "greaterThanOrEqual"
        ? e.timeAvailable >= lo
        : e.timeAvailable >= lo && e.timeAvailable <= (p._1 as number);
  }
  if (["due", "deferred", "planned"].includes(key)) {
    const candidate =
      e[
        (
          {
            due: "dueDate",
            deferred: "deferDate",
            planned: "plannedDate",
          } as const
        )[key as "due"]
      ];
    const [op, p] = unpack(value);
    if (op === "isSet") return !!candidate;
    if (op === "isNotSet") return !candidate;
    if (!candidate) return false;
    const d = dayNumber(candidate);
    const today = dayNumber(now);
    if (op === "isWithinDays")
      return d >= today && d <= today + (p._0 as number);
    const [anchor, date] = unpack(p._0);
    const bound =
      anchor === "absolute"
        ? dayNumber(date._0 as string)
        : anchor === "endOfWeek"
          ? today + ((7 - now.getUTCDay()) % 7)
          : today;
    return op === "isBefore"
      ? d < bound
      : op === "isAfter"
        ? d > bound
        : d <= bound;
  }
  return null; // Unknown future conditions round-trip; ignored in AND, false in OR.
}
export function evaluate(view: View, w: World, now: Date, planning = false) {
  const base = nodes(w, "action").filter(
    (e) =>
      planning ||
      (e.status === "toDo" && !exclusion(e, w, now)) ||
      (view.includeInbox && e.status === "triage"),
  );
  const ranked = [...base].sort((a, b) => score(b, w, now) - score(a, w, now));
  const filtered = base.filter((e) => {
    const results = view.filter.conditions.map((c) =>
      matches(c, e, w, now, ranked),
    );
    return view.filter.match === "all"
      ? results.every((x) => x !== false)
      : results.some((x) => x === true);
  });
  const sorted = filtered.sort((a, b) => {
    const field = view.sort.field;
    const v = (e: Entity) =>
      field === "urgency"
        ? score(e, w, now)
        : field === "dateAdded"
          ? e.createdAt!
          : field === "title"
            ? title(e)
            : (e[field] ?? "9999");
    const av = v(a),
      bv = v(b);
    const result =
      typeof av === "number" && typeof bv === "number"
        ? av - bv
        : String(av).localeCompare(String(bv), undefined, { numeric: true });
    return result * (view.sort.direction === "ascending" ? 1 : -1);
  });
  const limited =
    "top" in view.limit
      ? sorted.slice(0, Math.max(0, view.limit.top._0))
      : sorted;
  const groups = new Map<string, Entity[]>();
  for (const e of limited) {
    const kind = view.grouping;
    let labels = [""];
    if (view.displayMode === "tree")
      labels = [ancestors(e, w).reverse().map(title).join(" / ") || "Inbox"];
    else if (kind === "priority") labels = [e.priority ?? "none"];
    else if (kind === "project" || kind === "area")
      labels = [
        ancestors(e, w).find((n) => n.kind === kind)?.title ?? `No ${kind}`,
      ];
    else if (kind === "energy")
      labels = [
        nodes(w, "energyOption").find((n) => n.id === e.energy)?.name ??
          "No energy",
      ];
    else if (kind === "tag") {
      labels = nodes(w, "tag")
        .filter((t) =>
          nodes(w, "tagMembership").some(
            (m) => m.actionID === e.id && m.tagID === t.id,
          ),
        )
        .map(title);
      if (!labels.length) labels = ["No tags"];
    } else if (kind === "due")
      labels = [
        !e.dueDate
          ? "No due date"
          : dayNumber(e.dueDate) <= dayNumber(now)
            ? "Today / overdue"
            : dayNumber(e.dueDate) <=
                dayNumber(now) + ((7 - now.getUTCDay()) % 7)
              ? "This week"
              : "Later",
      ];
    for (const label of labels)
      groups.set(label, [...(groups.get(label) ?? []), e]);
  }
  return { groups, matched: filtered.length, count: limited.length };
}

/** Validate the projected result, before an atomic local batch enters the outbox. */
export function validateBatch(log: Mutation[], batch: Mutation[]) {
  let w = fold(log);
  for (const m of batch) {
    const before = w.entities[entityKey(m.entityKind, m.entityID)];
    const op = Object.keys(m.operation)[0];
    if (w.tombstones.includes(entityKey(m.entityKind, m.entityID)))
      throw Error("This item was deleted. Refresh your selection.");
    if (
      !before &&
      !op.startsWith("create") &&
      m.entityKind !== "coefficientConfig"
    )
      throw Error("This item no longer exists.");
    if (op === "convertToAction" && before && descendants(before, w).length)
      throw Error("Move or delete every child before converting this project.");
    const next = fold([...log, ...batch.slice(0, batch.indexOf(m) + 1)]);
    const target = next.entities[entityKey(m.entityKind, m.entityID)];
    if (target) {
      if (
        (target.title != null && !target.title.trim()) ||
        (target.name != null && !target.name.trim())
      )
        throw Error("A name is required.");
      if (
        target.kind === "action" &&
        !["triage", "done", "cancelled"].includes(target.status!) &&
        !target.parent
      )
        throw Error("Choose a project or area before leaving the inbox.");
      if (target.parent && !parentOf(target, next))
        throw Error("The chosen container no longer exists.");
      if (
        refID(target.parent) === target.id ||
        ancestors(target, next).some((p) => refID(p.parent) === target.id)
      )
        throw Error("A container cannot be moved inside itself.");
      if (
        terminal(target) &&
        descendants(target, next).some((n) => !terminal(n))
      )
        throw Error(
          "Resolve the unfinished descendants first, or use Resolve all.",
        );
      if (target.timeAvailable != null && target.timeAvailable < 0)
        throw Error("Effort must not be negative.");
      if (
        target.energy &&
        !next.entities[entityKey("energyOption", target.energy)]
      )
        throw Error("Choose a live energy option.");
      if (
        target.kind === "tagMembership" &&
        (!next.entities[entityKey("action", target.actionID!)] ||
          !next.entities[entityKey("tag", target.tagID!)])
      )
        throw Error("Tag or action no longer exists.");
      if (
        target.from &&
        (!endpoint(next, target.from) || !endpoint(next, target.to))
      )
        throw Error("Choose live relationship endpoints.");
    }
    // Native dependency cycles include containment: blocking a container blocks all descendants.
    if (op === "createBlocksLink" || op === "setFields") {
      const links = nodes(next, "blocksLink");
      const family = (id: string) => {
        const e = nodes(next).find((n) => n.id === id);
        return new Set([id, ...(e ? ancestors(e, next).map((n) => n.id) : [])]);
      };
      const meets = (a: Entity, b: Entity) =>
        family(refID(a.from)!).has(refID(b.to)!) ||
        family(refID(b.to)!).has(refID(a.from)!);
      for (const seed of links) {
        const stack = links.filter((l) => meets(seed, l));
        const seen = new Set<string>();
        while (stack.length) {
          const n = stack.pop()!;
          if (n.id === seed.id)
            throw Error("This change would create a dependency cycle.");
          if (seen.has(n.id)) continue;
          seen.add(n.id);
          stack.push(...links.filter((l) => meets(n, l)));
        }
      }
    }
    w = next;
  }
}
export function deleteMutations(
  author: string,
  e: Entity,
  w: World,
): Mutation[] {
  const targets = [...descendants(e, w).reverse(), e];
  const ids = new Set(targets.map((n) => n.id));
  const cleanup = nodes(w).filter(
    (n) =>
      (n.kind === "tagMembership" &&
        (ids.has(n.actionID!) || ids.has(n.tagID!))) ||
      (n.from && (ids.has(refID(n.from)!) || ids.has(refID(n.to)!))),
  );
  return [
    ...nodes(w, "action")
      .filter((n) => n.energy && ids.has(n.energy))
      .map((n) => setFields(author, n, { energy: null })),
    ...[...cleanup, ...targets].map((n) =>
      mutation(author, n.kind, n.id, { delete: {} }),
    ),
  ];
}
export function resolveMutations(
  author: string,
  e: Entity,
  w: World,
  cancel = false,
) {
  return [
    ...descendants(e, w).sort(
      (a, b) => ancestors(b, w).length - ancestors(a, w).length,
    ),
    e,
  ]
    .filter((n) => !terminal(n))
    .map((n) =>
      setFields(author, n, {
        status: n.kind === "area" ? "retired" : cancel ? "cancelled" : "done",
      }),
    );
}
export function conversionMutations(author: string, e: Entity, w: World) {
  const links = nodes(w).filter(
    (l) => l.from && (refID(l.from) === e.id || refID(l.to) === e.id),
  );
  const kind = e.kind === "action" ? "project" : "action";
  return [
    ...nodes(w, "tagMembership")
      .filter((m) => m.actionID === e.id)
      .map((m) => mutation(author, m.kind, m.id, { delete: {} })),
    ...links.map((l) => mutation(author, l.kind, l.id, { delete: {} })),
    mutation(author, e.kind, e.id, {
      [kind === "project" ? "convertToProject" : "convertToAction"]: {},
    }),
    ...links.map((l) =>
      create(author, l.kind, {
        from: refID(l.from) === e.id ? reference(kind, e.id) : l.from,
        to: refID(l.to) === e.id ? reference(kind, e.id) : l.to,
      }),
    ),
  ];
}

export const reminderKinds = ["dueDate", "plannedDate", "deferDate"] as const;
export type ReminderPreferences = Partial<
  Record<(typeof reminderKinds)[number], boolean>
>;
export function notificationEvents(
  w: World,
  preferences: ReminderPreferences,
  since: Date,
  now: Date,
) {
  const captions = {
    dueDate: "Due today",
    plannedDate: "Planned for today",
    deferDate: "Defer date reached",
  };
  return nodes(w, "action")
    .filter((e) => !terminal(e))
    .flatMap((e) =>
      reminderKinds.flatMap((kind) => {
        if (!preferences[kind] || !e[kind]) return [];
        const fire = new Date(e[kind]!);
        fire.setHours(9, 0, 0, 0);
        return +fire > +since && +fire <= +now
          ? [
              {
                id: `${e.id}:${kind}:${fire.toISOString()}`,
                title: title(e),
                body: captions[kind],
              },
            ]
          : [];
      }),
    );
}
