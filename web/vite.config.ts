import react from "@vitejs/plugin-react";
import { defineConfig } from "vite";

// The Swift server (`swift run attic serve --dev`) answers everything that isn't the app
// itself: the API, file bytes, share downloads, sign-in callbacks and the OAuth endpoints.
const server = process.env.ATTIC_SERVER ?? "http://127.0.0.1:8080";
const serverPaths = [
  "/api", "/auth", "/.well-known", "/mcp", "/download", "/view", "/thumb", "/peaks",
  "/preview.jpg", "/s/", "/_dev",
];

// The same, matched by pattern: a share link's bytes and a file request's uploads under
// `/files/<token>/` (the link's page itself is the app's), and the OAuth endpoints except the
// consent page the app draws.
const serverPatterns = [
  "^/files/[^/]+/(download|view|thumb|peaks|zip|uploads|preview\\.jpg)(/|$|\\?)",
  "^/files/[^/]+/i/[^/]+/preview\\.jpg",
  "^/oauth/(?!consent)",
];

// Pages the app draws share their address with routes that only take a POST (passkeys);
// those GETs stay with Vite.
const postOnlyPaths = ["/login/passkey", "/account/passkeys"];

export default defineConfig({
  plugins: [react()],
  // The logos, icons and the link card stay in Resources/Public: the server draws share
  // pictures from them too. Vapor serves them in production; Vite does in development.
  publicDir: "../Resources/Public",
  build: {
    outDir: "../Resources/Web",
    emptyOutDir: true,
    copyPublicDir: false,
    // React and the other libraries in a chunk of their own: they change less often than
    // the app, so browsers keep them cached across updates, and neither chunk passes
    // Vite's 500 kB warning.
    rolldownOptions: {
      output: {
        codeSplitting: {
          groups: [{ name: "vendor", test: /node_modules/ }],
        },
      },
    },
  },
  server: {
    port: 5173,
    proxy: {
      ...Object.fromEntries([...serverPaths, ...serverPatterns].map((path) => [path, { target: server, changeOrigin: false }])),
      ...Object.fromEntries(postOnlyPaths.map((path) => [path, {
        target: server,
        changeOrigin: false,
        bypass: (req: { method?: string; url?: string }) => (req.method === "GET" ? req.url : undefined),
      }])),
    },
  },
});
