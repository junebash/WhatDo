import { expect, test } from "vitest";
import { urgencyHeat } from "../src/ui";

test("urgency heat follows the prototype's computed-score thresholds", () => {
  expect([-5, 0, 9.9, 10, 19.9, 20, 29.9, 30, 100].map(urgencyHeat)).toEqual([
    "low",
    "low",
    "low",
    "medium",
    "medium",
    "high",
    "high",
    "critical",
    "critical",
  ]);
});
