#!/usr/bin/env bash
# Stops the Docker dev stack. The throwaway folder stays until Tools/dev-reset.sh.
set -euo pipefail

server="$(cd "$(dirname "$0")/.." && pwd)"
state="$server/.dev-stack"
export ATTIC_DEV_ROOT="$(cat "$state/root" 2>/dev/null || echo /nonexistent)"

docker compose -f "$server/deploy/compose.dev.yml" -p attic-dev down "$@"
