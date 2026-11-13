import { defineConfig } from "vitest/config"
import solid from "vite-plugin-solid"
import { VitePWA } from "vite-plugin-pwa"

export default defineConfig({
  plugins: [
    solid(),
    VitePWA({
      registerType: "autoUpdate",
      // Served by the server or auth proxy, not the cached app shell.
      workbox: { navigateFallbackDenylist: [/^\/authorize/, /^\/oauth2\//] },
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
  // Exact names, not a WHATFEATURE_ prefix: that would bundle the admin WHATFEATURE_TOKEN into the app.
  envPrefix: ["VITE_", "WHATFEATURE_URL", "WHATFEATURE_EVAL_TOKEN"],
  test: {
    include: ["src/**/*.test.ts", "server/**/*.test.ts"],
    environment: "node"
  }
})
