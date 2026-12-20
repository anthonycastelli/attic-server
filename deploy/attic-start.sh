#!/bin/sh
# Starts Attic as the user who owns the files folder, so files it writes stay editable
# over SMB with no UID or GID to set. ATTIC_UID and ATTIC_GID still win when given, and a
# container started with its own `user:` skips all of this.
set -eu

data="${ATTIC_DATA_PATH:-/data}"

if [ "$(id -u)" != "0" ]; then
    exec /usr/local/bin/attic "$@"
fi

uid="${ATTIC_UID:-$(stat -c %u "$data")}"
gid="${ATTIC_GID:-$(stat -c %g "$data")}"

# A folder Docker made itself belongs to root. Attic never runs as root, so it gets the
# first regular user's IDs, and the folder is handed over while it's still empty.
if [ "$uid" = "0" ]; then
    uid=1000
    gid=1000
    if [ -z "$(ls -A "$data")" ]; then
        chown "$uid:$gid" "$data"
    fi
fi

# A separate system folder (an SSD share mounted at /system) goes to the same user.
if [ -d /system ] && [ "$(stat -c %u /system)" = "0" ] && [ -z "$(ls -A /system)" ]; then
    chown "$uid:$gid" /system
fi

# Docker's socket, when it's shared so Attic can install updates itself: Attic joins the
# socket's group, which is what lets it use it. (That's full control of Docker, and so of
# the NAS; leave the socket out to keep updates to upgrade.sh over SSH.)
groups=--clear-groups
socket=/var/run/docker.sock
if [ -S "$socket" ]; then
    groups="--groups=$(stat -c %g "$socket")"
fi

export HOME="${HOME:-/tmp}"
exec setpriv --reuid="$uid" --regid="$gid" "$groups" --inh-caps=-all /usr/local/bin/attic "$@"
