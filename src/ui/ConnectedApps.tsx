import { createResource, For, Show } from "solid-js"

interface ConnectedApp {
  readonly id: string
  readonly name: string | null
  readonly host: string
  readonly connectedAt: number
}

// Empty when signed out, offline, or when the server has no MCP endpoint, so the section stays hidden.
const load = async (): Promise<ReadonlyArray<ConnectedApp>> => {
  const response = await fetch("/connected-apps").catch(() => undefined)
  return response?.ok ? response.json().catch(() => []) : []
}

/** MCP clients (server/oauth.ts) holding access to the account's tasks, each with a Disconnect button. */
export function ConnectedApps() {
  const [apps, { refetch }] = createResource(load)
  const disconnect = async (id: string) => {
    await fetch(`/connected-apps/${encodeURIComponent(id)}`, { method: "DELETE" }).catch(() => undefined)
    refetch()
  }

  return (
    <Show when={apps()?.length}>
      <section aria-labelledby="connected-heading">
        <h2 id="connected-heading" class="subtle">Connected apps</h2>
        <p class="hint">These can read and change your tasks.</p>
        <ul class="list">
          <For each={apps()}>
            {(app) => (
              <li class="connected-app">
                <span class="task-text">
                  <span>{app.name ?? "An app"}</span>
                  <span class="meta">
                    {app.host} · since {new Date(app.connectedAt).toLocaleDateString(undefined, { dateStyle: "medium" })}
                  </span>
                </span>
                <button class="chip danger" onClick={() => disconnect(app.id)}>Disconnect</button>
              </li>
            )}
          </For>
        </ul>
      </section>
    </Show>
  )
}
