#!/usr/bin/env bash
# Build and test the server on Linux, in the same swift:6.2-noble image CI uses, before you
# push. Linux's Swift is not macOS's: Vapor picks other overloads, some Darwin calls don't
# exist, and the type checker gives up sooner. A green `swift build` on the Mac proves none
# of that.
#
#   Tools/linux-test.sh          build and run every test (what CI's test job does)
#   Tools/linux-test.sh --build  build the server and tests only, a lot faster
#
# Needs Docker. AtticAPI must sit beside Server, as it does for the Mac build. Build output
# lives in Docker volumes (attic-linux-*), so the Mac's .build folders are left alone and
# later runs only recompile what changed. `docker volume rm attic-linux-server-build
# attic-linux-api-build` starts clean.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
root="$(dirname "$here")"
image="attic-linux-test:swift-6.2-noble"

if [ ! -f "$root/AtticAPI/Package.swift" ]; then
    echo "AtticAPI isn't beside Server ($root/AtticAPI)." >&2
    exit 1
fi
if ! docker info >/dev/null 2>&1; then
    echo "Docker isn't running. Start it and run this again." >&2
    exit 1
fi

# CI installs SQLite before testing; bake it into a local image once instead of every run.
if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "Making the $image image (once)…"
    docker build -q -t "$image" - <<'EOF'
FROM swift:6.2-noble
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/*
EOF
fi

case "${1:-}" in
    --build) command="swift build --build-tests --package-path Server" ;;
    "") command="swift test --package-path Server && swift test --package-path AtticAPI" ;;
    *) echo "Usage: $0 [--build]" >&2; exit 2 ;;
esac

exec docker run --rm \
    -v "$root/Server:/attic/Server" \
    -v "$root/AtticAPI:/attic/AtticAPI" \
    -v attic-linux-server-build:/attic/Server/.build \
    -v attic-linux-api-build:/attic/AtticAPI/.build \
    -w /attic \
    "$image" bash -c "$command"
