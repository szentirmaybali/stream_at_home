#!/usr/bin/env bash
# Create the two data trees:
#   APPDATA_ROOT — app configs + Immich Postgres (usually the system disk)
#   DATA_ROOT    — torrents, media, Immich library + model cache (external drive)
# Called by install.sh, but safe to run standalone as well.
set -euo pipefail
umask 002

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_DIR"

# Values passed by install.sh win over values in .env.
CALLER_APPDATA_ROOT="${APPDATA_ROOT:-}"
CALLER_DATA_ROOT="${DATA_ROOT:-}"
CALLER_PUID="${PUID:-}"
CALLER_PGID="${PGID:-}"

if [ -f .env ]; then
  set -a
  # shellcheck disable=SC1091
  . ./.env
  set +a
fi

APPDATA_ROOT="${CALLER_APPDATA_ROOT:-${APPDATA_ROOT:-}}"
DATA_ROOT="${CALLER_DATA_ROOT:-${DATA_ROOT:-}}"
PUID="${CALLER_PUID:-${PUID:-}}"
PGID="${CALLER_PGID:-${PGID:-}}"

if [ -n "${MEDIA_ROOT:-}" ]; then
  printf 'Note: MEDIA_ROOT is deprecated; use APPDATA_ROOT and DATA_ROOT instead.\n' >&2
fi

# Fall back to the invoking user; when run via sudo, use the caller.
APPDATA_ROOT="${APPDATA_ROOT:-/home/${SUDO_USER:-$(id -un)}/appdata}"
DATA_ROOT="${DATA_ROOT:-/srv/stream-at-home-data}"

# Fall back to the invoking user's numeric IDs for PUID/PGID.
if [ -z "$PUID" ] || [ -z "$PGID" ]; then
  if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_UID:-}" ] && [ "${SUDO_UID:-0}" -ne 0 ]; then
    PUID="${PUID:-$SUDO_UID}"
    PGID="${PGID:-${SUDO_GID:-$SUDO_UID}}"
  else
    PUID="${PUID:-$(id -u)}"
    PGID="${PGID:-$(id -g)}"
  fi
fi

printf 'App data root: %s\n' "$APPDATA_ROOT"
printf 'Large data root: %s (owner %s:%s)\n' "$DATA_ROOT" "$PUID" "$PGID"

if [ "$(id -u)" -ne 0 ]; then
  if [ "$(id -u)" -ne "$PUID" ] || [ "$(id -g)" -ne "$PGID" ]; then
    printf 'ERROR: PUID:PGID %s:%s does not match the current user (%s:%s).\n' \
      "$PUID" "$PGID" "$(id -u)" "$(id -g)" >&2
    printf 'Run this script with sudo, or set PUID/PGID to the current user.\n' >&2
    exit 1
  fi
fi

for root in "$APPDATA_ROOT" "$DATA_ROOT"; do
  if [ ! -d "$root" ]; then
    mkdir -p "$root"
    if [ "$(id -u)" -eq 0 ]; then
      chown "$PUID:$PGID" "$root"
      chmod 2775 "$root"
    fi
  fi
done

# Create only missing directories, already with the target ownership.
# Existing directories are left untouched so running containers keep theirs
# (for example the Immich Postgres data directory owned by the postgres user).
create_dir() {
  local dir="$1"
  [ -d "$dir" ] && return 0
  if [ "$(id -u)" -eq 0 ]; then
    install -d -m 2775 -o "$PUID" -g "$PGID" "$dir"
  else
    mkdir -p "$dir"
  fi
}

APPDATA_DIRS=(
  "$APPDATA_ROOT/appdata"
  "$APPDATA_ROOT/appdata/sonarr"
  "$APPDATA_ROOT/appdata/radarr"
  "$APPDATA_ROOT/appdata/prowlarr"
  "$APPDATA_ROOT/appdata/qbittorrent"
  # LinuxServer qBittorrent reads /config/qBittorrent/config/qBittorrent.conf;
  # prepare the directory so install.sh can seed the default save paths there.
  "$APPDATA_ROOT/appdata/qbittorrent/qBittorrent"
  "$APPDATA_ROOT/appdata/qbittorrent/qBittorrent/config"
  "$APPDATA_ROOT/appdata/jellyfin"
  "$APPDATA_ROOT/immich"
  "$APPDATA_ROOT/immich/postgres"
)

DATA_DIRS=(
  "$DATA_ROOT/torrents"
  "$DATA_ROOT/torrents/completed"
  "$DATA_ROOT/torrents/incomplete"
  "$DATA_ROOT/media"
  "$DATA_ROOT/media/Movies"
  "$DATA_ROOT/media/TV Shows"
  "$DATA_ROOT/immich"
  "$DATA_ROOT/immich/library"
  "$DATA_ROOT/immich/model-cache"
)

for dir in "${APPDATA_DIRS[@]}" "${DATA_DIRS[@]}"; do
  create_dir "$dir"
done

# Both roots and every directory we manage get the target ownership and
# setgid bit, so files created later inherit the group. A recursive chown is
# deliberately avoided: containers own some files themselves (Immich
# Postgres), and torrents/media can hold millions of files.
if [ "$(id -u)" -eq 0 ]; then
  chown "$PUID:$PGID" \
    "$APPDATA_ROOT" "$DATA_ROOT" \
    "${APPDATA_DIRS[@]}" "${DATA_DIRS[@]}"
  chmod 2775 \
    "$APPDATA_ROOT" "$DATA_ROOT" \
    "${APPDATA_DIRS[@]}" "${DATA_DIRS[@]}"
fi

printf 'Directories are ready.\n'
