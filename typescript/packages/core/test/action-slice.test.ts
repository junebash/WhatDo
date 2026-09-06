import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  actionSliceMutationV1Schema,
  actionSlicePullResponseV1Schema,
  foldActionSlice,
} from "../src/index.ts";

const fixture = JSON.parse(
  readFileSync(
    new URL("../fixtures/action-slice-v1.json", import.meta.url),
    "utf8",
  ),
) as { pullResponse: unknown; expected: unknown };

describe("Swift action slice fixture", () => {
  it("validates and folds to the Swift-pinned state", () => {
    const response = actionSlicePullResponseV1Schema.parse(
      fixture.pullResponse,
    );
    expect(foldActionSlice(response.mutations)).toEqual(fixture.expected);
  });

  it("preserves omitted optional values and treats an empty payload as a clear", () => {
    const response = actionSlicePullResponseV1Schema.parse(
      fixture.pullResponse,
    );
    const created = response.mutations[0].operation;
    const changed = response.mutations[1].operation;
    expect(
      "createAction" in created && "dueDate" in created.createAction._0,
    ).toBe(false);
    expect("setFields" in changed && changed.setFields._0[2]).toEqual({
      dueDate: {},
    });
  });

  it("rejects an unsupported operation instead of partially decoding it", () => {
    const response = actionSlicePullResponseV1Schema.parse(
      fixture.pullResponse,
    );
    expect(() =>
      actionSliceMutationV1Schema.parse({
        ...response.mutations[0],
        operation: { convertToProject: {} },
      }),
    ).toThrow();
  });

  it("rejects duplicate writes in one setFields batch", () => {
    const response = actionSlicePullResponseV1Schema.parse(
      fixture.pullResponse,
    );
    const mutation = structuredClone(response.mutations[1]);
    if ("setFields" in mutation.operation) {
      mutation.operation.setFields._0.push({ title: { _0: "Again" } });
    }
    expect(() => actionSliceMutationV1Schema.parse(mutation)).toThrow(
      "Duplicate field write",
    );
  });

  it("rejects an unordered or unsequenced pull", () => {
    const pull = structuredClone(fixture.pullResponse) as {
      mutations: Record<string, unknown>[];
    };
    [pull.mutations[0], pull.mutations[1]] = [
      pull.mutations[1],
      pull.mutations[0],
    ];
    expect(() => actionSlicePullResponseV1Schema.parse(pull)).toThrow(
      "strictly increasing sequences",
    );

    delete pull.mutations[0].sequence;
    expect(() => actionSlicePullResponseV1Schema.parse(pull)).toThrow();
  });

  it("rejects a create payload whose ID differs from the envelope", () => {
    const pull = fixture.pullResponse as {
      mutations: Record<string, unknown>[];
    };
    const mutation = structuredClone(pull.mutations[0]) as {
      operation: { createAction: { _0: { id: string } } };
    };
    mutation.operation.createAction._0.id =
      "00000000-0000-0000-0000-000000000099";
    expect(() => actionSliceMutationV1Schema.parse(mutation)).toThrow(
      "Create payload ID does not match",
    );
  });

  it("normalizes Foundation-compatible UUID spelling before replay", () => {
    const pull = fixture.pullResponse as {
      mutations: Record<string, unknown>[];
    };
    const create = structuredClone(pull.mutations[0]) as {
      entityID: string;
      operation: { createAction: { _0: { id: string } } };
    };
    const remove = structuredClone(pull.mutations[3]) as { entityID: string };
    create.entityID = "aaaaaaaa-aaaa-0aaa-0aaa-aaaaaaaaaaaa";
    create.operation.createAction._0.id =
      "AAAAAAAA-AAAA-0AAA-0AAA-AAAAAAAAAAAA";
    remove.entityID = "AaAaAaAa-AaAa-0aAa-0AaA-aAaAaAaAaAaA";
    const mutations = [create, remove].map((mutation) =>
      actionSliceMutationV1Schema.parse(mutation),
    );

    expect(foldActionSlice(mutations)).toMatchObject({
      liveActions: [],
      tombstonedActionIDs: ["AAAAAAAA-AAAA-0AAA-0AAA-AAAAAAAAAAAA"],
    });
  });
});
