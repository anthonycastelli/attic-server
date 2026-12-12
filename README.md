# Attic server

The Attic sync server: a Swift app on Vapor with a SQLite index, serving the REST API for
the Mac and iOS apps, the web file browser, share pages, the admin console, the setup
wizard and an MCP endpoint. It runs in one Docker container on any home server or NAS.

Files stay normal files on disk (`/data/users/<username>/…`), so they remain browsable
and editable over SMB. A file watcher keeps the index in step with changes made outside
the apps.

<p align="center">
  <img src="docs/screenshots/web-browse.png" alt="The web file browser in grid view" width="49%">
  <img src="docs/screenshots/web-video-dark.png" alt="A video playing in the viewer, in dark mode" width="49%">
</p>
<p align="center">
  <img src="docs/screenshots/web-markdown.png" alt="A Markdown file shown rendered, with its details" width="49%">
  <img src="docs/screenshots/web-admin-people.png" alt="The admin console's People list with quota bars" width="49%">
</p>

The web pages preview photos, video, audio, PDFs, text and Markdown, with a player that
supports Picture in Picture. The iPhone and Mac apps are in
[attic-app](https://github.com/anthonycastelli/attic-app).

## Repositories

This repo expects the shared API models checked out beside it:

```
Attic/
  AtticAPI/   attic-api: shared Codable models
  Server/     attic-server: this repo
  Apple/      attic-app: the Mac and iOS apps
```

Clone all three into one folder, under these folder names (the packages refer to
`../AtticAPI`, and the Docker build copies `AtticAPI/` and `Server/`):

```bash
mkdir Attic && cd Attic
git clone https://github.com/anthonycastelli/attic-api.git AtticAPI
git clone https://github.com/anthonycastelli/attic-server.git Server
git clone https://github.com/anthonycastelli/attic-app.git Apple
```

## Install (about 15 minutes)

1. Start the container with the folder your files should live in:

   ```bash
   docker run -d --name attic --network host --restart unless-stopped \
     -v /volume1/Attic:/data -e ATTIC_DATA_HOST_PATH=/volume1/Attic \
     ghcr.io/anthonycastelli/attic
   ```

   Or use [`deploy/compose.yml`](deploy/compose.yml). Attic runs as the folder's owner, keeps
   its index inside it, and finds a free HTTPS port; there's nothing else to set.
2. Open `http://<server-ip>:8080`. The one-time setup token is in `docker logs attic`.

The full guide, with Synology and Unraid notes, is in [docs/install.md](docs/install.md).

## Develop

```bash
swift run attic serve --dev      # seeded family, files and links: http://127.0.0.1:8080/_dev
swift test
```

`Tools/dev-up.sh` runs the full stack in Docker (Attic plus a Samba server sharing the
same folder) in a throwaway folder; `Tools/dev-down.sh` and `Tools/dev-reset.sh` stop it.

Build the image from the folder that holds both repos:

```bash
docker build -f Server/Dockerfile -t attic .
```

## Layout

| Path | What lives there |
| --- | --- |
| `Sources/AtticServer/` | The server: `App`, `API`, `Auth`, `Store`, `Watcher`, `Sync`, `Share`, `Web`, `MCP` (with OAuth), `Setup`, `Commands`, `Jobs`, `Helpers`, `Dev` |
| `Sources/attic/` | The `attic` binary (`serve`, `doctor`, `backup`, `restore`, `setup reset`) |
| `Resources/Views/` | Leaf templates for setup, share pages, the file browser, admin and account |
| `Resources/Public/` | CSS and scripts |
| `deploy/` | Compose files for production and local development |
| `Tools/` | Dev stack scripts |
| `docs/` | Install, remote access, apps, Google and Apple sign-in, AI assistants, backups and development guides |

## License

Not chosen yet. The build plan suggests AGPL-3.0, which keeps hosted modifications open;
add a `LICENSE` file before publishing.
