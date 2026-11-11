import { describe, expect, it } from "@effect/vitest"
import * as Context from "./Context.ts"

describe("Context", () => {
  it("normalizes however a name was typed", () => {
    expect(Context.normalize("  @@Phone Calls! ")).toBe("phone-calls")
    expect(Context.normalize("Café_2")).toBe("café_2")
    expect(Context.normalize("a".repeat(19) + "bc")).toBe("a".repeat(19) + "b")
    expect(Context.normalize("@ !?")).toBeUndefined()
  })

  it("splits a typed task into its title and context", () => {
    expect(Context.extract("Buy milk @Errands")).toEqual({ title: "Buy milk", context: "errands" })
    expect(Context.extract("@home fix the  sink")).toEqual({ title: "fix the sink", context: "home" })
    expect(Context.extract("Ask @dana about lunch @calls")).toEqual({ title: "Ask @dana about lunch", context: "calls" })
  })

  it("leaves text without a tag alone, and never leaves a title empty", () => {
    expect(Context.extract("Email bob@example.com")).toEqual({ title: "Email bob@example.com", context: undefined })
    expect(Context.extract("Costs 5 @ most")).toEqual({ title: "Costs 5 @ most", context: undefined })
    expect(Context.extract("@errands")).toEqual({ title: "@errands", context: "errands" })
  })

  it("completes a context being typed at the end", () => {
    expect(Context.typing("Buy milk @Er")).toBe("er")
    expect(Context.typing("Buy milk @")).toBe("")
    expect(Context.typing("Buy milk @errands now")).toBeUndefined()
    expect(Context.typing("bob@ex")).toBeUndefined()
    expect(Context.complete("Buy @milk @er", Context.Context.make("errands"))).toBe("Buy @milk @errands ")
  })
})
