# Install

Attic runs as one container with one folder. Files live in it as normal files, so they
stay readable over SMB and in your NAS's own file manager.

## Install with one command

[`deploy/install.sh`](../deploy/install.sh) does steps 1 and 2 below, then reads the setup
token from the log for step 3. It's plain `sh`, so it runs on Synology DSM as it is. Sign in
to your NAS over SSH and run:

```bash
curl -fsSL https://raw.githubusercontent.com/anthonycastelli/attic-server/main/deploy/install.sh -o attic-install.sh && sudo sh attic-install.sh
```

Running Attic on a Mac, like a Mac mini? See [Mac mini](#mac-mini) below.

Have the repo cloned on your Mac instead? Copy the script over and run it in one go, from
the `Server` folder (use your NAS's name in place of `nas`):

```bash
ssh nas 'cat > /tmp/attic-install.sh' < deploy/install.sh && ssh -t nas sudo sh /tmp/attic-install.sh
```

It asks for each setting, offering a default you can keep with Return:

| Setting | Flag | Default |
| --- | --- | --- |
| Files folder | `--data DIR` | `/volume1/Attic`; on a Mac, `Attic` on the first external drive |
| User and group Attic runs as | `--uid N`, `--gid N` | yours (the folder's owner, if it exists), like 1026 and 100 on Synology |
| Time zone | `--tz ZONE` | the NAS's |
| Container name | `--name NAME` | `attic` |
| Image tag or version | `--tag TAG` | `latest` |
| HTTPS port, on a Mac only | `--https-port N` | 443, or 8443 if 443 is taken |

`--yes` takes the flags and defaults without asking, and `--dry-run` shows each step and
the `docker run` command without changing anything. Then it makes the folder (owned by that
user) if it's new, pulls the image, starts the container with host networking and
`--restart unless-stopped`, waits for it, and prints the setup address from the log (with
the NAS's name and IP filled in), the setup token and when it expires. A fresh install
starts on `http://<nas>:8080/setup`, and the box also shows the HTTPS address the wizard
moves to after its Network step (port 8443 on Synology, since DSM has 443), where it offers
Attic's certificate to trust at `/attic-root.crt`.

It never changes an existing install. If the container already exists it stops and points
to `upgrade.sh` (see [Upgrade](upgrade.md)). A folder that already holds Attic's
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
`nas.local`, which the NAS already announces) and can serve HTTPS for it. Once HTTPS
is set up, Attic also announces itself as a Bonjour service (`_attic._tcp`) pointing at
that name, which is how the apps find it without an address. It answers only questions
about Attic and shares UDP port 5353 with the NAS's own responder (avahi on DSM), on the
home network's interfaces only. To check it from a Mac, run `dns-sd -B _attic._tcp`; on
Linux, `avahi-browse -r _attic._tcp`.

On Docker Desktop, map ports instead (`-p 8080:8080 -p 8443:8443 -e ATTIC_HTTPS_PORT=8443`).
Use the same port on both sides: Attic puts `ATTIC_HTTPS_PORT` in the addresses it gives
the apps. Bonjour doesn't reach a container without host networking, so the apps won't list
the server: type its address in them instead.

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

### Mac mini

A Mac that stays on, like a Mac mini, works as the server through Docker Desktop. Files can
live on an external drive.

1. Install [Docker Desktop for Mac](https://www.docker.com/products/docker-desktop/) and
   open it once.
2. Plug in the drive for your files and format it as **APFS** in Disk Utility. Attic keeps
   file IDs in extended attributes, which exFAT and FAT drives can't hold, and it needs a
   drive attached to the Mac, not a network share. The installer checks both.
3. Run the installer **without sudo** (Docker Desktop runs as you):

   ```bash
   curl -fsSL https://raw.githubusercontent.com/anthonycastelli/attic-server/main/deploy/install.sh -o attic-install.sh && sh attic-install.sh
   ```

   It suggests `Attic` on the first external drive (or `~/Attic` if there's none), so press
   Return or type another folder, like `/Volumes/Storage/Attic`. Pass `--data` to skip the
   question.

On a Mac the installer starts the container differently from a NAS:

- It maps ports 8080 and 443 instead of using host networking, which doesn't reach the
  network from Docker Desktop. If something on the Mac already has 443, it uses 8443;
  `--https-port` picks another.
- It names the container after the Mac's own Bonjour name (System Settings > General >
  Sharing > Local hostname), so the wizard's Home network step offers `<your-mac>.local`.
- It runs as you, so the files stay yours in Finder.

Then keep the Mac ready to serve:

- **Start on its own.** In Docker Desktop's Settings > General, turn on "Start Docker
  Desktop when you sign in", and set the Mac to sign in on its own after a restart (System
  Settings > Users & Groups > Automatically log in as). Attic's container restarts with
  Docker.
- **Don't sleep.** In System Settings > Energy, turn on "Prevent automatic sleeping when the
  display is off" and "Start up automatically after a power failure".
- **Keep the drive plugged in.** If the drive mounts after Docker starts, Attic may be
  stopped after a restart; `docker start attic` brings it back.

Some things work differently than on a NAS:

- **No Bonjour.** The apps won't list the server on their own: type `<your-mac>.local` in
  them.
- **Changes made in Finder on the Mac itself are picked up late.** Docker Desktop doesn't
  pass file events into its Linux VM, so Attic finds them at its next scan rather than at
  once. Changes made through the apps or the web are seen right away.
- **Drive access.** Docker Desktop shares `/Users` and `/Volumes` by default. If you've
  changed that, add the drive in Settings > Resources > File sharing.

Upgrades work the same way, without sudo: `sh upgrade.sh`.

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

## 4. Next steps

- Install the apps and sign in: [Apps](apps.md).
- Reach Attic away from home: [Remote access](remote-access.md).
- Keep it up to date: [Upgrade](upgrade.md).
