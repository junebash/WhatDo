import { useState } from "react";
import {
  create,
  defaultView,
  setFields,
  todayView,
  type Entity,
  type View,
  type WireCase,
} from "@whatdo/core/workspace";
import { deleteMutations, nodes } from "@whatdo/core/behavior";
import { label, Options, useWorkspace } from "./ui";

export function ViewEditor({
  preset,
  view,
  onChange,
  onSelect,
}: {
  preset?: Entity;
  view: View;
  onChange: (v: View) => void;
  onSelect: (id: string) => void;
}) {
  const { snapshot, commit } = useWorkspace();
  const [field, setField] = useState("priority");
  const [op, setOp] = useState("anyOf");
  const [anchor, setAnchor] = useState("today");
  const setFieldsList = [
    "status",
    "priority",
    "tag",
    "energy",
    "area",
  ].includes(field);
  const dateField = ["due", "deferred", "planned"].includes(field);
  const values =
    field === "status"
      ? ["triage", "toDo", "backlog", "done", "cancelled"]
      : field === "priority"
        ? ["none", "low", "medium", "high"]
        : field === "availability"
          ? ["available", "blocked", "deferred"]
          : nodes(
              snapshot.world,
              field === "energy" ? "energyOption" : (field as "tag" | "area"),
            ).map((n) => n.id);
  return (
    <details className="view-editor">
      <summary>Configure view · filters, sort & grouping</summary>
      <div className="field-grid">
        <label>
          Sort
          <select
            value={view.sort.field}
            onChange={(e) =>
              onChange({
                ...view,
                sort: {
                  ...view.sort,
                  field: e.target.value as View["sort"]["field"],
                },
              })
            }
          >
            <Options
              values={[
                "urgency",
                "dueDate",
                "plannedDate",
                "title",
                "dateAdded",
              ]}
            />
          </select>
        </label>
        <label>
          Direction
          <select
            value={view.sort.direction}
            onChange={(e) =>
              onChange({
                ...view,
                sort: {
                  ...view.sort,
                  direction: e.target.value as "ascending",
                },
              })
            }
          >
            <Options values={["ascending", "descending"]} />
          </select>
        </label>
        <label>
          Group
          <select
            value={view.grouping}
            onChange={(e) =>
              onChange({
                ...view,
                grouping: e.target.value as View["grouping"],
              })
            }
          >
            <Options
              values={[
                "none",
                "area",
                "project",
                "priority",
                "energy",
                "due",
                "tag",
              ]}
            />
          </select>
        </label>
        <label>
          Display
          <select
            value={view.displayMode}
            onChange={(e) =>
              onChange({
                ...view,
                displayMode: e.target.value as View["displayMode"],
              })
            }
          >
            <Options values={["rankedList", "tree"]} />
          </select>
        </label>
        <label>
          Result limit (blank = all)
          <input
            type="number"
            min="0"
            step="1"
            value={"top" in view.limit ? view.limit.top._0 : ""}
            onChange={(e) =>
              onChange({
                ...view,
                limit: e.target.value
                  ? { top: { _0: Number(e.target.value) } }
                  : { all: {} },
              })
            }
          />
        </label>
        <label className="check">
          <input
            type="checkbox"
            checked={view.includeInbox}
            onChange={(e) =>
              onChange({ ...view, includeInbox: e.target.checked })
            }
          />
          Include inbox
        </label>
      </div>
      <label>
        Match
        <select
          value={view.filter.match}
          onChange={(e) =>
            onChange({
              ...view,
              filter: { ...view.filter, match: e.target.value as "all" },
            })
          }
        >
          <option value="all">All conditions (AND)</option>
          <option value="any">Any condition (OR)</option>
        </select>
      </label>
      <ul className="plain">
        {view.filter.conditions.map((c, i) => (
          <li key={i}>
            <code>{conditionText(c, snapshot.world.entities)}</code>
            <button
              aria-label={`Remove condition ${i + 1}`}
              onClick={() =>
                onChange({
                  ...view,
                  filter: {
                    ...view.filter,
                    conditions: view.filter.conditions.filter(
                      (_, j) => i !== j,
                    ),
                  },
                })
              }
            >
              ×
            </button>
          </li>
        ))}
      </ul>
      <form
        className="condition-form"
        onSubmit={(e) => {
          e.preventDefault();
          const data = new FormData(e.currentTarget);
          let condition: WireCase;
          if (setFieldsList)
            condition = {
              [field]: { _0: { op, values: data.getAll("values") } },
            };
          else if (field === "availability")
            condition = { availability: { _0: data.get("values") } };
          else if (field === "topUrgency")
            condition = { topUrgency: { count: Number(data.get("number")) } };
          else if (field === "timeAvailable") {
            const bounds = {
              _0: Number(data.get("number")) * 60,
              ...(op === "between"
                ? { _1: Number(data.get("upper")) * 60 }
                : {}),
            };
            condition = { timeAvailable: { _0: { [op]: bounds } } };
          } else {
            const dateAnchor = {
              [anchor]:
                anchor === "absolute"
                  ? {
                      _0: new Date(
                        String(data.get("date")) + "T00:00:00.000Z",
                      ).toISOString(),
                    }
                  : {},
            };
            const payload =
              op === "isSet" || op === "isNotSet"
                ? {}
                : {
                    _0:
                      op === "isWithinDays"
                        ? Number(data.get("number"))
                        : dateAnchor,
                  };
            condition = { [field]: { _0: { [op]: payload } } };
          }
          onChange({
            ...view,
            filter: {
              ...view.filter,
              conditions: [...view.filter.conditions, condition],
            },
          });
        }}
      >
        <label>
          Field
          <select
            value={field}
            onChange={(e) => {
              const f = e.target.value;
              setField(f);
              setOp(
                ["due", "deferred", "planned"].includes(f)
                  ? "isOnOrBefore"
                  : f === "timeAvailable"
                    ? "lessThanOrEqual"
                    : "anyOf",
              );
            }}
          >
            <Options
              values={[
                "status",
                "priority",
                "tag",
                "energy",
                "area",
                "timeAvailable",
                "due",
                "deferred",
                "planned",
                "availability",
                "topUrgency",
              ]}
            />
          </select>
        </label>
        {(setFieldsList || dateField || field === "timeAvailable") && (
          <label>
            Rule
            <select value={op} onChange={(e) => setOp(e.target.value)}>
              <Options
                values={
                  setFieldsList
                    ? ["anyOf", "noneOf"]
                    : dateField
                      ? [
                          "isBefore",
                          "isOnOrBefore",
                          "isAfter",
                          "isWithinDays",
                          "isSet",
                          "isNotSet",
                        ]
                      : ["lessThanOrEqual", "greaterThanOrEqual", "between"]
                }
              />
            </select>
          </label>
        )}
        {(setFieldsList || field === "availability") && (
          <label>
            Values
            <select name="values" multiple={setFieldsList} required>
              {values.map((v) => (
                <option key={v} value={v}>
                  {Object.values(snapshot.world.entities).find(
                    (n) => n.id === v,
                  )?.name ??
                    Object.values(snapshot.world.entities).find(
                      (n) => n.id === v,
                    )?.title ??
                    label(v)}
                </option>
              ))}
            </select>
          </label>
        )}
        {(field === "timeAvailable" ||
          field === "topUrgency" ||
          (dateField && op === "isWithinDays")) && (
          <label>
            {field === "timeAvailable" ? "Minutes" : "Count"}
            <input
              name="number"
              type="number"
              min="0"
              step="1"
              required
              defaultValue="12"
            />
          </label>
        )}
        {field === "timeAvailable" && op === "between" && (
          <label>
            Upper minutes
            <input
              name="upper"
              type="number"
              min="0"
              step="1"
              required
              defaultValue="60"
            />
          </label>
        )}
        {dateField && !["isWithinDays", "isSet", "isNotSet"].includes(op) && (
          <label>
            Date anchor
            <select value={anchor} onChange={(e) => setAnchor(e.target.value)}>
              <Options values={["today", "endOfWeek", "absolute"]} />
            </select>
          </label>
        )}
        {dateField &&
          anchor === "absolute" &&
          !["isWithinDays", "isSet", "isNotSet"].includes(op) && (
            <label>
              UTC date
              <input name="date" type="date" required />
            </label>
          )}
        <button>Add condition</button>
      </form>
      <form
        className="inline"
        onSubmit={async (e) => {
          e.preventDefault();
          const name = String(new FormData(e.currentTarget).get("name")).trim();
          let id = "";
          if (
            await commit((s) => {
              const m = create(s.author, "preset", {
                name,
                view,
                sortIndex: nodes(s.world, "preset").length,
                isSeeded: false,
              });
              id = m.entityID;
              return [m];
            })
          )
            onSelect(id);
        }}
      >
        <input
          name="name"
          aria-label="New preset name"
          required
          placeholder="New preset name"
        />
        <button>Save as new preset</button>
      </form>
      {preset && (
        <div className="inline">
          <button
            onClick={() =>
              commit((s) => [setFields(s.author, preset, { view })])
            }
          >
            Save view to {preset.name}
          </button>
          <button
            onClick={() => onChange(preset.isSeeded ? todayView : defaultView)}
          >
            Reset draft
          </button>
          <button
            onClick={() => {
              const name = prompt("Rename preset", preset.name);
              if (name?.trim())
                void commit((s) => [
                  setFields(s.author, preset, { name: name.trim() }),
                ]);
            }}
          >
            Rename
          </button>
          <button
            onClick={() =>
              commit((s) => [
                setFields(s.author, preset, {
                  sortIndex:
                    Math.min(
                      ...nodes(s.world, "preset").map((p) => p.sortIndex ?? 0),
                    ) - 1,
                }),
              ])
            }
          >
            Move first
          </button>
          <button
            className="danger"
            onClick={async () => {
              if (
                confirm(
                  `Delete preset “${preset.name}”? Tasks are not deleted.`,
                ) &&
                (await commit((s) =>
                  deleteMutations(s.author, preset, s.world),
                ))
              )
                onSelect("");
            }}
          >
            Delete preset
          </button>
        </div>
      )}
      <p className="hint">
        Changes here are a draft until saved. Unknown future conditions are
        preserved: ignored for AND, false for OR. Date rules use UTC days.
      </p>
    </details>
  );
}
function conditionText(c: WireCase, entities: Record<string, Entity>) {
  let text = JSON.stringify(c);
  for (const n of Object.values(entities))
    text = text.replaceAll(n.id, n.title ?? n.name ?? n.kind);
  return text;
}
