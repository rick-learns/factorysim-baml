import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  // Relative asset paths so the build works from any static host subpath.
  base: "./",
  // Keep @boundaryml/baml-bridge-web out of Vite pre-bundling so its relative
  // WASM asset URL (`bridge_web_core_bg.wasm`) resolves cleanly in dev and build.
  optimizeDeps: {
    exclude: ["@boundaryml/baml-bridge-web"],
  },
  build: {
    target: "esnext",
  },
  // The bundled template lives in ../fixtures, shared with the BAML tests.
  server: { fs: { allow: [".."] } },
});
