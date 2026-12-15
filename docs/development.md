# Development

## Get the code

The server needs the shared API models checked out beside it. Clone all three repos into
one folder, under these folder names (the packages refer to `../AtticAPI`, and the Docker
build copies `AtticAPI/` and `Server/`):

```bash
mkdir Attic && cd Attic
git clone https://github.com/anthonycastelli/attic-api.git AtticAPI
git clone https://github.com/anthonycastelli/attic-server.git Server
git clone https://github.com/anthonycastelli/attic-app.git Apple
```

Build the image from the `Attic` folder, which holds both:

```bash
docker build -f Server/Dockerfile -t attic .
```

The Mac and iPhone app has its own build notes in the
[attic-app README](https://github.com/anthonycastelli/attic-app#build).

## Layout

| Path | What lives there |
| --- | --- |
| `Sources/AtticServer/` | The server: `App`, `API`, `Auth`, `Store`, `Watcher`, `Sync`, `Share`, `Web`, `MCP` (with OAuth), `Setup`, `Commands`, `Jobs`, `Helpers`, `Dev` |
| `Sources/attic/` | The `attic` binary (`serve`, `doctor`, `backup`, `restore`, `setup reset`) |
| `Sources/AtticServer/WebAPI/` | The JSON endpoints only the web app uses, under `/api/v1/web`, one controller per area |
| `web/` | The web app: React, TypeScript and React Router, built with Vite. See [web/README.md](../web/README.md) |
| `Resources/Web/` | The web app's build (not committed). The server serves it, and answers any other page address with its `index.html` |
| `Resources/Public/` | Logos, icons and the link-preview card, served as they are and used by the server to draw share pictures |
| `deploy/` | Compose files for production and local development, the container start script, `install.sh` and `upgrade.sh` |
| `Tools/` | Dev stack scripts |
| `docs/` | These guides, with their screenshots and images |

## Dev mode

```bash
swift run attic serve --dev
```

Dev mode keeps everything in a throwaway folder (`ATTIC_DEV_ROOT`, by default in the temp
folder) and an in-memory index, and starts fresh each time with a seeded family:

| Username | Role |
| --- | --- |
| `alex` | Owner |
| `jordan` | Admin |
| `riley`, `june` | Members |

Every account's password is `attic-dev-password`. The seed also makes files, a shared
folder ("Family Photos"), a public link on "Lake House 2026" and a password link on
"Taxes" (password `boathouse`). Open `http://127.0.0.1:8080/_dev` for the list with links.

Variables dev mode reads:

| Variable | Default |
| --- | --- |
| `ATTIC_DEV_ROOT` | `$TMPDIR/attic-dev` |
| `ATTIC_HTTP_PORT` | `8080` |
| `ATTIC_HTTP_HOST` | `127.0.0.1` |
| `ATTIC_WATCHER` | off |
| `ATTIC_DEV_SETUP` | off. `1` skips the seeded data and starts in the setup wizard |

### The web app

The server is only the API; the browser UI is the React app in `web/`. Work on it with
Vite's dev server beside `swift run attic serve --dev`:

```bash
cd web
npm install
npm run dev
```

Open `http://localhost:5173`. Vite reloads as you edit and sends the API, downloads and
sign-in callbacks to the server on `:8080` (`ATTIC_SERVER` points it elsewhere). To have the
server serve the app itself, as the image does, run `npm run build` once: it writes
`Resources/Web`.

The Mac and iOS apps can sign in to a dev server at `http://127.0.0.1:8080`. The iOS
Simulator reaches the Mac's localhost directly.

## Docker dev stack

`Tools/dev-up.sh` builds the image and starts Attic in dev mode with a Samba server
sharing alex's folder at `smb://localhost:1445/Attic`, with the file watcher on, so you can
test edits made outside the apps. `Tools/dev-down.sh` stops it; `Tools/dev-reset.sh` also
deletes its folder.

## Tests

```bash
swift test
```

The web app has no unit tests yet; `npm run build` in `web/` type-checks it, and CI runs
that on every push.

The tests run against an in-memory index and a temporary data folder. Cloudflare
provisioning is tested with a fake API client; nothing in the tests reaches the internet.

## Continuous integration

`.github/workflows/server.yml` runs the server's and AtticAPI's tests on Linux on every push
to `main`, so a Linux-only break shows up right away; to check before you push, run
`Tools/linux-test.sh` (same image, in Docker). A release doesn't test again: it checks that
its commit's push run passed (waiting if it's still going), then builds and pushes the image
to GitHub Packages as `latest`, its commit, and the version you give. Publishing never
happens on push: start it from the Actions tab (Test and Publish the Server › Run workflow), or with

```bash
gh workflow run server.yml -R anthonycastelli/attic-server -f version=0.1.7
```

Pass `-f publish=false` to run the tests alone. AtticAPI is a private repo, and a workflow's own token can't read other
repos, so the workflow checks it out with a read-only deploy key:

1. Make a key pair: `ssh-keygen -t ed25519 -N "" -C attic-server-ci -f attic-api-ci`
2. In attic-api › Settings › Deploy keys, add `attic-api-ci.pub` with write access off.
3. In attic-server › Settings › Secrets and variables › Actions, add `attic-api-ci` (the private
   key) as `ATTIC_API_DEPLOY_KEY`, then delete both files.

## Releasing

Every fix and feature gets a line in [CHANGELOG.md](../CHANGELOG.md) under **Unreleased**, in
the same commit as the change, grouped as Added, Changed, Fixed or Removed. Write it for
someone running Attic, not for the code: what they'll see, not which file moved.

To release a version:

0. Make sure `main`'s latest push run of the workflow is green. A Mac build doesn't show
   Linux-only errors; `Tools/linux-test.sh` does, before you push.
1. In CHANGELOG.md, rename `## [Unreleased]` to `## [0.1.7] - YYYY-MM-DD`, add a fresh empty
   `## [Unreleased]` above it, and update the compare links at the bottom.
2. Commit that as `Release 0.1.7` and push it to `main`.
3. Run the workflow with that version (above).

The workflow stops in its first minute if CHANGELOG.md has no section for the version. Once
the image is published it tags the commit `v0.1.7` as an annotated tag whose message is that
section, and publishes a GitHub release with the same notes, so `git tag -n99 v0.1.7`, the
Releases page and the changelog all say the same thing.
