export function registerPWA(): void {
  if (!("serviceWorker" in navigator)) return;

  const register = () => {
    void navigator.serviceWorker
      .register("/sw.js", { scope: "/" })
      .then((registration) => {
        const notifyUpdate = () => {
          window.dispatchEvent(
            new CustomEvent("pwa-update-available", { detail: registration }),
          );
        };

        if (registration.waiting) notifyUpdate();
        registration.addEventListener("updatefound", () => {
          const worker = registration.installing;
          worker?.addEventListener("statechange", () => {
            if (
              worker.state === "installed" &&
              navigator.serviceWorker.controller
            ) {
              notifyUpdate();
            }
          });
        });
      })
      .catch((error: unknown) =>
        console.error("PWA registration failed", error),
      );
  };

  if (document.readyState === "complete") register();
  else window.addEventListener("load", register, { once: true });
}
