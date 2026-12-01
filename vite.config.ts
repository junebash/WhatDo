import { defineConfig } from "vitest/config"
import solid from "vite-plugin-solid"
import { VitePWA } from "vite-plugin-pwa"

export default defineConfig({
  plugins: [
    solid(),
    VitePWA({
      registerType: "autoUpdate",
      workbox: {
        // The defaults plus the Swift core (src/core/whatdo-core.wasm), which the app can't start without offline.
        globPatterns: ["**/*.{js,css,html,wasm}"],
        // Online, pages come from the browser's own preload request, which the Amp box treats as a page load and
        // adds its feedback widget to; the precached index.html never has it. Offline or slow, this build's precached
        // shell. Pages are never stored: a stored page is a deploy's, and loads a bundle a later deploy removed.
        navigationPreload: true,
        navigateFallback: null,
        // Or the precache would answer "/" (the installed app's start_url) with index.html first.
        directoryIndex: null,
        runtimeCaching: [{
          // /authorize and /oauth2/ are served by the server or auth proxy, never the app shell.
          urlPattern: ({ request, url }) =>
            request.mode === "navigate" && !/^\/(authorize|oauth2\/)/.test(url.pathname),
          handler: "NetworkFirst",
          options: {
            cacheName: "pages",
            networkTimeoutSeconds: 3,
            precacheFallback: { fallbackURL: "index.html" },
            plugins: [{
              cacheWillUpdate: async () => null,
              // A page from the browser's HTTP cache (the preload honours it) can be an earlier deploy's, whose bundle
              // is gone: Bun sent index.html with no Cache-Control, so browsers keep it a while by heuristic. A page
              // whose bundle this build didn't precache gets this build's shell instead.
              handlerWillRespond: async ({ response }) => {
                if (!response?.headers.get("content-type")?.includes("html")) return response
                const bundle = (await response.clone().text()).match(/src="(\/assets\/index-[^"]+\.js)"/)?.[1]
                if (bundle === undefined || await caches.match(bundle)) return response
                return (await caches.match("/index.html", { ignoreSearch: true })) ?? response
              }
            }]
          }
        }]
      },
      includeAssets: ["favicon.svg", "apple-touch-icon-180x180.png"],
      manifest: {
        name: "WhatDo",
        short_name: "WhatDo",
        description: "Plan today. Defer the rest.",
        theme_color: "#1f6f5c",
        background_color: "#faf9f6",
        display: "standalone",
        start_url: "/",
        icons: [
          { src: "pwa-64x64.png", sizes: "64x64", type: "image/png" },
          { src: "pwa-192x192.png", sizes: "192x192", type: "image/png" },
          { src: "pwa-512x512.png", sizes: "512x512", type: "image/png" },
          { src: "maskable-icon-512x512.png", sizes: "512x512", type: "image/png", purpose: "maskable" }
        ],
        // Android and desktop Chrome/Edge list it on the app icon's menu; iOS has no manifest shortcuts.
        shortcuts: [
          {
            name: "Capture a task",
            short_name: "Capture",
            url: "/?capture",
            icons: [{ src: "pwa-192x192.png", sizes: "192x192", type: "image/png" }]
          }
        ]
      }
    })
  ],
  // The dev server sends the app as one bundle instead of a request per module, which is what makes a page
  // load slow over a link with latency. Only `vite` reads this; `vite build` is unaffected.
  experimental: { bundledDev: true },
  // `npm run server` serves sync on :3000; the dev server forwards to it.
  server: { proxy: { "/sync": { target: "ws://localhost:3000", ws: true } } },
  test: {
    include: ["src/**/*.test.ts", "server/**/*.test.ts"],
    environment: "node"
  }
})
