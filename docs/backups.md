# Backups and the CLI

## What to back up

Your files are plain files in Attic's folder: back it up with your NAS's own tools
(Hyper Backup, rsync, snapshots), hidden `.attic` folder included.

The index holds what isn't in the files themselves: accounts, sharing, links, version
history and activity. It lives in `.attic/system` inside that folder (or in the folder
mounted at `/system`, if you gave it one). Attic backs it up every night to its `backups`
folder and keeps the last seven, so a backup of Attic's folder covers it. Keep the
`settings.json` the setup wizard offered with your backups too.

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
| `attic setup reset` | Runs the setup wizard again on the next start. Accounts and files are kept. |

To restore, stop the server but keep a shell in the image:

```bash
docker compose stop attic
docker compose run --rm attic restore /data/.attic/system/backups/<file>.sqlite --yes
docker compose start attic
```
