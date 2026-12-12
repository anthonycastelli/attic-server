# Backups and the CLI

## What to back up

Your files are plain files in `ATTIC_DATA`: back them up with your NAS's own tools
(Hyper Backup, rsync, snapshots).

The index in `ATTIC_SYSTEM` holds what isn't in the files themselves: accounts, sharing,
links, version history and activity. Attic backs it up every night to
`ATTIC_SYSTEM/backups` and keeps the last seven. Include that folder in your NAS backups
too, along with the `settings.json` the setup wizard offered.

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
docker compose run --rm attic restore /system/backups/<file>.sqlite --yes
docker compose start attic
```
