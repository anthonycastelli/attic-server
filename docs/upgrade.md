# Upgrade

Upgrading replaces the Attic container with a newer image. Your files are never touched:
they stay where they are, and the index, version history and trash in the hidden `.attic`
folder are backed up before anything changes.

## Update from the web app

Attic checks GitHub for a new release when it starts and every six hours. When there is
one, admins see a banner in the web app's sidebar, and the Mac and iPhone apps say so.
**Server › Update** shows the release notes and, if you allow it, installs the update for
you: no SSH needed.

To allow it, share Docker's socket with Attic's container and recreate it. If you set
Attic up with `install.sh` (or any `docker run`), run the upgrade script below with
`--docker-socket` over SSH. It adds the socket, and upgrades to the newest release if
there's one, with the same backup and rollback:

```bash
curl -fsSL https://raw.githubusercontent.com/anthonycastelli/attic-server/main/deploy/upgrade.sh -o attic-upgrade.sh && sudo sh attic-upgrade.sh --docker-socket
```

With Docker Compose, add this under `volumes:` in `compose.yml` instead, then run
`docker compose up -d`:

```yaml
      - /var/run/docker.sock:/var/run/docker.sock
```

Not sure which you have? `sudo docker inspect attic --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}'`
prints your compose file, or nothing for a `docker run` container. Later upgrades keep the
socket, and `--no-docker-socket` takes it away again.

Choosing **Install** starts a short-lived container, `attic-updater`, from Attic's own
image. It runs the same `upgrade.sh` described below, with the same backup, health check
and rollback, so the page goes quiet for a minute or two while Attic restarts, then
reloads on the new version. Server › Update keeps the last update's log. If the image is
private, sign the NAS in once (`sudo docker login ghcr.io`): the updater reads those
credentials from `/root/.docker`, read-only.

**Think before you share the socket.** Whatever can use Docker's socket controls Docker,
and through it the whole NAS, as root. Attic only uses it to run `upgrade.sh`, only for
admins on the home network (unless you allow the Server pages from anywhere), and only for
the newest release it found on GitHub. But a flaw in Attic, or in the tools it runs on
uploaded files (ffmpeg, vips, Tesseract), would then reach the NAS rather than stopping at
Attic's container. If that trade isn't worth skipping SSH for you, leave the socket out:
the page shows the one command to run instead. Setting `ATTIC_UPDATE_CHECK=off` stops the
release checks too, and nothing is sent to GitHub.

## Upgrade with one command

[`deploy/upgrade.sh`](../deploy/upgrade.sh) moves the running container to the newest
release, keeping every setting it was started with. It's plain `sh`, so it runs on Synology
DSM as it is. Sign in to your NAS over SSH and run:

```bash
curl -fsSL https://raw.githubusercontent.com/anthonycastelli/attic-server/main/deploy/upgrade.sh -o attic-upgrade.sh && sudo sh attic-upgrade.sh
```

Have the repo cloned on your Mac instead? From the `Server` folder (use your NAS's name in
place of `nas`):

```bash
ssh nas 'cat > /tmp/attic-upgrade.sh' < deploy/upgrade.sh && ssh -t nas sudo sh /tmp/attic-upgrade.sh
```

Not sure? Add `--dry-run` first: it prints every step and the new container's settings,
and changes nothing.

```bash
sudo sh attic-upgrade.sh --dry-run
```

### What it does

1. **Checks the versions.** It reads the running version from Attic's health check and
   finds the newest release from the `latest` image's version label. If you're already
   on it, it stops there.
2. **Downloads the new image** while Attic keeps running.
3. **Backs up the index.** It stops Attic and copies the `.attic` folder (index, version
   history and trash, but not uploads in progress) to
   `.attic/upgrade-backups/<time>-<from>-to-<to>`, plus the `/system` folder if you mounted
   one. On Btrfs, as on most Synology volumes, the copy is a quick clone.
4. **Recreates the container** with the same name, environment, folders, network, user,
   restart policy and labels, on the new image.
5. **Waits for it to come up healthy** on the new version. If it doesn't within three
   minutes, it puts the backed-up index and the old container back and starts it again.
   The failed container is kept as `attic-failed-<version>` so you can read its log.

When it finishes it prints where the backup is. Once you're happy with the new version,
delete that folder to free the space.

### Options

| Option | Does |
| --- | --- |
| `0.1.3` | Installs this version instead of the newest |
| `--dry-run` | Shows each step and the new container's settings; changes nothing |
| `--name NAME` | Upgrades a container named something other than `attic` |
| `--backup-dir DIR` | Puts the backup somewhere else, such as another volume |
| `--timeout SECS` | Waits this long for the new version to be healthy |
| `--force` | Reinstalls the same version, or installs an older one |
| `--keep-images` | Keeps Attic's older images; by default they're removed once the new version is healthy |

## Check which version you're running

```bash
curl -s http://<nas>:8080/api/v1/health
```

## Upgrade with Docker Compose

If you started Attic from [`deploy/compose.yml`](../deploy/compose.yml), you can upgrade
with Compose instead. Back up first, since Compose won't:

```bash
docker exec attic attic backup
docker compose pull
docker compose up -d
```

`upgrade.sh` works on Compose-started containers too, and adds the automatic rollback.

## Go back to an earlier version

`upgrade.sh` rolls back by itself when an upgrade fails. To return to an older version
later, name it and add `--force`:

```bash
sudo sh attic-upgrade.sh 0.1.2 --force
```

An older version can't always read an index a newer one has changed. If it won't start,
put back the index from before the upgrade: the backup folder `upgrade.sh` printed holds a
copy of `.attic` as it was. Or restore a nightly index backup with `attic restore`, as
described in [Backups and the CLI](backups.md).

## Troubleshooting

- **"pull access denied" or "unauthorized".** The NAS couldn't download the image. Check
  it can reach `ghcr.io`, then run the upgrade again. If the image is private (during a
  beta, say), sign the NAS in once with `sudo docker login ghcr.io` and a GitHub token
  that can read packages.
- **"A container named attic-previous is left from an earlier upgrade".** An earlier
  upgrade was interrupted. Check that the running `attic` container is the one you want,
  remove the leftover with `docker rm attic-previous`, and run the upgrade again.
- **The new version didn't come up.** The script has already put the old one back. Read
  why with `docker logs attic-failed-<version>`, and please
  [open an issue](https://github.com/anthonycastelli/attic-server/issues) with it.
