# Backups and the CLI

## What to back up

Your files are plain files in Attic's folder: back it up with your NAS's own tools
(Hyper Backup, rsync, snapshots), hidden `.attic` folder included.

The index holds what isn't in the files themselves: accounts, sharing, links, version
history and activity. It lives in `.attic/system` inside that folder (or in the folder
mounted at `/system`, if you gave it one). Attic backs it up every night to its `backups`
folder and keeps the last seven, so a backup of Attic's folder covers it. Keep the
`settings.json` the setup wizard offered with your backups too.

When Attic starts and finds its folder isn't the one it last used (put back from a backup,
or copied to a new NAS), it checks every file before going on and writes back the file IDs
the copy didn't keep, so share links, history and the apps' sync carry on. To move to a new
NAS, see [Moving to another NAS](moving.md).

## The `attic` command

Run these inside the container:

```bash
docker exec -it attic attic doctor
```

| Command | Does |
| --- | --- |
| `attic doctor` | Checks the data folder, the index, settings and helpers. Exits 1 if something needs fixing. |
| `attic backup [--to <folder>]` | Backs up the index now |
| `attic restore <file> [--yes]` | Replaces the index with a backup. Stop Attic first. The index it replaces is kept in `backups/before-restore`. |
| `attic move restore --file <file>` | Restores a move file from another NAS. Stop Attic first. See [Moving to another NAS](moving.md). |
| `attic move check` | Checks that every file Attic knows is on disk with its ID |
| `attic setup reset` | Runs the setup wizard again on the next start. Accounts and files are kept. |

To restore, stop the server but keep a shell in the image:

```bash
docker compose stop attic
docker compose run --rm attic restore /data/.attic/system/backups/<file>.sqlite --yes
docker compose start attic
```
