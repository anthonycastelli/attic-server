# Attic web app

The browser UI: React, TypeScript and React Router, built with Vite. The Swift server is
only the API; it serves this app's build (`Resources/Web`) and sends every page address it
doesn't answer itself to `index.html`.

## Running it

```bash
cd web && npm install
npm run dev          # http://localhost:5173, talking to the server on :8080
```

Start the server beside it with `swift run attic serve --dev` (set `ATTIC_SERVER` if it isn't
on `http://127.0.0.1:8080`). `npm run build` writes `../Resources/Web`, which the server
serves itself; the Docker image builds it in its own stage.

## Layout

- `src/lib/`: the API client (`api.ts`), the session, formatting, passkeys, small hooks.
- `src/components/`: the shell (sidebar and top bar), `Modal`, confirm/alert/text prompts
  (`useDialogs`), toasts (`useToast`), icons.
- `src/areas/<area>/`: one folder per part of the app (auth, files, share, admin, setup).
  Each exports its pages from `routes.tsx` as `AreaRoutes`: `shell` (signed-in, in the
  sidebar), `admin`, `signedIn` (signed-in, standing alone) and `open` (anyone).
- `src/styles/`: the stylesheets, unchanged from the server-rendered pages.

## Conventions

- Data comes from `/api/v1`. The apps' endpoints are used where they already fit; anything
  only the web needs lives under `/api/v1/web/...` (`Sources/AtticServer/WebAPI/`).
- Creating and inviting (a new person, an invite, a link) opens a `Modal` over the page,
  not a route of its own. Routes are for real places: a folder, a person, a settings page.
- Pages that need link-preview tags (share links) get them from the server: see
  `SPA.HeadProvider` in `Sources/AtticServer/Web/SPA.swift`.
