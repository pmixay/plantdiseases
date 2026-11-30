import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

// The built bundle is committed to ../admin_panel and served by
// server/routes_admin_panel.py under /admin/ with a strict CSP, so the build
// must emit no inline script or style and must be reproducible (CI rebuilds
// and diffs it).
export default defineConfig({
  base: "/admin/",
  plugins: [react()],
  build: {
    outDir: "../admin_panel",
    emptyOutDir: true,
    assetsDir: "assets",
    assetsInlineLimit: 0,
    cssCodeSplit: false,
    sourcemap: false,
    modulePreload: { polyfill: false },
    target: "es2022",
  },
  server: {
    port: 5173,
    proxy: {
      "/api": { target: process.env.PD_API ?? "http://127.0.0.1:8000", changeOrigin: false },
      "/id": { target: process.env.PD_ACCOUNT ?? "http://127.0.0.1:18001", changeOrigin: false, rewrite: (p) => p.replace(/^\/id/, "") },
      "/admin/config.json": { target: process.env.PD_API ?? "http://127.0.0.1:8000", changeOrigin: false },
    },
  },
});
