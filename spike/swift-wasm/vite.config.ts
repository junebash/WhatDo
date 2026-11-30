// Standalone so the spike never lands in the app's bundle or PWA precache. Build: npx vite build -c spike/swift-wasm/vite.config.ts
import { defineConfig } from "vite"

export default defineConfig({
  root: `${import.meta.dirname}/web`,
  build: { outDir: `${import.meta.dirname}/dist`, emptyOutDir: true, target: "es2022" },
  preview: { host: true }
})
