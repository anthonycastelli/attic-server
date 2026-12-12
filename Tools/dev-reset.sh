#!/usr/bin/env bash
# Stops the Docker dev stack and deletes its throwaway folder, so the next
# Tools/dev-up.sh starts from fresh seed data.
set -euo pipefail

server="$(cd "$(dirname "$0")/.." && pwd)"
state="$server/.dev-stack"

"$server/Tools/dev-down.sh" --volumes || true
if [[ -f "$state/root" ]]; then
    root="$(cat "$state/root")"
    case "$root" in
        */attic-dev.*) rm -rf "$root" ;;
        *) echo "Not deleting $root: it doesn't look like a dev-stack folder." >&2 ;;
    esac
fi
rm -rf "$state"
echo "Dev stack reset."
