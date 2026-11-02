import { createResource, createRoot } from "solid-js"

// A random per-device id, so percentage rollouts stay stable on a device. Never the sync key.
const targetingKey = (localStorage.whatdoFlagsId ??= crypto.randomUUID())

// Fetched once at launch. Offline or failed → empty, so every flag reads its default.
const [values] = createRoot(() =>
  createResource(async (): Promise<Record<string, unknown>> => {
    try {
      const response = await fetch("/flags", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ context: { targetingKey } })
      })
      if (!response.ok) return {}
      const { flags } = (await response.json()) as { flags: Array<{ key: string; value?: unknown }> }
      return Object.fromEntries(flags.map((f) => [f.key, f.value]))
    } catch {
      return {}
    }
  })
)

/** A flag's value, or `fallback` until flags load, or when it's off, missing, or of another type. Reactive. */
export const flag = <T extends boolean | string | number>(key: string, fallback: T): T => {
  const value = values()?.[key]
  return typeof value === typeof fallback ? (value as T) : fallback
}
