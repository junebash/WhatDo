import { createResource, createRoot, createSignal, For, Show } from "solid-js"
import { Sheet } from "./Sheet.tsx"

interface ConnectedApp {
  readonly id: string
  readonly name: string | null
  readonly host: string
  readonly connectedAt: number
}

// Empty when signed out, offline, or when the server has no MCP endpoint, so there is nothing to offer.
const load = async (): Promise<ReadonlyArray<ConnectedApp>> => {
  const response = await fetch("/connected-apps").catch(() => undefined)
  return response?.ok ? response.json().catch(() => []) : []
}

// Asked once at launch: the menu needs to know whether there is anything to show before the sheet is ever opened.
const [apps, { refetch }] = createRoot(() => createResource(load))
const [open, setOpen] = createSignal(false)

/** The way in from the header's menu, there only while some app is connected. */
export function ConnectedAppsItem(props: {
  /** Closes the menu, which hands focus back to its button before the sheet takes it. */
  readonly closeMenu: () => void
}) {
  return (
    <Show when={apps()?.length}>
      <button
        class="menu-item"
        onClick={() => {
          props.closeMenu()
          setOpen(true)
        }}
      >
        Connected apps
      </button>
    </Show>
  )
}

/** MCP clients (server/oauth.ts) holding access to the account's tasks, each with a Disconnect button. */
export function ConnectedApps() {
  const disconnect = async (id: string) => {
    await fetch(`/connected-apps/${encodeURIComponent(id)}`, { method: "DELETE" }).catch(() => undefined)
    refetch()
  }

  return (
    <Sheet open={open()} label="Connected apps" onClose={() => setOpen(false)}>
      <div class="sheet-head">
        <h2 class="sheet-heading">Connected apps</h2>
        <button class="chip" autofocus onClick={() => setOpen(false)}>Close</button>
      </div>
      <p class="hint">These can read and change your tasks.</p>
      <ul class="list">
        <For each={apps()} fallback={<li class="empty">No apps are connected.</li>}>
          {(app) => (
            <li class="connected-app">
              <span class="connected-text">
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
    </Sheet>
  )
}
