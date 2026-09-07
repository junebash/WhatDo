const CACHE_NAME = "whatdo-app-shell-v1";
const scopeURL = new URL(self.registration.scope);
const shellURL = new URL("./", scopeURL).href;
const shellFiles = [
  shellURL,
  new URL("manifest.webmanifest", scopeURL).href,
  new URL("icons/logomark.svg", scopeURL).href,
  new URL("icons/icon-192.png", scopeURL).href,
  new URL("icons/icon-512.png", scopeURL).href,
  new URL("icons/icon-maskable-512.png", scopeURL).href,
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    (async () => {
      const response = await fetch(shellURL, { cache: "reload" });
      if (!response.ok) throw new Error("Unable to cache app shell");
      const html = await response.clone().text();
      const assets = [
        ...html.matchAll(/(?:src|href)="(\/assets\/[^"?]+)"/g),
      ].map((match) => match[1]);
      const cache = await caches.open(CACHE_NAME);
      await cache.addAll([...shellFiles.slice(1), ...assets]);
      await cache.put(shellURL, response);
    })(),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((names) =>
        Promise.all(
          names
            .filter(
              (name) =>
                name.startsWith("whatdo-app-shell-") && name !== CACHE_NAME,
            )
            .map((name) => caches.delete(name)),
        ),
      )
      .then(() => self.clients.claim()),
  );
});

function isAppShellAsset(request, url) {
  const assetsPath = `${scopeURL.pathname}assets/`;
  return (
    url.origin === self.location.origin &&
    url.pathname.startsWith(assetsPath) &&
    ["script", "style", "font", "image"].includes(request.destination)
  );
}

self.addEventListener("fetch", (event) => {
  const { request } = event;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin || url.pathname.startsWith("/api/"))
    return;
  if (request.mode === "navigate" && url.pathname === scopeURL.pathname) {
    event.respondWith(
      caches
        .open(CACHE_NAME)
        .then(async (cache) => (await cache.match(shellURL)) || fetch(request)),
    );
    return;
  }

  if (!isAppShellAsset(request, url) && !shellFiles.includes(url.href)) return;
  event.respondWith(
    // Static same-origin files are identical across Origin headers (Vite sets Vary: Origin).
    caches.match(request, { ignoreVary: true }).then(
      (cached) =>
        cached ||
        fetch(request).then((response) => {
          if (response.ok) {
            const copy = response.clone();
            event.waitUntil(
              caches.open(CACHE_NAME).then((cache) => cache.put(request, copy)),
            );
          }
          return response;
        }),
    ),
  );
});
