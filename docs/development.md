# Development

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

The tests run against an in-memory index and a temporary data folder. Cloudflare
provisioning is tested with a fake API client; nothing in the tests reaches the internet.

## Continuous integration

`.github/workflows/server.yml` tests the server and AtticAPI on Linux, then builds and pushes the
image to GitHub Packages as `latest`, its commit, and the version you give. Nothing runs on push:
start it from the Actions tab (Test and Publish the Server › Run workflow), or with

```bash
gh workflow run server.yml -R anthonycastelli/attic-server -f version=0.1.0
```

Pass `-f publish=false` to run the tests alone. AtticAPI is a private repo, and a workflow's own token can't read other
repos, so the workflow checks it out with a read-only deploy key:

1. Make a key pair: `ssh-keygen -t ed25519 -N "" -C attic-server-ci -f attic-api-ci`
2. In attic-api › Settings › Deploy keys, add `attic-api-ci.pub` with write access off.
3. In attic-server › Settings › Secrets and variables › Actions, add `attic-api-ci` (the private
   key) as `ATTIC_API_DEPLOY_KEY`, then delete both files.
