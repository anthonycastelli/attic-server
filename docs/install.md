# Install

Attic runs as one container with one folder. Files live in it as normal files, so they
stay readable over SMB and in your NAS's own file manager.

## Install with one command

`deploy/install.sh` does steps 1 and 2 below, then reads the setup token from the log for
step 3. It's plain `sh`, so it runs on Synology DSM as it is, and asks `sudo` for root itself.
From the `Server` folder on your Mac (use your NAS's name in place of `intersect`):

```bash
ssh intersect 'cat > /tmp/attic-install.sh' < deploy/install.sh && ssh -t intersect sudo sh /tmp/attic-install.sh
```

The repository is private, so the NAS can't fetch the script from GitHub itself; this copies
it over SSH first. It asks for each setting, offering a default you can keep with Return:

| Setting | Flag | Default |
| --- | --- | --- |
| Files folder | `--data DIR` | `/volume1/Attic` |
| User and group Attic runs as | `--uid N`, `--gid N` | yours (the folder's owner, if it exists), like 1026 and 100 on Synology |
| Time zone | `--tz ZONE` | the NAS's |
| Container name | `--name NAME` | `attic` |
| Image tag or version | `--tag TAG` | `latest` |

`--yes` takes the flags and defaults without asking, and `--dry-run` shows each step and
the `docker run` command without changing anything. Then it makes the folder (owned by that
user) if it's new, pulls the image, starts the container with host networking and
`--restart unless-stopped`, waits for it, and prints the setup address from the log (with
the NAS's name and IP filled in), the setup token and when it expires. A fresh install
starts on `http://<nas>:8080/setup`, and the box also shows the HTTPS address the wizard
moves to after its Network step (port 8443 on Synology, since DSM has 443), where it offers
Attic's certificate to trust at `/attic-root.crt`.

It never changes an existing install. If the container already exists it stops and points
to `upgrade.sh` (see [Upgrading](#4-upgrading)). A folder that already holds Attic's
`.attic` from an earlier install is used as it is, and the script says so; with no token to
show, it prints the address to sign in at instead.

## 1. Pick a folder

Make a shared folder for Attic, such as `Attic` on your main volume. Everyone's files go
in it, at `users/<username>/…` and `shared/<folder>/…`, along with a hidden `.attic` folder
for the index, version history and trash. That's the only thing to choose:

- Attic runs as the user who owns the folder, so files it writes stay editable over SMB.
  Make the folder as the NAS user your family's accounts share files with.
- The setup wizard picks the HTTPS port: 443, or 8443 if your NAS's own web interface
  already uses 443 (Synology DSM does).

## 2. Start the container

```bash
docker run -d --name attic --network host --restart unless-stopped \
  -v /volume1/Attic:/data -e ATTIC_DATA_HOST_PATH=/volume1/Attic \
  ghcr.io/anthonycastelli/attic
docker logs attic        # shows the setup token and the address to open
```

Use your folder's path in both places. `ATTIC_DATA_HOST_PATH` only lets the wizard show
where your files are; leave it out and everything still works. Prefer Compose? Copy
[`deploy/compose.yml`](../deploy/compose.yml), set `ATTIC_DATA`, and `docker compose up -d`.

Attic uses host networking so it shares the NAS's own name on your network (like
`intersect.local`, which the NAS already announces) and can serve HTTPS for it. Once HTTPS
is set up, Attic also announces itself as a Bonjour service (`_attic._tcp`) pointing at
that name, which is how the apps find it without an address. It answers only questions
about Attic and shares UDP port 5353 with the NAS's own responder (avahi on DSM), on the
home network's interfaces only. To check it from a Mac, run `dns-sd -B _attic._tcp`; on
Linux, `avahi-browse -r _attic._tcp`.

On Docker Desktop, map ports instead (`-p 8080:8080 -p 443:8443 -e ATTIC_HTTPS_PORT=8443`).
Bonjour doesn't reach a container without host networking, so the apps won't list the
server: type its address in them instead.

### Optional settings

| Setting | Does |
| --- | --- |
| `-v /volume2/AtticSystem:/system` | Keeps the index on a separate (SSD) folder instead of inside `.attic` |
| `ATTIC_UID`, `ATTIC_GID` | Runs as this user and group instead of the folder's owner |
| `ATTIC_HTTPS_PORT` | Serves HTTPS on this port inside the container, for port mapping |

### Synology DSM

In Container Manager, open Registry, download `ghcr.io/anthonycastelli/attic`, then create
a container from it: turn on "Use the same network as Docker Host" and map your `Attic`
shared folder to `/data`. Attic picks 8443 for HTTPS because DSM has 443.

### Unraid

Map a user share such as `/mnt/user/Attic` to `/data`. To keep the index on the cache
pool, also map `/mnt/cache/appdata/attic` to `/system`.

### Any Linux box

Any Docker host works. On Linux, the file watcher uses inotify; if `attic doctor` warns
about watches, raise `fs.inotify.max_user_watches` (for example to 524288).

## 3. Run the setup wizard

Moving Attic from another NAS? Don't finish the wizard: copy the files over and choose
**Unlock and restore from another NAS** on its first page. See [Moving to another NAS](moving.md).

Open `http://<server-ip>:8080`. The wizard only answers on your home network, and asks for
the one-time setup token from the log (it lasts 24 hours; restart the container for a new
one). It then walks through:

1. **System check**: the files and system folders, extended attributes, free space and file watches.
2. **Storage**: the default quota per person, versions kept per file and days in the trash.
3. **Home network**: the server's address at home and its HTTPS port.
4. **Owner account**: username, password and an authenticator code.
5. **Remote access**: home only, Cloudflare Tunnel, Tailscale, or your own proxy. See
   [Remote access](remote-access.md).
6. **Email**, **features** (web browsing, public links, AI assistants), and **invites** for
   the rest of the family.

When it finishes, download `settings.json` from the last page and keep it with your
backups. To run the wizard again later, use `attic setup reset` (see
[Backups and the CLI](backups.md)).

## 4. Upgrading

`deploy/upgrade.sh` upgrades the running container in one step. It's plain `sh`, so it runs
on Synology DSM as it is, and it asks `sudo` for root itself. From the `Server` folder on
your Mac (use your NAS's name in place of `intersect`):

```bash
ssh intersect 'cat > /tmp/attic-upgrade.sh' < deploy/upgrade.sh && ssh -t intersect sudo sh /tmp/attic-upgrade.sh
```

The repository is private, so the NAS can't fetch the script from GitHub itself; this copies
it over SSH first. Already on the NAS? `sudo sh attic-upgrade.sh` there does the same.

What it does:

1. Reads the running version from the health check and finds the newest release: the
   version label of the `latest` image (it pulls that image to read it), or the newest
   `v*` tag on GitHub when `GITHUB_TOKEN` is set. If they match, it stops there.
2. Pulls the new image while Attic keeps running.
3. Stops Attic and copies its `.attic` folder (index, version history and trash; not
   uploads in progress) to `.attic/upgrade-backups/<time>-<from>-to-<to>`, plus the
   `/system` folder if you mounted one. On Btrfs it clones the files, so this is quick.
4. Recreates the container from `docker inspect` with the same name, environment, folders,
   network, user, restart policy and labels, on the new version's image.
5. Waits for the health check to report the new version. If it doesn't within three
   minutes, it puts back the index from step 3 and the old container, and starts it. The
   failed container is kept as `attic-failed-<version>` so you can read its log.

| Option | Does |
| --- | --- |
| `0.1.3` | Installs this version instead of the newest |
| `--dry-run` | Shows each step and the new container's settings; changes nothing |
| `--name NAME` | Upgrades a container with another name than `attic` |
| `--backup-dir DIR` | Puts the backup somewhere else, such as another volume |
| `--timeout SECS` | Waits this long for the new version to be healthy |
| `--force` | Reinstalls the same version, or installs an older one |
| `--keep-images` | Leaves Attic's older images on the NAS; by default they're removed once the new version is healthy |

The image on `ghcr.io` is private too: if the pull fails, sign the NAS in once with
`sudo docker login ghcr.io` and a GitHub token that can read packages. Delete old backups
once you're happy with an upgrade; the script prints the path.
