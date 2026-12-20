#!/bin/sh
# Upgrades the running Attic container to the newest release, or to the version given.
#
#   sudo sh upgrade.sh              # the newest release
#   sudo sh upgrade.sh 0.1.3        # a given version
#   sudo sh upgrade.sh --dry-run    # show every step and the new container, change nothing
#   sudo sh upgrade.sh --docker-socket  # also share Docker's socket, for Server › Update
#
# It reads the running container's settings with `docker inspect`, so nothing is
# hard-coded, and recreates it with the same ones on the new image:
#   1. finds the running version and the one to install, and stops if they match;
#   2. pulls the new image (Attic keeps running meanwhile);
#   3. stops Attic and copies its hidden .attic folder (index, versions, trash) aside;
#   4. creates the new container with the old one's settings and starts it;
#   5. waits for the health check to report the new version;
#   6. if it doesn't, puts the old container and its index back;
#   7. once it's healthy, removes Attic's older images (keep them with --keep-images).
# Your own files (users/, shared/) are never touched.
#
# Works with BusyBox and POSIX sh (Synology DSM). Needs root for docker and the copy; it
# asks sudo itself.
# shellcheck disable=SC2016 # the docker inspect templates use $ for Go variables
set -eu

PATH=$PATH:/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin
export PATH

NAME=attic
TARGET=
DRY_RUN=0
FORCE=0
KEEP_IMAGES=0
BACKUP_DIR=
TIMEOUT=180
SOCKET=
SOCKET_PATH=/var/run/docker.sock
GITHUB_REPO=${ATTIC_GITHUB_REPO:-anthonycastelli/attic-server}
HEALTH_URL=http://127.0.0.1:8080/api/v1/health

usage() {
    cat <<'EOF'
Usage: upgrade.sh [options] [VERSION]

Upgrades the Attic container to VERSION (like 0.1.3), or to the newest release.

Options:
  -n, --dry-run        Show what would happen and the new container's settings; change nothing.
                       (Finding the newest release may still pull the "latest" image.)
      --name NAME      The container to upgrade (default: attic)
      --backup-dir DIR Where to copy .attic (default: <files folder>/.attic/upgrade-backups/<time>)
      --timeout SECS   How long to wait for the new version to report healthy (default: 180)
      --force          Reinstall the same version, or install an older one
      --keep-images    Leave Attic's older images on the NAS (they're removed by default)
      --docker-socket  Share Docker's socket with Attic, so Server › Update in the web app
                       can install updates. It gives Attic control of Docker, and so of the
                       NAS, as root: read docs/upgrade.md first. Kept on later upgrades.
      --no-docker-socket
                       Stop sharing Docker's socket with Attic
  -h, --help           Show this help

The newest release is the newest v* tag on GitHub when GITHUB_TOKEN is set (the repo is
private), otherwise the version label of the image tagged "latest". With --docker-socket
or --no-docker-socket, a container already on the newest release is recreated anyway.
EOF
}

# ---- Output ----------------------------------------------------------------------------

step() { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '    WARNING: %s\n' "$*" >&2; }
die() {
    printf '\nERROR: %s\n' "$*" >&2
    exit 1
}

# Quotes one argument for display, only when it needs it.
quote() {
    case $1 in
        '' | *[!A-Za-z0-9_./:=@%+,-]*) printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" ;;
        *) printf '%s' "$1" ;;
    esac
}

# Runs a command, or in a dry run only shows it.
run() {
    if [ "$DRY_RUN" = 1 ]; then
        printf '    would run:'
        for arg in "$@"; do printf ' %s' "$(quote "$arg")"; done
        printf '\n'
        return 0
    fi
    "$@" >/dev/null
}

# ---- Arguments -------------------------------------------------------------------------

for arg in "$@"; do
    case $arg in -h | --help)
        usage
        exit 0
        ;;
    esac
done

# Docker on DSM needs root, and so does copying files owned by the NAS user.
if [ "$(id -u)" != 0 ] && ! docker info >/dev/null 2>&1; then
    if command -v sudo >/dev/null 2>&1; then
        echo "Docker needs root here; asking sudo."
        exec sudo -- sh "$0" "$@"
    fi
    die "Run this as root (sudo sh $0), so it can use docker."
fi

while [ $# -gt 0 ]; do
    case $1 in
        -n | --dry-run) DRY_RUN=1 ;;
        --force) FORCE=1 ;;
        --keep-images) KEEP_IMAGES=1 ;;
        --docker-socket) SOCKET=add ;;
        --no-docker-socket) SOCKET=remove ;;
        --name) [ $# -ge 2 ] || die "--name needs a container name"; NAME=$2; shift ;;
        --name=*) NAME=${1#*=} ;;
        --backup-dir) [ $# -ge 2 ] || die "--backup-dir needs a folder"; BACKUP_DIR=$2; shift ;;
        --backup-dir=*) BACKUP_DIR=${1#*=} ;;
        --timeout) [ $# -ge 2 ] || die "--timeout needs seconds"; TIMEOUT=$2; shift ;;
        --timeout=*) TIMEOUT=${1#*=} ;;
        -*) die "Unknown option $1 (see --help)" ;;
        *) [ -z "$TARGET" ] || die "Give one version only"; TARGET=${1#v} ;;
    esac
    shift
done

case $TIMEOUT in '' | *[!0-9]*) die "--timeout takes whole seconds" ;; esac
if [ -n "$TARGET" ] && ! printf '%s' "$TARGET" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    die "A version looks like 0.1.3 (got $TARGET)"
fi

command -v docker >/dev/null 2>&1 || die "docker isn't installed or isn't on the PATH"

TMP=$(mktemp -d 2>/dev/null || mktemp -d -t attic-upgrade)
trap 'rm -rf "$TMP"' EXIT

# ---- Helpers ---------------------------------------------------------------------------

# Field of the container, or of an image.
cf() { docker inspect --type container --format "$1" "$NAME"; }
imf() { docker inspect --type image --format "$1" "$2"; }

is_version() { printf '%s' "$1" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; }
sort_versions() { sort -t. -k1,1n -k2,2n -k3,3n; }
# True when $1 is an older version than $2.
version_lt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort_versions | head -n1)" = "$1" ]
}

json_version() { sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1; }

# The version a container's health check reports, or nothing.
health_version() {
    out=$(docker exec "$1" curl -fsS --max-time 5 "$HEALTH_URL" 2>/dev/null) || out=
    if [ -z "$out" ] && [ "$(docker inspect --format '{{.HostConfig.NetworkMode}}' "$1" 2>/dev/null)" = host ]; then
        if command -v curl >/dev/null 2>&1; then
            out=$(curl -fsS --max-time 5 "$HEALTH_URL" 2>/dev/null) || out=
        elif command -v wget >/dev/null 2>&1; then
            out=$(wget -qO- -T 5 "$HEALTH_URL" 2>/dev/null) || out=
        fi
    fi
    printf '%s' "$out" | json_version
}

# The release an image holds: its ATTIC_VERSION setting, which the build bakes in, else
# the version label (which the build used to set to the tag, so "latest" on that image).
image_version() {
    v=$(imf '{{range .Config.Env}}{{println .}}{{end}}' "$1" 2>/dev/null | sed -n 's/^ATTIC_VERSION=//p' | head -n 1) || v=
    if ! is_version "$v"; then
        v=$(imf '{{index .Config.Labels "org.opencontainers.image.version"}}' "$1" 2>/dev/null) || v=
        [ "$v" = "<no value>" ] && v=
    fi
    printf '%s' "$v"
}

# The NAS path behind a path inside the container, from the container's mounts.
host_path() {
    awk -F'|' -v p="$1" '
        { dest = $4; if (p == dest || index(p, dest "/") == 1) { if (length(dest) > best) { best = length(dest); src = $3 substr(p, length(dest) + 1) } } }
        END { if (best) print src }
    ' "$TMP/mounts"
}

# Waits until the container reports the version given (or, with none, just that it answers).
wait_healthy() {
    container=$1
    want=$2
    deadline=$(($(date +%s) + TIMEOUT))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        state=$(docker inspect --format '{{.State.Status}} {{.RestartCount}}' "$container" 2>/dev/null) || state="missing 0"
        case $state in
            exited* | dead* | missing*)
                info "The container stopped ($state)."
                return 1
                ;;
        esac
        if [ "${state#* }" -gt 3 ]; then
            info "The container keeps restarting."
            return 1
        fi
        got=$(health_version "$container")
        if [ -n "$got" ] && { [ -z "$want" ] || [ "$got" = "$want" ]; }; then
            info "Healthy, reporting version $got."
            return 0
        fi
        if [ -n "$got" ]; then info "It answers with version $got; waiting for $want..."; fi
        sleep 3
    done
    info "No healthy answer within ${TIMEOUT}s."
    return 1
}

# cp clones files instead of copying them on Btrfs (most Synology volumes) when it can.
CP_REFLINK=
: >"$TMP/reflink-a"
if cp --reflink=auto "$TMP/reflink-a" "$TMP/reflink-b" 2>/dev/null; then CP_REFLINK=--reflink=auto; fi

copy_tree() {
    # shellcheck disable=SC2086 # empty or one flag
    cp -a $CP_REFLINK "$1" "$2"
}

# ---- 1. What's running, and what to install --------------------------------------------

step "Checking the running container ($NAME)"
docker inspect --type container "$NAME" >/dev/null 2>&1 ||
    die "No container named $NAME. Pass --name if yours has another name."

OLD_IMAGE_ID=$(cf '{{.Image}}')
OLD_IMAGE_REF=$(cf '{{.Config.Image}}')
RUNNING=$(cf '{{.State.Running}}')

# The repository, without its tag or digest (a registry port has a colon too).
REPO=${OLD_IMAGE_REF%%@*}
case ${REPO##*/} in *:*) REPO=${REPO%:*} ;; esac

CURRENT=
[ "$RUNNING" = true ] && CURRENT=$(health_version "$NAME")
[ -n "$CURRENT" ] || CURRENT=$(image_version "$OLD_IMAGE_ID")
info "Image:   $OLD_IMAGE_REF ($(printf '%.19s' "$OLD_IMAGE_ID"))"
info "Version: ${CURRENT:-unknown}"
[ "$RUNNING" = true ] || warn "$NAME isn't running; it'll be upgraded anyway, and started."

OLD_NAME=$NAME-previous
if docker inspect --type container "$OLD_NAME" >/dev/null 2>&1; then
    die "A container named $OLD_NAME is left from an earlier upgrade. Check it, remove it (docker rm $OLD_NAME), and run this again."
fi

if [ -z "$TARGET" ]; then
    step "Finding the newest release"
    if [ -n "${GITHUB_TOKEN:-}" ] && command -v curl >/dev/null 2>&1; then
        TARGET=$(curl -fsS -H "Authorization: Bearer $GITHUB_TOKEN" \
            "https://api.github.com/repos/$GITHUB_REPO/tags?per_page=100" 2>/dev/null |
            sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"v\([0-9]*\.[0-9]*\.[0-9]*\)".*/\1/p' |
            sort_versions | tail -n1) || TARGET=
        [ -n "$TARGET" ] && info "Newest tag on GitHub: v$TARGET"
    fi
    if [ -z "$TARGET" ]; then
        info "Reading the version of $REPO:latest (pulling it; the container isn't touched)"
        docker pull "$REPO:latest" >"$TMP/pull.log" 2>&1 || {
            cat "$TMP/pull.log" >&2
            die "Couldn't pull $REPO:latest. If the image is private, sign in first: docker login ghcr.io"
        }
        TARGET=$(image_version "$REPO:latest")
        is_version "$TARGET" || die "$REPO:latest has no release version label (got '${TARGET:-nothing}'). Pass a version."
        info "Newest image: $TARGET"
    fi
fi

NEW_IMAGE=$REPO:$TARGET

# Whether the container shares Docker's socket now, and whether that's to change.
HAS_SOCKET=0
if cf '{{range .Mounts}}{{.Destination}}{{println}}{{end}}' | grep -Fxq -- "$SOCKET_PATH"; then HAS_SOCKET=1; fi
SOCKET_CHANGE=0
case $SOCKET in
    add)
        [ -S "$SOCKET_PATH" ] || die "There's no Docker socket at $SOCKET_PATH on this machine."
        if [ "$HAS_SOCKET" = 1 ]; then info "Docker's socket is already shared with $NAME."; else SOCKET_CHANGE=1; fi
        ;;
    remove)
        if [ "$HAS_SOCKET" = 0 ]; then info "Docker's socket isn't shared with $NAME."; else SOCKET_CHANGE=1; fi
        ;;
esac

if [ "$CURRENT" = "$TARGET" ] && [ "$FORCE" = 0 ] && [ "$SOCKET_CHANGE" = 0 ]; then
    step "Attic is already on $TARGET. Nothing to do."
    exit 0
fi
if is_version "$CURRENT" && version_lt "$TARGET" "$CURRENT" && [ "$FORCE" = 0 ]; then
    die "$TARGET is older than the running $CURRENT. Downgrades can break the index; pass --force to do it anyway."
fi
is_version "$CURRENT" || info "The running version isn't a release (${CURRENT:-unknown}); upgrading anyway."
if [ "$CURRENT" = "$TARGET" ]; then
    info "Recreating $TARGET"
else
    info "Upgrading ${CURRENT:-unknown} -> $TARGET"
fi
if [ "$SOCKET_CHANGE" = 1 ] && [ "$SOCKET" = add ]; then
    info "Sharing Docker's socket ($SOCKET_PATH), so Server › Update can install updates."
    if version_lt "$TARGET" 0.2.6; then
        warn "Installing from the web app needs Attic 0.2.6 or later; $TARGET only gets the socket."
    fi
elif [ "$SOCKET_CHANGE" = 1 ]; then
    info "No longer sharing Docker's socket."
fi

# ---- The new container's settings -----------------------------------------------------

step "Reading the container's settings"

# Settings that came from the old image (like ATTIC_VERSION and PATH) are left for the new
# image to supply; only what the container itself was given is carried over.
cf '{{range .Config.Env}}{{println .}}{{end}}' >"$TMP/env"
imf '{{range .Config.Env}}{{println .}}{{end}}' "$OLD_IMAGE_ID" >"$TMP/image-env"
cf '{{range $k, $v := .Config.Labels}}{{$k}}={{$v}}{{println}}{{end}}' >"$TMP/labels"
imf '{{range $k, $v := .Config.Labels}}{{$k}}={{$v}}{{println}}{{end}}' "$OLD_IMAGE_ID" >"$TMP/image-labels"
cf '{{range .Mounts}}{{.Type}}|{{.Name}}|{{.Source}}|{{.Destination}}|{{.RW}}{{println}}{{end}}' >"$TMP/mounts"

NETWORK_MODE=$(cf '{{.HostConfig.NetworkMode}}')
CONTAINER_ID=$(cf '{{.Id}}')
OLD_RESTART=$(cf '{{.HostConfig.RestartPolicy.Name}}')
OLD_RESTART_MAX=$(cf '{{.HostConfig.RestartPolicy.MaximumRetryCount}}')

# One argument per line; read back into "$@" just before creating.
args=$TMP/args
: >"$args"
add() { for a in "$@"; do printf '%s\n' "$a" >>"$args"; done; }
# Adds "flag value" for each line a template gives.
add_each() {
    flag=$1
    cf "$2" | while IFS= read -r line; do
        if [ -n "$line" ]; then printf '%s\n%s\n' "$flag" "$line"; fi
    done >>"$args"
}

add --name "$NAME"

while IFS= read -r line; do
    [ -n "$line" ] || continue
    grep -Fxq -- "$line" "$TMP/image-env" || add -e "$line"
done <"$TMP/env"

while IFS= read -r line; do
    [ -n "$line" ] || continue
    grep -Fxq -- "$line" "$TMP/image-labels" || add --label "$line"
done <"$TMP/labels"

while IFS='|' read -r type vname src dest rw; do
    [ -n "$type" ] || continue
    opt=
    [ "$rw" = false ] && opt=:ro
    if [ "$dest" = "$SOCKET_PATH" ] && [ "$SOCKET" = remove ]; then continue; fi
    case $type in
        bind) add -v "$src:$dest$opt" ;;
        volume) add -v "$vname:$dest$opt" ;; # named or anonymous, so its data carries over
        tmpfs) add --tmpfs "$dest" ;;
        *) warn "Skipping a $type mount at $dest" ;;
    esac
done <"$TMP/mounts"
if [ "$SOCKET_CHANGE" = 1 ] && [ "$SOCKET" = add ]; then add -v "$SOCKET_PATH:$SOCKET_PATH"; fi

[ -n "$NETWORK_MODE" ] && add --network "$NETWORK_MODE"
case $NETWORK_MODE in
    host | container:*) ;;
    *)
        cf '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{$p}}|{{.HostIp}}|{{.HostPort}}{{println}}{{end}}{{end}}' |
            while IFS='|' read -r port ip hport; do
                [ -n "$port" ] || continue
                if [ -n "$ip" ]; then printf -- '-p\n%s:%s:%s\n' "$ip" "$hport" "$port"; else printf -- '-p\n%s:%s\n' "$hport" "$port"; fi
            done >>"$args"
        hostname=$(cf '{{.Config.Hostname}}')
        case $CONTAINER_ID in "$hostname"*) ;; *) add --hostname "$hostname" ;; esac
        ;;
esac

case $OLD_RESTART in
    '' | no) ;;
    on-failure) if [ "${OLD_RESTART_MAX:-0}" -gt 0 ]; then add --restart "on-failure:$OLD_RESTART_MAX"; else add --restart on-failure; fi ;;
    *) add --restart "$OLD_RESTART" ;;
esac

user=$(cf '{{.Config.User}}')
[ "$user" != "$(imf '{{.Config.User}}' "$OLD_IMAGE_ID")" ] && add --user "$user"
workdir=$(cf '{{.Config.WorkingDir}}')
[ "$workdir" != "$(imf '{{.Config.WorkingDir}}' "$OLD_IMAGE_ID")" ] && add --workdir "$workdir"

[ "$(cf '{{.HostConfig.Privileged}}')" = true ] && add --privileged
[ "$(cf '{{if .HostConfig.Init}}{{.HostConfig.Init}}{{end}}')" = true ] && add --init
[ "$(cf '{{.Config.Tty}}')" = true ] && add --tty
[ "$(cf '{{.Config.OpenStdin}}')" = true ] && add --interactive
add_each --cap-add '{{range .HostConfig.CapAdd}}{{println .}}{{end}}'
add_each --cap-drop '{{range .HostConfig.CapDrop}}{{println .}}{{end}}'
add_each --group-add '{{range .HostConfig.GroupAdd}}{{println .}}{{end}}'
add_each --security-opt '{{range .HostConfig.SecurityOpt}}{{println .}}{{end}}'
add_each --add-host '{{range .HostConfig.ExtraHosts}}{{println .}}{{end}}'
add_each --dns '{{range .HostConfig.Dns}}{{println .}}{{end}}'
add_each --device '{{range .HostConfig.Devices}}{{.PathOnHost}}:{{.PathInContainer}}:{{.CgroupPermissions}}{{println}}{{end}}'
log_driver=$(cf '{{.HostConfig.LogConfig.Type}}')
[ -n "$log_driver" ] && add --log-driver "$log_driver"
add_each --log-opt '{{range $k, $v := .HostConfig.LogConfig.Config}}{{$k}}={{$v}}{{println}}{{end}}'
memory=$(cf '{{.HostConfig.Memory}}')
[ "${memory:-0}" != 0 ] && add --memory "$memory"
cpus=$(cf '{{.HostConfig.NanoCpus}}')
[ "${cpus:-0}" != 0 ] && add --cpus "$(awk -v n="$cpus" 'BEGIN { printf "%g", n / 1e9 }')"
stop_timeout=$(cf '{{if .Config.StopTimeout}}{{.Config.StopTimeout}}{{end}}')
[ -n "$stop_timeout" ] && add --stop-timeout "$stop_timeout"

# A custom entrypoint or command, when the container was given one.
cmd=$TMP/cmd
: >"$cmd"
if [ "$(cf '{{json .Config.Entrypoint}}')" != "$(imf '{{json .Config.Entrypoint}}' "$OLD_IMAGE_ID")" ]; then
    cf '{{range .Config.Entrypoint}}{{println .}}{{end}}' >"$TMP/entrypoint"
    add --entrypoint "$(head -n1 "$TMP/entrypoint")"
    tail -n +2 "$TMP/entrypoint" >>"$cmd"
    cf '{{range .Config.Cmd}}{{println .}}{{end}}' >>"$cmd"
elif [ "$(cf '{{json .Config.Cmd}}')" != "$(imf '{{json .Config.Cmd}}' "$OLD_IMAGE_ID")" ]; then
    cf '{{range .Config.Cmd}}{{println .}}{{end}}' >>"$cmd"
fi

# Further networks are joined before the new container starts.
first_network=$NETWORK_MODE
[ "$first_network" = default ] && first_network=bridge
cf '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{println}}{{end}}' |
    grep -vFx -- "$first_network" | grep -v '^$' >"$TMP/networks" || true

# Shows the command, hiding values that look like secrets.
printf '    docker create'
while IFS= read -r a; do
    case $a in
        *KEY=* | *TOKEN=* | *SECRET=* | *PASSWORD=* | *PASS=*) a="${a%%=*}=<hidden>" ;;
    esac
    printf ' %s' "$(quote "$a")"
done <"$args"
printf ' %s' "$NEW_IMAGE"
while IFS= read -r a; do printf ' %s' "$(quote "$a")"; done <"$cmd"
printf '\n'
while IFS= read -r n; do info "then joins network $n"; done <"$TMP/networks"

if grep -q '^com.docker.compose.project=' "$TMP/labels"; then
    warn "This container came from Docker Compose. It's recreated the same way, but update"
    warn "the image in your compose file to $NEW_IMAGE too, or compose will bring the old one back."
fi

# ---- Where the index and .attic live ---------------------------------------------------

DATA_IN=$(grep '^ATTIC_DATA_PATH=' "$TMP/env" | tail -n1 | cut -d= -f2-)
DATA_IN=${DATA_IN:-/data}
DATA_HOST=$(host_path "$DATA_IN")
[ -n "$DATA_HOST" ] || die "Couldn't find the NAS folder mounted at $DATA_IN"
ATTIC_DIR=$DATA_HOST/.attic

SYSTEM_IN=$(grep '^ATTIC_SYSTEM_PATH=' "$TMP/env" | tail -n1 | cut -d= -f2-)
if [ -z "$SYSTEM_IN" ] && awk -F'|' '$4 == "/system" { found = 1 } END { exit !found }' "$TMP/mounts"; then
    SYSTEM_IN=/system
fi
SYSTEM_HOST=$ATTIC_DIR/system
SYSTEM_SEPARATE=0
if [ -n "$SYSTEM_IN" ]; then
    SYSTEM_HOST=$(host_path "$SYSTEM_IN")
    [ -n "$SYSTEM_HOST" ] || die "Couldn't find the NAS folder behind $SYSTEM_IN"
    case $SYSTEM_HOST in "$ATTIC_DIR"/*) ;; *) SYSTEM_SEPARATE=1 ;; esac
fi

[ -d "$ATTIC_DIR" ] || die "$ATTIC_DIR doesn't exist. Is $DATA_HOST Attic's files folder?"
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR=${BACKUP_DIR:-$ATTIC_DIR/upgrade-backups/$STAMP-${CURRENT:-unknown}-to-$TARGET}
case $BACKUP_DIR in /*) ;; *) BACKUP_DIR=$(pwd)/$BACKUP_DIR ;; esac

info "Files folder: $DATA_HOST"
info "Index:        $SYSTEM_HOST"
info "Backup to:    $BACKUP_DIR"

# Everything in .attic except uploads in progress and earlier upgrade backups.
attic_entries() {
    for entry in "$ATTIC_DIR"/* "$ATTIC_DIR"/.[!.]* "$ATTIC_DIR"/..?*; do
        [ -e "$entry" ] || continue
        case ${entry##*/} in tmp | upgrade-backups) continue ;; esac
        printf '%s\n' "$entry"
    done
}

# A rough check for room, before anything stops.
need_kb=0
while IFS= read -r entry; do
    kb=$(du -sk "$entry" 2>/dev/null | awk '{ print $1 }')
    need_kb=$((need_kb + ${kb:-0}))
done <<EOF
$(attic_entries)
EOF
if [ "$SYSTEM_SEPARATE" = 1 ]; then
    kb=$(du -sk "$SYSTEM_HOST" 2>/dev/null | awk '{ print $1 }')
    need_kb=$((need_kb + ${kb:-0}))
fi
backup_parent=$BACKUP_DIR
while [ ! -d "$backup_parent" ]; do backup_parent=$(dirname "$backup_parent"); done
free_kb=$(df -Pk "$backup_parent" | awk 'NR == 2 { print $4 }')
info "Backup size:  about $((need_kb / 1024)) MB ($((free_kb / 1024)) MB free)"
if [ "${free_kb:-0}" -lt "$need_kb" ]; then
    if [ -n "$CP_REFLINK" ]; then
        warn "Less free space than .attic's size; going on, since cp can clone files on this volume."
    else
        die "Not enough free space for the backup. Free some up, or pass --backup-dir on another volume."
    fi
fi

# ---- 2. Pull ---------------------------------------------------------------------------

step "Pulling $NEW_IMAGE"
if [ "$DRY_RUN" = 1 ]; then
    run docker pull "$NEW_IMAGE"
else
    docker pull "$NEW_IMAGE" || die "Couldn't pull $NEW_IMAGE. Nothing was changed. (Private image? docker login ghcr.io)"
    got=$(image_version "$NEW_IMAGE")
    [ "$got" = "$TARGET" ] || warn "$NEW_IMAGE is labelled ${got:-without a version}, not $TARGET."
fi

# ---- 3. Stop and back up ---------------------------------------------------------------

step "Stopping $NAME"
run docker stop -t 60 "$NAME"

restart_old_and_die() {
    info "Starting $NAME again, unchanged."
    docker start "$NAME" >/dev/null || true
    die "$1"
}

step "Backing up .attic"
if [ "$DRY_RUN" = 1 ]; then
    info "would copy $ATTIC_DIR (without tmp/ and upgrade-backups/) to $BACKUP_DIR/attic"
    if [ "$SYSTEM_SEPARATE" = 1 ]; then info "would copy $SYSTEM_HOST to $BACKUP_DIR/system"; fi
else
    mkdir -p "$BACKUP_DIR/attic" || restart_old_and_die "Couldn't make $BACKUP_DIR"
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        info "copying ${entry##*/}"
        copy_tree "$entry" "$BACKUP_DIR/attic/" || restart_old_and_die "Copying $entry failed. Nothing else was changed; the partial backup is in $BACKUP_DIR."
    done <<EOF
$(attic_entries)
EOF
    if [ "$SYSTEM_SEPARATE" = 1 ]; then
        info "copying $SYSTEM_HOST"
        mkdir -p "$BACKUP_DIR/system"
        copy_tree "$SYSTEM_HOST/." "$BACKUP_DIR/system/" || restart_old_and_die "Copying $SYSTEM_HOST failed. Nothing else was changed."
    fi
    {
        echo "Attic upgrade backup, $(date)"
        echo "from version: ${CURRENT:-unknown} ($OLD_IMAGE_REF, $OLD_IMAGE_ID)"
        echo "to version:   $TARGET ($NEW_IMAGE)"
        echo "files folder: $DATA_HOST"
        echo "index folder: $SYSTEM_HOST"
    } >"$BACKUP_DIR/README.txt"
    info "Saved to $BACKUP_DIR"
fi

# ---- 4. Recreate -----------------------------------------------------------------------

# The index as it was before the upgrade, put back if the new version fails.
restore_index() {
    if [ "$SYSTEM_SEPARATE" = 1 ]; then saved=$BACKUP_DIR/system; else saved=$BACKUP_DIR/attic/system; fi
    [ -d "$saved" ] || {
        warn "No saved index at $saved; leaving the index as it is."
        return 0
    }
    info "Putting back the index from before the upgrade (the one the failed version left is in $BACKUP_DIR/index-after-failed-upgrade)"
    mkdir -p "$BACKUP_DIR/index-after-failed-upgrade" "$SYSTEM_HOST"
    copy_tree "$SYSTEM_HOST/." "$BACKUP_DIR/index-after-failed-upgrade/" || {
        warn "Couldn't save the failed version's index; leaving the index as it is."
        return 0
    }
    find "$SYSTEM_HOST" -mindepth 1 -maxdepth 1 -exec rm -rf {} \;
    copy_tree "$saved/." "$SYSTEM_HOST/"
}

rollback() {
    trap 'rm -rf "$TMP"' EXIT
    step "Rolling back to ${CURRENT:-the previous version}"
    if docker inspect --type container "$NAME" >/dev/null 2>&1; then
        info "Last lines from the new container:"
        docker logs --tail 40 "$NAME" 2>&1 | sed 's/^/      | /' || true
        docker stop -t 30 "$NAME" >/dev/null 2>&1 || true
        failed=$NAME-failed-$TARGET
        docker rm -f "$failed" >/dev/null 2>&1 || true
        docker rename "$NAME" "$failed" && info "The failed container is kept as $failed for a look (docker logs $failed); remove it when done."
    fi
    restore_index
    docker rename "$OLD_NAME" "$NAME"
    if [ -n "$OLD_RESTART" ]; then docker update --restart "$(restart_value)" "$NAME" >/dev/null; fi
    docker start "$NAME" >/dev/null
    if wait_healthy "$NAME" "$CURRENT"; then
        die "The upgrade to $TARGET failed, and Attic is back on ${CURRENT:-its previous version}. Backup: $BACKUP_DIR"
    fi
    die "The upgrade to $TARGET failed, and the previous version didn't come back healthy either. Check: docker logs $NAME. The backup of .attic is in $BACKUP_DIR"
}

restart_value() {
    if [ "$OLD_RESTART" = on-failure ] && [ "${OLD_RESTART_MAX:-0}" -gt 0 ]; then
        printf 'on-failure:%s' "$OLD_RESTART_MAX"
    else
        printf '%s' "${OLD_RESTART:-no}"
    fi
}

step "Creating the new container"
run docker rename "$NAME" "$OLD_NAME"
# The old container stays, stopped, until the new one is healthy. It mustn't come back on a reboot.
run docker update --restart no "$OLD_NAME"

set --
while IFS= read -r a; do set -- "$@" "$a"; done <"$args"
set -- "$@" "$NEW_IMAGE"
while IFS= read -r a; do set -- "$@" "$a"; done <"$cmd"

if [ "$DRY_RUN" = 1 ]; then
    info "would create it with the settings above, then start it"
else
    trap 'rm -rf "$TMP"; printf "\nInterrupted. The old container is %s (stopped) and the backup is in %s.\n" "$OLD_NAME" "$BACKUP_DIR" >&2' EXIT
    docker create "$@" >/dev/null || rollback
    while IFS= read -r n; do
        docker network connect "$n" "$NAME" || rollback
    done <"$TMP/networks"
    docker start "$NAME" >/dev/null || rollback
fi

# ---- 5. Health -------------------------------------------------------------------------

step "Waiting for $TARGET to report healthy (up to ${TIMEOUT}s)"
if [ "$DRY_RUN" = 1 ]; then
    info "would wait for $HEALTH_URL to report version $TARGET, and roll back if it doesn't"
else
    wait_healthy "$NAME" "$TARGET" || rollback
    trap 'rm -rf "$TMP"' EXIT
    docker rm "$OLD_NAME" >/dev/null || warn "Couldn't remove $OLD_NAME; remove it by hand."
fi

# ---- 7. Old images ---------------------------------------------------------------------

# Attic's images other than the one now running: every tag of this repository, plus the
# previous image by ID (an image that lost its tag when "latest" moved has none). Each
# line is "ID REF", with REF the ID itself when the image has no tag.
old_images() {
    keep=$(imf '{{.Id}}' "$NEW_IMAGE" 2>/dev/null) || keep=
    {
        docker images --no-trunc --format '{{.ID}} {{.Repository}}:{{.Tag}}' "$REPO" 2>/dev/null
        printf '%s %s\n' "$OLD_IMAGE_ID" "$OLD_IMAGE_ID"
    } | awk -v keep="$keep" '$1 != keep && $1 != "" { if ($2 ~ /:<none>$/) $2 = $1; if (!seen[$2]++) print }'
}

step "Removing Attic's older images"
if [ "$KEEP_IMAGES" = 1 ]; then
    info "kept (--keep-images)"
elif [ "$DRY_RUN" = 1 ]; then
    old_images >"$TMP/old-images"
    if [ -s "$TMP/old-images" ]; then
        while read -r id ref; do info "would remove $ref ($(printf '%.19s' "$id"))"; done <"$TMP/old-images"
    else
        info "none besides the running one"
    fi
else
    old_images >"$TMP/old-images"
    removed=0
    # Tags first, then the IDs they leave behind. An image a container still uses stays.
    while read -r id ref; do
        if docker rmi "$ref" >/dev/null 2>&1; then
            removed=$((removed + 1))
            info "removed $ref"
        elif [ "$ref" = "$id" ] || ! docker image inspect "$id" >/dev/null 2>&1; then
            :
        else
            info "kept $ref (still in use)"
        fi
    done <"$TMP/old-images"
    [ "$removed" -gt 0 ] || info "none besides the running one"
fi

if [ "$DRY_RUN" = 1 ]; then
    step "Dry run done. Nothing was changed."
    exit 0
fi

step "Attic is on $TARGET"
info "The backup of .attic is in $BACKUP_DIR."
info "Delete it once you're happy: rm -rf '$BACKUP_DIR'"
if [ "$KEEP_IMAGES" = 1 ]; then
    info "The previous image stays on the NAS ($OLD_IMAGE_REF); run this without --keep-images to remove it."
else
    info "To go back, run this again with the old version and --force; it pulls that image again."
fi
