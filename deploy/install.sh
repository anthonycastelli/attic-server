#!/bin/sh
# Installs Attic on a NAS, a Linux server or a Mac in one step, and prints where to finish
# setup.
#
#   sudo sh install.sh                  # asks for each setting, with sensible defaults
#   sudo sh install.sh --yes            # takes the defaults (or the flags given) without asking
#   sudo sh install.sh --dry-run        # shows what it would do, changes nothing
#   sh install.sh                       # on a Mac with Docker Desktop: no sudo
#
# It checks Docker, makes the files folder, pulls the image, starts the container the way
# docs/install.md describes (host networking, restart unless-stopped; on a Mac, mapped
# ports and the Mac's own name), waits for it, and reads the one-time setup token and
# address from the container's log.
#
# It never changes an existing install: if the container already exists it stops and points
# to upgrade.sh, and a folder that already holds files is used as it is.
#
# Works with BusyBox and POSIX sh (Synology DSM). Needs root for docker; it asks sudo itself.
# On macOS, Docker Desktop runs as you, so it runs without root there.
set -eu

PATH=$PATH:/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin
export PATH

IMAGE_REPO=${ATTIC_IMAGE:-ghcr.io/anthonycastelli/attic}
HEALTH_URL=http://127.0.0.1:8080/api/v1/health
HTTPS_PORT=8443

NAME=attic
DATA=
USER_ID=
GROUP_ID=
TZ_VALUE=
TAG=latest
MAC_HTTPS_PORT=
ASSUME_YES=0
DRY_RUN=0
TIMEOUT=180

# A Mac runs Docker Desktop: the container lives in a Linux VM, so host networking doesn't
# reach the network and ports are mapped instead, and docker needs no sudo.
IS_MAC=0
[ "$(uname -s 2>/dev/null)" = Darwin ] && IS_MAC=1
if [ "$IS_MAC" = 1 ]; then SUDO=; else SUDO='sudo '; fi

usage() {
    cat <<'EOF'
Usage: install.sh [options]

Installs and starts the Attic container, then prints the setup address and token.
Without --yes it asks for each setting, offering the value shown in brackets.

Options:
      --data DIR       The folder for everyone's files (default: /volume1/Attic; on a
                       Mac, Attic on the first external drive, else ~/Attic)
      --uid N          The user Attic runs as, who owns the files (default: yours)
      --gid N          That user's group (default: yours)
      --tz ZONE        Time zone, like America/New_York (default: the server's)
      --https-port N   On a Mac, the HTTPS port (default: 443, or 8443 if 443 is taken)
      --name NAME      Container name (default: attic)
      --tag TAG        Image tag or version, like 0.1.3 (default: latest)
      --timeout SECS   How long to wait for Attic to start (default: 180)
  -y, --yes            Don't ask; use the flags given and the defaults
  -n, --dry-run        Show what would happen; change nothing
  -h, --help           Show this help
EOF
}

# ---- Output ----------------------------------------------------------------------------

if [ -t 1 ]; then
    BOLD=$(printf '\033[1m')
    DIM=$(printf '\033[2m')
    GREEN=$(printf '\033[32m')
    RED=$(printf '\033[31m')
    RESET=$(printf '\033[0m')
else
    BOLD='' DIM='' GREEN='' RED='' RESET=''
fi

step() { printf '\n%s==>%s %s%s%s\n' "$GREEN" "$RESET" "$BOLD" "$*" "$RESET"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '    %sWARNING:%s %s\n' "$RED" "$RESET" "$*" >&2; }
die() {
    printf '\n%sERROR:%s %s\n' "$RED" "$RESET" "$*" >&2
    exit 1
}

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
    "$@"
}

# ---- Arguments -------------------------------------------------------------------------

for arg in "$@"; do
    case $arg in -h | --help)
        usage
        exit 0
        ;;
    esac
done

# Who ran this, before sudo: their IDs are the defaults for who owns the files.
INVOKER_UID=${SUDO_UID:-$(id -u)}
INVOKER_GID=${SUDO_GID:-$(id -g)}

if [ "$IS_MAC" = 1 ]; then
    # Docker Desktop's socket belongs to the signed-in user; root can't reach it.
    [ "$(id -u)" != 0 ] || die "On a Mac, run this without sudo: sh $0"
elif [ "$(id -u)" != 0 ] && ! docker info >/dev/null 2>&1; then
    if command -v sudo >/dev/null 2>&1; then
        echo "Docker needs root here; asking sudo."
        exec sudo -- sh "$0" "$@"
    fi
    die "Run this as root (sudo sh $0), so it can use docker."
fi

need_value() { [ "$2" -ge 2 ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
    case $1 in
        --data) need_value "$1" $#; DATA=$2; shift ;;
        --data=*) DATA=${1#*=} ;;
        --uid) need_value "$1" $#; USER_ID=$2; shift ;;
        --uid=*) USER_ID=${1#*=} ;;
        --gid) need_value "$1" $#; GROUP_ID=$2; shift ;;
        --gid=*) GROUP_ID=${1#*=} ;;
        --tz) need_value "$1" $#; TZ_VALUE=$2; shift ;;
        --tz=*) TZ_VALUE=${1#*=} ;;
        --name) need_value "$1" $#; NAME=$2; shift ;;
        --name=*) NAME=${1#*=} ;;
        --tag) need_value "$1" $#; TAG=${2#v}; shift ;;
        --tag=*) TAG=${1#*=}; TAG=${TAG#v} ;;
        --https-port) need_value "$1" $#; MAC_HTTPS_PORT=$2; shift ;;
        --https-port=*) MAC_HTTPS_PORT=${1#*=} ;;
        --timeout) need_value "$1" $#; TIMEOUT=$2; shift ;;
        --timeout=*) TIMEOUT=${1#*=} ;;
        -y | --yes) ASSUME_YES=1 ;;
        -n | --dry-run) DRY_RUN=1 ;;
        *) die "Unknown option $1 (see --help)" ;;
    esac
    shift
done
case $TIMEOUT in '' | *[!0-9]*) die "--timeout takes whole seconds" ;; esac
case ${MAC_HTTPS_PORT:-0} in *[!0-9]*) die "--https-port takes a port number" ;; esac

# Asks on the terminal, offering a default; without one (or with --yes), takes the default.
ask() {
    prompt=$1
    default=$2
    if [ "$ASSUME_YES" = 1 ] || ! { [ -r /dev/tty ] && [ -w /dev/tty ]; } || ! (: </dev/tty) 2>/dev/null; then
        printf '%s' "$default"
        return 0
    fi
    printf '    %s [%s]: ' "$prompt" "$default" >/dev/tty
    IFS= read -r answer </dev/tty || answer=
    printf '%s' "${answer:-$default}"
}

# The server's time zone as a name like America/New_York, when it can tell.
host_timezone() {
    if [ -n "${TZ:-}" ]; then
        printf '%s' "$TZ"
        return
    fi
    link=$(readlink /etc/localtime 2>/dev/null || true)
    case $link in
        *zoneinfo/*)
            printf '%s' "${link##*zoneinfo/}"
            return
            ;;
    esac
    if [ -s /etc/timezone ]; then
        head -n1 /etc/timezone
        return
    fi
    # Synology DSM keeps the zone's name in synoinfo.conf, and a POSIX rule in /etc/TZ,
    # which the container understands as well.
    if [ -s /etc/TZ ]; then
        head -n1 /etc/TZ
        return
    fi
    printf 'UTC'
}

# The address other devices on the network reach this server at.
lan_ip() {
    if [ "$IS_MAC" = 1 ]; then
        iface=$(route -n get default 2>/dev/null | awk '/interface:/ { print $2; exit }')
        ip=$(ipconfig getifaddr "${iface:-en0}" 2>/dev/null) || ip=
        [ -n "$ip" ] && { printf '%s' "$ip"; return; }
    fi
    ip=$(ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n1) || ip=
    [ -n "$ip" ] || ip=$(hostname -I 2>/dev/null | awk '{ print $1 }') || ip=
    [ -n "$ip" ] || ip=$(ifconfig 2>/dev/null | sed -n 's/.*inet \(addr:\)\{0,1\}\([0-9.]*\).*/\2/p' | grep -v '^127\.' | grep -v '^172\.1[7-9]\.' | head -n1) || ip=
    printf '%s' "$ip"
}

# A file's owner and group, with GNU/BusyBox stat or the BSD stat macOS has.
owner_of() { stat -c "%$1" "$2" 2>/dev/null || stat -f "%$1" "$2" 2>/dev/null || echo 0; }

# The default files folder on a Mac: Attic on the first external drive (a local, visible
# volume under /Volumes, not a network share or a Time Machine disk), else in your home.
mac_default_data() {
    vol=$(mount | sed -n 's/^.* on \(\/Volumes\/.*\) (\([^)]*\))$/\1|\2/p' |
        grep -F 'local' | grep -vF 'nobrowse' | grep -vF 'read-only' | head -n1 | cut -d'|' -f1)
    if [ -n "$vol" ] && [ -w "$vol" ]; then
        printf '%s/Attic' "$vol"
    else
        printf '%s/Attic' "$HOME"
    fi
}

# The file system of the volume holding $1 (or the nearest folder above it that exists),
# like apfs, hfs, exfat, msdos or smbfs.
mac_filesystem() {
    dir=$1
    while [ ! -d "$dir" ] && [ "$dir" != / ]; do dir=$(dirname "$dir"); done
    mnt=$(df -P "$dir" 2>/dev/null | awk 'NR == 2 { sub(/^([^ ]+ +){5}/, ""); print }')
    mount | grep -F " on ${mnt:-/} (" | head -n1 | sed -n 's/.* (\([^,)]*\).*/\1/p'
}

# The name the Mac announces on the network over Bonjour, without .local.
mac_local_name() {
    name=$(scutil --get LocalHostName 2>/dev/null) || name=
    [ -n "$name" ] || name=$(hostname 2>/dev/null | cut -d. -f1)
    printf '%s' "$name" | tr '[:upper:]' '[:lower:]'
}

# ---- 1. Checks -------------------------------------------------------------------------

step "Checking this server"
if [ "$IS_MAC" = 1 ]; then
    command -v docker >/dev/null 2>&1 || die "Docker isn't installed. Install Docker Desktop for Mac from docker.com first, open it once, then run this again."
    docker info >/dev/null 2>&1 || die "Docker Desktop isn't running. Open it, wait until it says it's running, then run this again."
else
    command -v docker >/dev/null 2>&1 || die "Docker isn't installed. On Synology, install Container Manager from the Package Center first."
    docker info >/dev/null 2>&1 || die "Docker isn't running, or this user can't use it."
fi
info "Docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo '(unknown version)')"

if docker inspect --type container "$NAME" >/dev/null 2>&1; then
    image=$(docker inspect --format '{{.Config.Image}}' "$NAME")
    state=$(docker inspect --format '{{.State.Status}}' "$NAME")
    die "Attic is already installed here: the container $NAME ($image) is $state.
       Nothing was changed. To move it to a newer version, use upgrade.sh:
         ${SUDO}sh upgrade.sh
       To install a second copy, pass --name with another name."
fi

HOSTNAME_SHORT=$(hostname 2>/dev/null | cut -d. -f1)
[ "$IS_MAC" = 1 ] && HOSTNAME_SHORT=$(mac_local_name)
HOST_IP=$(lan_ip)
info "Host:   ${HOSTNAME_SHORT:-unknown}${HOST_IP:+ ($HOST_IP)}"

# ---- 2. Settings -----------------------------------------------------------------------

step "Settings"
[ "$ASSUME_YES" = 1 ] || info "Press Return to keep the value in brackets."
if [ "$IS_MAC" = 1 ]; then
    [ "$ASSUME_YES" = 1 ] || [ -n "$DATA" ] || info "Drives: $(ls /Volumes 2>/dev/null | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
    DATA=${DATA:-$(ask "Files folder" "$(mac_default_data)")}
else
    DATA=${DATA:-$(ask "Files folder" /volume1/Attic)}
fi
case $DATA in /*) ;; *) die "The files folder must be a full path, like /volume1/Attic (got $DATA)" ;; esac
DATA=${DATA%/}

if [ "$IS_MAC" = 1 ]; then
    # Attic keeps file IDs and versions in extended attributes, which only Mac file systems
    # pass through Docker Desktop. exFAT and FAT drives can't hold them.
    fs=$(mac_filesystem "$DATA")
    case $fs in
        apfs | hfs | '') ;;
        smbfs | afpfs | nfs | webdav) die "$DATA is on a network share. Attic needs a drive attached to this Mac, formatted as APFS." ;;
        *) die "$DATA is on a $fs drive. Attic needs a Mac file system: erase the drive as APFS in Disk Utility, or pick another folder." ;;
    esac
    case $DATA in
        /Volumes/*)
            vol=${DATA#/Volumes/}
            vol=/Volumes/${vol%%/*}
            [ -d "$vol" ] || die "$vol isn't mounted. Plug the drive in, or pick another folder."
            ;;
    esac
fi

# The folder's owner is the natural default when it already exists.
if [ -d "$DATA" ]; then
    owner_uid=$(owner_of u "$DATA")
    owner_gid=$(owner_of g "$DATA")
    if [ "${owner_uid:-0}" != 0 ]; then
        INVOKER_UID=$owner_uid
        INVOKER_GID=$owner_gid
    fi
fi
if [ "$INVOKER_UID" = 0 ] && [ -z "$USER_ID" ]; then
    warn "Run with sudo from your own account (not as root), or pass --uid, so files belong to you."
fi
USER_ID=${USER_ID:-$(ask "Run as user ID (owns the files)" "$INVOKER_UID")}
GROUP_ID=${GROUP_ID:-$(ask "Group ID" "$INVOKER_GID")}
TZ_VALUE=${TZ_VALUE:-$(ask "Time zone" "$(host_timezone)")}
case $USER_ID in '' | *[!0-9]*) die "The user ID is a number, like 1026 (got $USER_ID)" ;; esac
case $GROUP_ID in '' | *[!0-9]*) die "The group ID is a number, like 100 (got $GROUP_ID)" ;; esac
[ "$USER_ID" != 0 ] || die "Attic doesn't run as root. Pass --uid with your NAS user's ID (id -u shows it)."

IMAGE=$IMAGE_REPO:$TAG
user_name=$(awk -F: -v u="$USER_ID" '$3 == u { print $1; exit }' /etc/passwd 2>/dev/null || true)
[ -n "$user_name" ] || user_name=$(id -nu "$USER_ID" 2>/dev/null || true)

if [ "$IS_MAC" = 1 ]; then
    # Docker Desktop maps ports, and Attic's addresses carry the port it listens on, so
    # both sides use the same one: 443 unless something on the Mac already has it.
    if [ -z "$MAC_HTTPS_PORT" ]; then
        MAC_HTTPS_PORT=443
        if nc -z -G 1 127.0.0.1 443 >/dev/null 2>&1; then MAC_HTTPS_PORT=8443; fi
    fi
    HTTPS_PORT=$MAC_HTTPS_PORT
fi
info "Files folder: $DATA"
info "Runs as:      $USER_ID:$GROUP_ID${user_name:+ ($user_name)}"
info "Time zone:    $TZ_VALUE"
info "Container:    $NAME, from $IMAGE"
[ "$IS_MAC" = 1 ] && info "Address:      $HOSTNAME_SHORT.local (HTTP 8080, HTTPS $HTTPS_PORT)"

# ---- 3. Folder -------------------------------------------------------------------------

step "Preparing $DATA"
if [ -d "$DATA" ]; then
    if [ -d "$DATA/.attic" ]; then
        info "It already holds Attic's data (.attic), from an earlier install. It's used as it is: accounts, files and settings carry on."
    elif [ -n "$(ls -A "$DATA" 2>/dev/null)" ]; then
        info "It already has files in it. They're left as they are."
    else
        info "It exists and is empty."
    fi
else
    run mkdir -p "$DATA" || die "Couldn't make $DATA."
    [ "$IS_MAC" = 1 ] || run chown "$USER_ID:$GROUP_ID" "$DATA"
    [ "$DRY_RUN" = 1 ] || info "Made it, owned by $USER_ID:$GROUP_ID."
fi

# ---- 4. Pull and start -----------------------------------------------------------------

step "Pulling $IMAGE"
if [ "$DRY_RUN" = 1 ]; then
    run docker pull "$IMAGE"
else
    docker pull "$IMAGE" || die "Couldn't pull $IMAGE. If the image is private, sign in first: ${SUDO}docker login ghcr.io"
    version=$(docker inspect --type image --format '{{index .Config.Labels "org.opencontainers.image.version"}}' "$IMAGE" 2>/dev/null || true)
    [ -n "$version" ] && [ "$version" != "<no value>" ] && info "Version $version"
fi

step "Starting Attic"
STARTED_AT=$(date +%s)
if [ "$IS_MAC" = 1 ]; then
    # The container's hostname is the Mac's Bonjour name, so the wizard offers <mac>.local.
    set -- --hostname "$HOSTNAME_SHORT" \
        -p 8080:8080 -p "$HTTPS_PORT:$HTTPS_PORT" \
        -e "ATTIC_HTTPS_PORT=$HTTPS_PORT"
else
    set -- --network host
fi
set -- docker run -d --name "$NAME" "$@" \
    --restart unless-stopped \
    -v "$DATA:/data" \
    -e "ATTIC_DATA_HOST_PATH=$DATA" \
    -e "ATTIC_UID=$USER_ID" \
    -e "ATTIC_GID=$GROUP_ID" \
    -e "TZ=$TZ_VALUE" \
    "$IMAGE"
if [ "$DRY_RUN" = 1 ]; then
    run "$@"
else
    if [ "$IS_MAC" = 1 ]; then
        "$@" >/dev/null || die "Couldn't start the container. If Docker said the path isn't shared, add the drive in Docker Desktop's Settings > Resources > File sharing, then run this again."
    else
        "$@" >/dev/null || die "Couldn't start the container. Nothing else was changed."
    fi
fi

if [ "$DRY_RUN" = 1 ]; then
    step "Dry run done. Nothing was changed."
    info "Then it would wait for Attic to start, read the setup token from docker logs $NAME,"
    info "and print the address it gives, with this server's name and IP filled in."
    exit 0
fi

# ---- 5. Wait for the setup token -------------------------------------------------------

step "Waiting for Attic to start (up to ${TIMEOUT}s)"
TOKEN=
LOG=
healthy_since=
deadline=$((STARTED_AT + TIMEOUT))
while [ "$(date +%s)" -lt "$deadline" ]; do
    state=$(docker inspect --format '{{.State.Status}} {{.RestartCount}}' "$NAME" 2>/dev/null) || state="missing 0"
    case $state in
        exited* | dead* | missing*)
            docker logs --tail 30 "$NAME" 2>&1 | sed 's/^/      | /' >&2 || true
            die "Attic stopped right after starting ($state). Its last lines are above; docker logs $NAME has the rest."
            ;;
    esac
    if [ "${state#* }" -gt 3 ]; then
        docker logs --tail 30 "$NAME" 2>&1 | sed 's/^/      | /' >&2 || true
        die "Attic keeps restarting. Its last lines are above; docker logs $NAME has the rest."
    fi
    LOG=$(docker logs "$NAME" 2>&1 || true)
    TOKEN=$(printf '%s\n' "$LOG" | sed -n 's/.*Setup token: *\(ATTC-[A-Z0-9-]*\).*/\1/p' | tail -n1)
    [ -n "$TOKEN" ] && break
    # A folder that was set up before has no token to show: Attic just starts.
    if docker exec "$NAME" curl -fsS --max-time 3 "$HEALTH_URL" >/dev/null 2>&1; then
        healthy_since=${healthy_since:-$(date +%s)}
        [ $(($(date +%s) - healthy_since)) -ge 15 ] && break
    fi
    sleep 2
done

VERSION=$(docker exec "$NAME" curl -fsS --max-time 3 "$HEALTH_URL" 2>/dev/null |
    sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p') || VERSION=
if [ -z "$TOKEN" ] && [ -z "$healthy_since" ]; then
    docker logs --tail 30 "$NAME" 2>&1 | sed 's/^/      | /' >&2 || true
    die "Attic didn't finish starting within ${TIMEOUT}s. It's still running; check docker logs $NAME."
fi
info "Attic ${VERSION:-} is running."

# ---- 6. Summary ------------------------------------------------------------------------

NAME_HOST=${HOSTNAME_SHORT:+$HOSTNAME_SHORT.local}

# The address the log gives: "Continue at ..." in setup mode, "running at ..." once set up.
# Inside a container Attic can't see the NAS's own address, so it writes a placeholder like
# <this computer's address> for the host, which is filled in here. A fresh install starts on
# plain HTTP (port 8080); the wizard moves to HTTPS once it has set up the home network.
log_url=$(printf '%s\n' "$LOG" | sed 's/<[^>]*>/@HOST@/g' | sed -n \
    -e 's/.*Continue at \(https\{0,1\}:\/\/[^ ,]*\).*/\1/p' \
    -e 's/.*is running at \(https\{0,1\}:\/\/[^ ,]*\).*/\1/p' | tail -n1)
if [ -n "$log_url" ]; then
    scheme=${log_url%%://*}
    rest=${log_url#*://}
    hostport=${rest%%/*}
    case $rest in */*) path=/${rest#*/} ;; *) path=/ ;; esac
    url_host=${hostport%:*}
    case $hostport in *:*) port=${hostport##*:} ;; *) port= ;; esac
elif [ -n "$TOKEN" ]; then
    scheme=http url_host=@HOST@ port=8080 path=/setup
else
    scheme=https url_host=@HOST@ port=$HTTPS_PORT path=/
fi
ALT_URL=
if [ "$url_host" = @HOST@ ]; then
    url_host=${NAME_HOST:-${HOST_IP:-<this server>}}
    if [ -n "$HOST_IP" ] && [ "$url_host" != "$HOST_IP" ]; then
        ALT_URL=$scheme://$HOST_IP${port:+:$port}$path
    fi
fi
SETUP_URL=$scheme://$url_host${port:+:$port}$path

hours=$(printf '%s\n' "$LOG" | sed -n 's/.*token expires in \([0-9]*\) hour.*/\1/p' | tail -n1)
hours=${hours:-24}
expires_epoch=$(($(date +%s) + hours * 3600))
EXPIRES=$(date -d "@$expires_epoch" '+%a %b %d, %H:%M %Z' 2>/dev/null ||
    date -r "$expires_epoch" '+%a %b %d, %H:%M %Z' 2>/dev/null || echo "in $hours hours")

# A box sized to its longest line (the lines are plain ASCII, so length is width).
box() {
    width=0
    for line in "$@"; do [ ${#line} -gt "$width" ] && width=${#line}; done
    border=$(printf '%*s' $((width + 4)) '' | sed 's/ /─/g')
    printf '\n  ┌%s┐\n' "$border"
    for line in "$@"; do
        printf '  │  %s%*s  │\n' "$line" $((width - ${#line})) ''
    done
    printf '  └%s┘\n' "$border"
}

# Where the wizard moves to once its Network step has started HTTPS: 443, or 8443 when the
# NAS already serves 443 (Synology DSM does).
HTTPS_NEXT=
if [ "$scheme" = http ] && [ -n "$TOKEN" ]; then
    next_port=$HTTPS_PORT
    if [ "$IS_MAC" = 1 ]; then
        next_port=$HTTPS_PORT
    elif command -v netstat >/dev/null 2>&1 && ! netstat -ltn 2>/dev/null | grep -q '[:.]443[[:space:]]'; then
        next_port=443
    fi
    HTTPS_NEXT=https://${NAME_HOST:-${HOST_IP:-<this server>}}
    [ "$next_port" = 443 ] || HTTPS_NEXT=$HTTPS_NEXT:$next_port
fi

if [ -n "$TOKEN" ]; then
    set -- "Attic ${VERSION:-} is installed and waiting to be set up" "" "Open:        $SETUP_URL"
    [ -z "$ALT_URL" ] || set -- "$@" "         or  $ALT_URL"
    set -- "$@" "Setup token: $TOKEN" "Expires:     $EXPIRES"
    [ -z "$HTTPS_NEXT" ] || set -- "$@" "" "After the Network step, setup moves to" "             $HTTPS_NEXT"
    box "$@"
    if [ -n "$HTTPS_NEXT" ]; then
        first_step="  1. Open the address above from a computer on the same network and enter the
     setup token. After the Network step, the wizard moves you to $HTTPS_NEXT
     and offers Attic's certificate to trust ($HTTPS_NEXT/attic-root.crt).
     Until it's trusted, your browser warns that the connection isn't private:
     continue anyway (it's your own server)."
    else
        first_step="  1. Open the address above from a computer on the same network and enter the
     setup token. If your browser warns that the connection isn't private, continue
     anyway (it's your own server) or trust Attic's certificate from /attic-root.crt."
    fi
    cat <<EOF

${BOLD}Next steps${RESET}
$first_step
  2. Follow the wizard: storage, home network, your owner account with an
     authenticator code, remote access, and invites for your family.
  3. On the last page, download ${BOLD}settings.json${RESET} and keep it with your backups.

${DIM}The token lasts $hours hours, until setup is done. To get a new one, restart Attic:
  ${SUDO}docker restart $NAME && ${SUDO}docker logs $NAME
Files live in $DATA. To upgrade later: ${SUDO}sh upgrade.sh${RESET}
EOF
else
    box "Attic ${VERSION:-} is running" \
        "" \
        "Open:  $SETUP_URL" \
        "" \
        "This files folder was already set up, so there's no" \
        "setup token: sign in with your existing account."
    printf '\n%sTo upgrade later: %ssh upgrade.sh%s\n' "$DIM" "$SUDO" "$RESET"
fi

if [ "$IS_MAC" = 1 ]; then
    cat <<EOF

${BOLD}Running on a Mac${RESET}
  - In Docker Desktop's Settings > General, turn on "Start Docker Desktop when you sign
    in", and let this Mac sign in on its own after a restart, so Attic comes back.
  - In System Settings > Energy, turn on "Prevent automatic sleeping when the display
    is off". Attic can't answer while the Mac sleeps.
  - The apps can't find this server over Bonjour from inside Docker Desktop: type
    $HOSTNAME_SHORT.local in them.
EOF
    case $DATA in
        /Volumes/*) printf '  - Keep the drive plugged in. If Attic is stopped after a restart because the drive\n    mounted late, start it again: docker start %s\n' "$NAME" ;;
    esac
fi
