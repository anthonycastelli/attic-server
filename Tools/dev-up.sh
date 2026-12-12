#!/usr/bin/env bash
# Starts the Docker dev stack (Attic in dev mode plus Samba) in a throwaway folder.
# Needs Docker, and the AtticAPI repo checked out beside this one.
set -euo pipefail

server="$(cd "$(dirname "$0")/.." && pwd)"
state="$server/.dev-stack"

if [[ ! -d "$server/../AtticAPI" ]]; then
    echo "AtticAPI isn't beside this repo ($server/../AtticAPI). Clone it there first." >&2
    exit 1
fi

mkdir -p "$state"
if [[ ! -f "$state/root" ]]; then
    mktemp -d "${TMPDIR:-/tmp}/attic-dev.XXXXXX" > "$state/root"
fi
export ATTIC_DEV_ROOT="$(cat "$state/root")"
export ATTIC_UID="$(id -u)" ATTIC_GID="$(id -g)"
# Samba needs the user's folder before Attic seeds it.
mkdir -p "$ATTIC_DEV_ROOT/data/users/alex"

docker compose -f "$server/deploy/compose.dev.yml" -p attic-dev up -d --build "$@"

echo
echo "Attic:  http://localhost:8080/_dev   (alex / attic-dev-password)"
echo "Samba:  smb://localhost:1445/Attic   (alex / attic-dev-password)"
echo "Files:  $ATTIC_DEV_ROOT"
echo "Logs:   docker logs -f attic-dev"
