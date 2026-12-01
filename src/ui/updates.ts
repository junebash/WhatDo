import { registerSW } from "virtual:pwa-register"

const typing = () => document.activeElement?.matches("textarea, input:not([type=checkbox])") === true

// A reload under the keyboard would throw away what is being typed, so it waits for the field to be left.
const reload = () => {
  if (!typing()) return location.reload()
  // After a tick, so the field focus moved to counts.
  document.addEventListener("focusout", () => setTimeout(reload), { once: true })
}

/**
 * Keeps an open app on the newest deploy. A new service worker takes over as soon as it is installed, but the page
 * it takes over is still the old one, so the page reloads. A Home Screen app is resumed far more often than it is
 * loaded, and only a load looks for a new version, so it also looks each time it comes back into view.
 */
export const followDeploys = () => {
  // Pages earlier builds stored (vite.config.ts no longer stores any), which can load a bundle that's gone.
  globalThis.caches?.delete("pages").catch(() => {})
  registerSW({
    immediate: true,
    onNeedReload: reload,
    onRegisteredSW: (_url, registration) => {
      document.addEventListener("visibilitychange", () => {
        // Fails offline or signed out; the next look will do.
        if (document.visibilityState === "visible") registration?.update().catch(() => {})
      })
    }
  })
}
