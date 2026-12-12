# Install

Attic runs as one container. Files live as normal files in a folder you choose, so they
stay readable over SMB and in your NAS's own file manager.

## 1. Pick two folders

| Variable | Holds | Put it on |
| --- | --- | --- |
| `ATTIC_DATA` | Everyone's files, at `users/<username>/…` and `shared/<folder>/…` | Your main storage (an HDD array is fine) |
| `ATTIC_SYSTEM` | The index (SQLite), version history, uploads in progress, backups | An SSD share if you have one |

The container runs as `ATTIC_UID:ATTIC_GID` (default `1000:1000`). Use the user and group
your NAS accounts share, so files Attic writes stay editable over SMB.

## 2. Start the container

Copy [`deploy/compose.yml`](../deploy/compose.yml), set the two folders, then:

```bash
docker compose up -d
docker logs attic        # shows the setup token and the address to open
```

Attic uses host networking so it can announce `attic.local` over Bonjour. On Docker
Desktop, use the `ports:` block in the compose file instead.

### Synology DSM

DSM's own web interface already uses port 443. Set `ATTIC_HTTPS_PORT: 8443` in the compose
file. Make the two folders as shared folders first (for example `Attic` on the volume and
`AtticSystem` on an SSD volume) and run the container as a user in the `users` group.

### Unraid

Point `ATTIC_DATA` at a user share such as `/mnt/user/Attic` and `ATTIC_SYSTEM` at a cache
pool path such as `/mnt/cache/appdata/attic`. Unraid's default `nobody:users` is
`99:100`, so set `ATTIC_UID=99` and `ATTIC_GID=100`.

### Any Linux box

Any Docker host works. On Linux, the file watcher uses inotify; if `attic doctor` warns
about watches, raise `fs.inotify.max_user_watches` (for example to 524288).

## 3. Run the setup wizard

Open `http://<server-ip>:8080`. The wizard only answers on your home network, and asks for
the one-time setup token from the log (it lasts 24 hours; restart the container for a new
one). It then walks through:

1. **System check**: the data folder, extended attributes, free space and file watches.
2. **Storage**: the default quota per person, versions kept per file and days in the trash.
3. **Home network**: the server's name and its address at home.
4. **Owner account**: username, password and an authenticator code.
5. **Remote access**: home only, Cloudflare Tunnel, Tailscale, or your own proxy. See
   [Remote access](remote-access.md).
6. **Email**, **features** (web browsing, public links, AI assistants), and **invites** for
   the rest of the family.

When it finishes, download `settings.json` from the last page and keep it with your
backups. To run the wizard again later, use `attic setup reset` (see
[Backups and the CLI](backups.md)).
