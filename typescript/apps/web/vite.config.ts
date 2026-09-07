import react from "@vitejs/plugin-react";
import { readFileSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { defineConfig } from "vite";

let port = "8080";
try {
  port = readFileSync(
    new URL("../../../.amp/runtime/swift-port", import.meta.url),
    "utf8",
  ).trim();
} catch {
  /* Outside an orb: API_BASE_URL or native default. */
}
const proxy = {
  "/api": {
    target: process.env.API_BASE_URL ?? `http://127.0.0.1:${port}`,
    rewrite: (path: string) => path.replace(/^\/api/, ""),
  },
};
export default defineConfig({
  plugins: [
    react(),
    {
      name: "version-offline-shell",
      apply: "build",
      closeBundle() {
        const worker = readFileSync("dist/sw.js", "utf8");
        const version = createHash("sha256")
          .update(readFileSync("dist/index.html"))
          .update(worker)
          .digest("hex")
          .slice(0, 16);
        writeFileSync(
          "dist/sw.js",
          worker.replace("whatdo-app-shell-v1", `whatdo-app-shell-${version}`),
        );
      },
    },
  ],
  // Amp portals use randomized subdomains; without this Vite blocks every orb preview.
  server: { proxy, allowedHosts: [".onamp.dev"] },
  preview: { proxy },
});
