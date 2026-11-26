import react from "@vitejs/plugin-react";
import { defineConfig } from "vitest/config";
import { mockApiPlugin } from "./mock/mockApi.ts";

// Dev: /api is proxied to the server on :8787. A dev-only mock answers instead when that server is
// down (MOCK_API=auto, the default), always (MOCK_API=1) or never (MOCK_API=0). The mock is not
// part of the production build.
// API_TARGET overrides where /api goes (default: the server on :8787).
const apiTarget = process.env.API_TARGET ?? "http://127.0.0.1:8787";

export default defineConfig(({ command }) => ({
  plugins: [react(), ...(command === "serve" && !process.env.VITEST ? [mockApiPlugin(process.env.MOCK_API, apiTarget)] : [])],
  server: {
    host: true,
    port: 5173,
    proxy: {
      "/api": { target: apiTarget, changeOrigin: false },
    },
  },
  preview: {
    proxy: {
      "/api": { target: apiTarget, changeOrigin: false },
    },
  },
  build: {
    outDir: "dist",
    emptyOutDir: true,
    sourcemap: true,
  },
  test: {
    environment: "node",
    include: ["src/**/*.test.ts", "src/**/*.test.tsx"],
  },
}));
