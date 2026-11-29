#!/usr/bin/env bash
# ============================================================
# stream_at_home — idempotent installer for Debian / Ubuntu / Mint
#
# Usage:
#   ./install.sh                           # sudo prompts on the terminal
#   SUDO_PASS=... ./install.sh             # non-interactive (SSH, cloud-init)
#   DATA_ROOT=/mnt/external ./install.sh   # external drive for the large data
#   APPDATA_ROOT=/home/alice/appdata ./install.sh  # custom config/DB root
#
# Two roots: APPDATA_ROOT holds app configs + Immich Postgres (system disk),
# DATA_ROOT holds torrents, media, Immich library and model cache (external
# drive). Torrents and media stay on one filesystem so hardlinks work.
#
# The installer detects the invoking user and writes that user's
# UID/GID into .env, so it is not tied to UID 1000 or to a fixed
# account name. The sudo password is never written to disk, .env,
# logs or git.
# ============================================================
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_DIR"

# DATA_ROOT=/path ./install.sh overrides the value from .env / the template.
REQUESTED_DATA_ROOT="${DATA_ROOT:-}"
# APPDATA_ROOT=/path ./install.sh overrides the home-based default.
REQUESTED_APPDATA_ROOT="${APPDATA_ROOT:-}"
DEFAULT_DATA_ROOT="/srv/stream-at-home-data"

log()  { printf '\n\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\n\033[1;33m!\033[0m  %s\n' "$*"; }
die()  { printf '\n\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# Read one KEY=value line from .env without executing the whole file.
env_value() {
  local key="$1"
  [ -f .env ] || return 0
  sed -n "s/^${key}=//p" .env | tail -n 1
}

# Escape a value for the right-hand side of a sed |...| expression.
sed_escape() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }

# Create or update one key in .env, preserving everything else.
set_env_key() {
  local key="$1" value="$2" esc
  esc="$(sed_escape "$value")"
  if grep -q "^${key}=" .env; then
    sed -i "s|^${key}=.*|${key}=${esc}|" .env
  else
    printf '%s=%s\n' "$key" "$value" >> .env
  fi
}

# Accept only absolute paths; strip trailing slashes (but keep "/").
absolute_path() {
  local p="$1"
  case "$p" in
    /*) ;;
    *) return 1 ;;
  esac
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  printf '%s' "$p"
}

# Show mounted filesystems so the user can pick the external drive.
# System partitions and virtual filesystems are hidden; /home is shown but
# labelled in the prompt as usually being the system disk.
list_mountpoints() {
  if command -v lsblk >/dev/null 2>&1; then
    lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT -nr 2>/dev/null \
      | awk '$4 != "" && $4 != "/" && $4 !~ /^\/(boot|efi|proc|sys|dev|run|snap)(\/|$)/ && $3 !~ /^(squashfs|tmpfs|overlay)$/ { printf "  %-32s %s (%s, %s)\n", $4, $1, $2, $3 }'
  elif command -v findmnt >/dev/null 2>&1; then
    findmnt -rn -o TARGET,SOURCE,FSTYPE,SIZE 2>/dev/null \
      | awk '$1 != "/" && $1 !~ /^\/(boot|efi|proc|sys|dev|run|snap)(\/|$)/ && $3 !~ /^(squashfs|tmpfs|overlay)$/ { printf "  %-32s %s (%s, %s)\n", $1, $2, $4, $3 }'
  fi
  return 0
}

# ------------------------------------------------------------
# 1. Target user — whoever invoked the installer
# ------------------------------------------------------------
if [ "$(id -u)" -eq 0 ]; then
  # sudo ./install.sh keeps the caller in SUDO_UID/SUDO_GID.
  if [ -n "${SUDO_UID:-}" ] && [ "${SUDO_UID:-0}" -ne 0 ]; then
    TARGET_UID="$SUDO_UID"
    TARGET_GID="${SUDO_GID:-$(id -g "$SUDO_UID" 2>/dev/null || echo "$SUDO_UID")}"
    TARGET_USER="${SUDO_USER:-uid-${TARGET_UID}}"
  else
    # Plain root (su -, root shell): use the owner of the checkout.
    REPO_OWNER_UID="$(stat -c '%u' "$REPO_DIR" 2>/dev/null || echo 0)"
    REPO_OWNER_GID="$(stat -c '%g' "$REPO_DIR" 2>/dev/null || echo 0)"
    if [ "$REPO_OWNER_UID" -ne 0 ]; then
      TARGET_UID="$REPO_OWNER_UID"
      TARGET_GID="$REPO_OWNER_GID"
      TARGET_USER="$(id -un "$TARGET_UID" 2>/dev/null || echo "uid-${TARGET_UID}")"
    else
      TARGET_UID=0
      TARGET_GID=0
      TARGET_USER=root
    fi
  fi
else
  TARGET_UID="$(id -u)"
  TARGET_GID="$(id -g)"
  TARGET_USER="$(id -un 2>/dev/null || echo "uid-${TARGET_UID}")"
fi

# Remember whether the target user has a passwd entry (needed for usermod).
if getent passwd "$TARGET_USER" >/dev/null 2>&1; then
  HAS_PASSWD_ENTRY=1
else
  HAS_PASSWD_ENTRY=0
fi

if [ "$TARGET_UID" -eq 0 ]; then
  warn "Running as root: the stack will write files as root. A normal user with sudo is recommended."
fi

log "User: ${TARGET_USER} (UID:GID ${TARGET_UID}:${TARGET_GID})"

# ------------------------------------------------------------
# 1b. Storage roots — configs/DB on the system disk, big data external
# ------------------------------------------------------------
LEGACY_MEDIA_ROOT="$(env_value MEDIA_ROOT)"
if [ -n "$LEGACY_MEDIA_ROOT" ]; then
  warn "This .env still has MEDIA_ROOT=${LEGACY_MEDIA_ROOT}, which is no longer used.
       App configs and Immich Postgres now live under APPDATA_ROOT; torrents,
       media and the rest of Immich live under DATA_ROOT. Move your data once,
       then remove the old line (or regenerate .env)."
fi

DEFAULT_APPDATA_ROOT="/home/${TARGET_USER}/appdata"
if [ "$TARGET_UID" -eq 0 ]; then
  ROOT_HOME="$(getent passwd root 2>/dev/null | cut -d: -f6)"
  DEFAULT_APPDATA_ROOT="${ROOT_HOME:-/root}/appdata"
  warn "No regular sudo caller found: app data will live in ${DEFAULT_APPDATA_ROOT}."
fi

APPDATA_ROOT_VALUE="${REQUESTED_APPDATA_ROOT:-$(env_value APPDATA_ROOT)}"
[ -n "$APPDATA_ROOT_VALUE" ] || APPDATA_ROOT_VALUE="$DEFAULT_APPDATA_ROOT"
APPDATA_ROOT_VALUE="$(absolute_path "$APPDATA_ROOT_VALUE")" \
  || die "APPDATA_ROOT must be an absolute path: ${APPDATA_ROOT_VALUE}"

DATA_ROOT_VALUE="${REQUESTED_DATA_ROOT:-$(env_value DATA_ROOT)}"
if [ -z "$DATA_ROOT_VALUE" ]; then
  if [ -t 0 ]; then
    printf '\n'
    log "Mounted filesystems (system partitions omitted):"
    list_mountpoints || true
    printf '  /home is usually on the system disk — pick it only if you really want it.\n'
    printf '\n'
    read -r -p "Data drive mountpoint for torrents/media/Immich (DATA_ROOT) [${DEFAULT_DATA_ROOT}]: " DATA_ROOT_VALUE
    [ -n "$DATA_ROOT_VALUE" ] || DATA_ROOT_VALUE="$DEFAULT_DATA_ROOT"
  else
    DATA_ROOT_VALUE="$DEFAULT_DATA_ROOT"
    warn "No DATA_ROOT given and no TTY: using ${DATA_ROOT_VALUE}. Re-run with DATA_ROOT=/mnt/external ./install.sh if your large data lives elsewhere."
  fi
fi
DATA_ROOT_VALUE="$(absolute_path "$DATA_ROOT_VALUE")" \
  || die "DATA_ROOT must be an absolute path: ${DATA_ROOT_VALUE}"

log "Storage roots: APPDATA_ROOT=${APPDATA_ROOT_VALUE}, DATA_ROOT=${DATA_ROOT_VALUE}"

# ------------------------------------------------------------
# 2. sudo (or direct execution when already root)
# ------------------------------------------------------------
if [ "$(id -u)" -eq 0 ]; then
  sudo_cmd() { "$@"; }
else
  command -v sudo >/dev/null 2>&1 || die "sudo is required (or run the installer as root)."
  if [ -n "${SUDO_PASS:-}" ]; then
    # Without a tty sudo cannot cache the password, so pass it per call.
    sudo_cmd() { printf '%s\n' "$SUDO_PASS" | sudo -S -p '' "$@"; }
  else
    sudo -v || die "sudo privileges are required to install Docker."
    sudo_cmd() { sudo "$@"; }
  fi
fi

# ------------------------------------------------------------
# 3. Operating system + Docker repository family
# ------------------------------------------------------------
[ -r /etc/os-release ] || die "Cannot read /etc/os-release."
# shellcheck disable=SC1091
. /etc/os-release

case " ${ID:-} ${ID_LIKE:-} " in
  *debian*|*ubuntu*) ;;
  *) die "Unsupported distribution: ${PRETTY_NAME:-${ID:-unknown}}. Debian, Ubuntu or Linux Mint is required." ;;
esac

case "${ID:-}" in
  debian)
    DOCKER_REPO="debian"
    CODENAME="${VERSION_CODENAME:-}"
    ;;
  *)
    DOCKER_REPO="ubuntu"
    CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    ;;
esac

[ -n "$CODENAME" ] || die "Cannot determine the release codename (VERSION_CODENAME / UBUNTU_CODENAME)."
log "System: ${PRETTY_NAME:-$ID} (Docker repo: ${DOCKER_REPO}/${CODENAME})"

APT_OPTS=(-y -qq -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -o DPkg::Lock::Timeout=120)
apt_update()  { sudo_cmd env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get update -qq -o DPkg::Lock::Timeout=120; }
apt_install() { sudo_cmd env DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get "${APT_OPTS[@]}" install "$@"; }

# ------------------------------------------------------------
# 4. Docker CE + Compose plugin (installed when missing)
# ------------------------------------------------------------
DOCKER_READY=0
if command -v docker >/dev/null 2>&1 && sudo_cmd docker compose version >/dev/null 2>&1; then
  DOCKER_READY=1
fi

BASE_PKGS=()
command -v curl >/dev/null 2>&1 || BASE_PKGS+=(curl)
command -v gpg >/dev/null 2>&1 || BASE_PKGS+=(gnupg)
command -v openssl >/dev/null 2>&1 || BASE_PKGS+=(openssl)
[ -f /etc/ssl/certs/ca-certificates.crt ] || BASE_PKGS+=(ca-certificates)

if [ "$DOCKER_READY" -eq 0 ]; then
  log "Installing Docker CE + Compose plugin..."
  apt_update
  apt_install ca-certificates curl gnupg openssl

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  curl -fsSL --retry 3 "https://download.docker.com/linux/${DOCKER_REPO}/gpg" -o "$TMP_DIR/docker.asc"
  sudo_cmd install -m 0755 -d /etc/apt/keyrings
  sudo_cmd install -m 0644 "$TMP_DIR/docker.asc" /etc/apt/keyrings/docker.asc

  ARCH="$(dpkg --print-architecture)"
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
    "$ARCH" "$DOCKER_REPO" "$CODENAME" > "$TMP_DIR/docker.list"
  sudo_cmd install -m 0644 "$TMP_DIR/docker.list" /etc/apt/sources.list.d/docker.list

  apt_update
  apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
else
  log "Docker is already installed: $(sudo_cmd docker --version)"
  if [ "${#BASE_PKGS[@]}" -gt 0 ]; then
    log "Installing missing base packages: ${BASE_PKGS[*]}"
    apt_update
    apt_install "${BASE_PKGS[@]}"
  fi
fi

if command -v systemctl >/dev/null 2>&1; then
  sudo_cmd systemctl enable --now docker >/dev/null 2>&1 || warn "Could not enable/start the Docker service automatically."
fi

sudo_cmd docker compose version >/dev/null 2>&1 \
  || die "Docker Compose is not available after installation."

# Compares the installed Compose version against a "major.minor" requirement.
# Only used in an `|| die` context, so no set -e surprises.
compose_version_ge() {
  local required="$1" have
  have="$(sudo_cmd docker compose version --short 2>/dev/null | sed 's/^v//' | head -n 1)"
  [ -n "$have" ] || return 1
  [ "$(printf '%s\n%s\n' "$required" "$have" | sort -V | head -n 1)" = "$required" ]
}

# Add the invoking user to the docker group (takes effect in a new session).
ADDED_TO_DOCKER=0
if [ "$TARGET_UID" -ne 0 ] && [ "$HAS_PASSWD_ENTRY" -eq 1 ] && getent group docker >/dev/null 2>&1; then
  if ! id -nG "$TARGET_USER" | tr ' ' '\n' | grep -qx docker; then
    sudo_cmd usermod -aG docker "$TARGET_USER"
    ADDED_TO_DOCKER=1
  fi
fi

# ------------------------------------------------------------
# 5. .env — generated once, with the detected user and timezone
# ------------------------------------------------------------
detect_timezone() {
  local tz=""
  if command -v timedatectl >/dev/null 2>&1; then
    tz="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
  fi
  if [ -z "$tz" ] && [ -r /etc/timezone ]; then
    tz="$(head -n 1 /etc/timezone | tr -d '[:space:]')"
  fi
  printf '%s' "${tz:-UTC}"
}

if [ ! -f .env ]; then
  [ -f .env.example ] || die ".env.example is missing from ${REPO_DIR}."
  [ -w "$REPO_DIR" ] || die "Cannot write .env in ${REPO_DIR}. Clone the repository as ${TARGET_USER} or fix the permissions."
  cp .env.example .env
  DB_PASS="$(openssl rand -hex 24)"
  TZ_VALUE="$(detect_timezone)"
  sed -i \
    -e "s|^PUID=.*|PUID=${TARGET_UID}|" \
    -e "s|^PGID=.*|PGID=${TARGET_GID}|" \
    -e "s|^TZ=.*|TZ=${TZ_VALUE}|" \
    -e "s|^DB_PASSWORD=.*|DB_PASSWORD=${DB_PASS}|" \
    -e "s|^APPDATA_ROOT=.*|APPDATA_ROOT=$(sed_escape "$APPDATA_ROOT_VALUE")|" \
    -e "s|^DATA_ROOT=.*|DATA_ROOT=$(sed_escape "$DATA_ROOT_VALUE")|" \
    .env
  unset DB_PASS
  log ".env created (PUID:PGID ${TARGET_UID}:${TARGET_GID}, TZ ${TZ_VALUE}, random DB_PASSWORD, APPDATA_ROOT=${APPDATA_ROOT_VALUE}, DATA_ROOT=${DATA_ROOT_VALUE})"
else
  log ".env already exists — keeping it"
fi

if [ -f .env ] && [ ! -w .env ] && [ "$(id -u)" -ne 0 ]; then
  die "Cannot write .env (owned by $(stat -c '%U' .env)). Run the installer as that user or with sudo."
fi

# Refresh both roots on every run (env override wins over an existing .env).
# The obsolete MEDIA_ROOT key is removed so nothing can pick it up later.
if grep -q '^MEDIA_ROOT=' .env; then
  sed -i '/^MEDIA_ROOT=/d' .env
fi
set_env_key APPDATA_ROOT "$APPDATA_ROOT_VALUE"
set_env_key DATA_ROOT "$DATA_ROOT_VALUE"

chmod 600 .env
[ -r .env ] || die ".env is not readable by the current process."
# If the installer ran through sudo, hand .env back to the target user.
if [ "$(id -u)" -eq 0 ] && [ "$TARGET_UID" -ne 0 ]; then
  chown "$TARGET_UID:$TARGET_GID" .env
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

: "${APPDATA_ROOT:?APPDATA_ROOT is not set in .env}"
: "${DATA_ROOT:?DATA_ROOT is not set in .env}"
[[ "$PUID" =~ ^[0-9]+$ ]] || die "PUID in .env is not numeric: $PUID"
[[ "$PGID" =~ ^[0-9]+$ ]] || die "PGID in .env is not numeric: $PGID"

if [ "$PUID" != "$TARGET_UID" ] || [ "$PGID" != "$TARGET_GID" ]; then
  die "Existing .env is configured for PUID:PGID ${PUID}:${PGID}, but ${TARGET_USER} is ${TARGET_UID}:${TARGET_GID}. Run the installer as the data owner, delete .env to regenerate it for this user, or edit PUID/PGID in .env."
fi

# ------------------------------------------------------------
# 5b. Optional VPN overlay — advanced only (docs/vpn.md)
# ------------------------------------------------------------
COMPOSE_FILES=(-f docker-compose.yml)
VPN_ACTIVE=0

if [ "${VPN_ENABLED:-false}" = "true" ]; then
  [ -f docker-compose.vpn.yml ] || die "VPN_ENABLED=true, but docker-compose.vpn.yml is missing from ${REPO_DIR}."
  compose_version_ge 2.24 || die "The VPN overlay needs Docker Compose >= 2.24 (for '!reset'). Installed: $(sudo_cmd docker compose version --short 2>/dev/null || echo unknown)."
  [ -e /dev/net/tun ] || die "/dev/net/tun is missing. Load the module with: sudo modprobe tun"

  [ -n "${VPN_SERVICE_PROVIDER:-}" ] || die "VPN_ENABLED=true, but VPN_SERVICE_PROVIDER is empty in .env (see docs/vpn.md)."
  [ -n "${WIREGUARD_PRIVATE_KEY:-}" ] || die "VPN_ENABLED=true, but WIREGUARD_PRIVATE_KEY is empty in .env (see docs/vpn.md)."

  if [ "$VPN_SERVICE_PROVIDER" = "custom" ]; then
    [ -n "${WIREGUARD_PUBLIC_KEY:-}" ] || die "Provider 'custom' needs WIREGUARD_PUBLIC_KEY in .env."
    [ -n "${VPN_ENDPOINT_IP:-}" ] || die "Provider 'custom' needs VPN_ENDPOINT_IP in .env."
    [ -n "${WIREGUARD_ADDRESSES:-}" ] || die "Provider 'custom' needs WIREGUARD_ADDRESSES in .env."
  fi

  COMPOSE_FILES+=(-f docker-compose.vpn.yml)
  VPN_ACTIVE=1
  log "VPN overlay enabled (advanced): ${VPN_SERVICE_PROVIDER} (port forwarding: ${VPN_PORT_FORWARDING:-off})"
  if [ "${VPN_PORT_FORWARDING:-off}" != "on" ]; then
    warn "Port forwarding is off: downloads work, but seeding will be limited. See docs/vpn.md."
  fi
else
  log "VPN overlay disabled (advanced only; VPN_ENABLED=false)"
fi

compose() { sudo_cmd docker compose "${COMPOSE_FILES[@]}" "$@"; }
COMPOSE_HINT="docker compose ${COMPOSE_FILES[*]}"

# ------------------------------------------------------------
# 6. Storage roots and directory tree
# ------------------------------------------------------------
# Both roots may live on differently mounted filesystems (and often do).
for root in "$APPDATA_ROOT" "$DATA_ROOT"; do
  if [ ! -d "$root" ]; then
    log "Creating root: $root"
    # A szülő root tulajdonú lehet, ezért sudo-val megy (root módban sudo_cmd = "$@").
    sudo_cmd mkdir -p "$root" || die "Cannot create ${root}. Create it manually or pass APPDATA_ROOT=/path / DATA_ROOT=/path."
  fi

  if [ "$(id -u)" -eq 0 ] || [ ! -w "$root" ]; then
    # Keep roots writable for the target UID, even on re-runs.
    sudo_cmd chown "$TARGET_UID:$TARGET_GID" "$root" || die "Cannot chown ${root} to ${TARGET_UID}:${TARGET_GID}."
    sudo_cmd chmod 2775 "$root" || warn "Could not set group-writable permissions on ${root}."
  fi

  [ -w "$root" ] || die "$root exists but is not writable by $(id -un). Fix it with: sudo chown -R ${TARGET_UID}:${TARGET_GID} ${root}"
done

log "Preparing directories in ${APPDATA_ROOT} and ${DATA_ROOT}..."
APPDATA_ROOT="$APPDATA_ROOT" DATA_ROOT="$DATA_ROOT" PUID="$TARGET_UID" PGID="$TARGET_GID" \
  bash "$REPO_DIR/setup-folders.sh"

# Seed the LinuxServer qBittorrent config once. Save/temp paths then match
# what Sonarr/Radarr use, so beginners only have to change the WebUI password.
# An existing (possibly user-edited) config is never overwritten.
QB_CONF="${APPDATA_ROOT}/appdata/qbittorrent/qBittorrent/config/qBittorrent.conf"
if [ ! -e "$QB_CONF" ]; then
  QB_CONF_TMP="$(mktemp)"
  cat > "$QB_CONF_TMP" <<'EOF'
[BitTorrent]
Session\DefaultSavePath=/data/torrents/completed
Session\TempPath=/data/torrents/incomplete
Session\TempPathEnabled=true
EOF
  sudo_cmd install -m 0644 -o "$TARGET_UID" -g "$TARGET_GID" "$QB_CONF_TMP" "$QB_CONF"
  rm -f "$QB_CONF_TMP"
  log "qBittorrent default paths set to /data/torrents/completed and /data/torrents/incomplete"
fi

# ------------------------------------------------------------
# 7. Pull and start
# ------------------------------------------------------------
log "Pulling pinned images..."
compose pull

log "Starting the stack..."
compose up -d --remove-orphans

# ------------------------------------------------------------
# 8. Wait for the HTTP endpoints
# ------------------------------------------------------------
log "Waiting for the services (this can take a few minutes)..."
command -v curl >/dev/null 2>&1 || die "curl is required to wait for the services."

wait_http() {
  local port="$1" path="$2" name="$3" tries="${4:-90}" code="" i
  for i in $(seq 1 "$tries"); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 \
      "http://127.0.0.1:${port}${path}" 2>/dev/null || true)"
    case "$code" in
      200|301|302|303|401|403)
        printf '  OK   %-14s http://127.0.0.1:%s%s\n' "$name" "$port" "$path"
        return 0
        ;;
    esac
    sleep 2
  done
  printf '  FAIL %-14s http://127.0.0.1:%s%s (last code: %s)\n' \
    "$name" "$port" "$path" "${code:-no response}"
  return 1
}

FAILED=0
# With the VPN overlay, qBittorrent starts only after gluetun is healthy,
# and the tunnel handshake can take a while.
QB_TRIES=90
if [ "$VPN_ACTIVE" -eq 1 ]; then
  QB_TRIES=180
fi

wait_http 8989  /ping                     Sonarr        || FAILED=1
wait_http 7878  /ping                     Radarr        || FAILED=1
wait_http 9696  /ping                     Prowlarr      || FAILED=1
wait_http 8080  /                         qBittorrent   "$QB_TRIES" || FAILED=1
wait_http 8096  /health                   Jellyfin      || FAILED=1
wait_http 2283  /api/server/ping          Immich        || FAILED=1

if [ "$VPN_ACTIVE" -eq 1 ] && [ "$FAILED" -ne 0 ]; then
  warn "qBittorrent did not answer. Check the tunnel first:"
  printf '  docker logs --tail=50 gluetun\n'
  printf '  docker exec gluetun wget -qO- https://ipinfo.io/ip\n'
fi

# ------------------------------------------------------------
# 9. Summary
# ------------------------------------------------------------
HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
if [ -z "$HOST_IP" ] && command -v ip >/dev/null 2>&1; then
  HOST_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="src") {print $(i+1); exit}}')"
fi
[ -n "$HOST_IP" ] || HOST_IP="<host-ip>"

log "Containers:"
compose ps

printf '\n'
if [ "$FAILED" -eq 0 ]; then
  printf '\033[1;32mInstallation complete.\033[0m\n'
else
  printf '\033[1;33mThe stack is running, but some endpoints did not answer yet.\033[0m\n'
  printf 'Check the logs with: %s logs --tail=100 <service>\n' "$COMPOSE_HINT"
fi

if [ "$ADDED_TO_DOCKER" -eq 1 ]; then
  printf 'Note: %s was added to the docker group; log out and back in to use docker without sudo.\n' "$TARGET_USER"
fi

cat <<EOF

LAN addresses:
  Sonarr       http://${HOST_IP}:8989
  Radarr       http://${HOST_IP}:7878
  Prowlarr     http://${HOST_IP}:9696
  qBittorrent  http://${HOST_IP}:8080
  Jellyfin     http://${HOST_IP}:8096
  Immich       http://${HOST_IP}:2283

APPDATA_ROOT:  ${APPDATA_ROOT} (app configs + Immich Postgres, system disk)
Data:          ${DATA_ROOT} (torrents, media, Immich library + model cache — large data on the external drive)
Owner:         ${TARGET_USER} (${TARGET_UID}:${TARGET_GID})
Config:        ${REPO_DIR}/.env (chmod 600, gitignored)
Hardlinks:     torrents and media share DATA_ROOT, so imports stay instant.
EOF

if [ "$VPN_ACTIVE" -eq 1 ]; then
  printf 'VPN:           enabled (advanced) - %s (port forwarding: %s)\n' "$VPN_SERVICE_PROVIDER" "${VPN_PORT_FORWARDING:-off}"
  printf '               exit IP: docker exec gluetun wget -qO- https://ipinfo.io/ip\n'
  printf '               docs:    docs/vpn.md\n'
else
  printf 'VPN:           disabled (advanced, only if you need it) - see docs/vpn.md\n'
fi

cat <<EOF

First steps:
  1. Sonarr/Radarr: Settings > General > copy the API key
  2. Prowlarr: add indexers, then Settings > Apps and add Sonarr/Radarr
     using container URLs: http://sonarr:8989 and http://radarr:7878
  3. qBittorrent: open http://${HOST_IP}:8080 and set your own password.
     LSIO 5.x creates a temporary password on first start (see
     'docker logs qbittorrent'); older images use admin/admin. Change it
     immediately under Tools > Options > WebUI > Password.
     Save paths are already set: /data/torrents/completed (completed) and
     /data/torrents/incomplete (incomplete/temp).
  4. Sonarr/Radarr -> Download client -> qBittorrent: host qbittorrent,
     port 8080, and the same paths: /data/torrents/completed and
     /data/torrents/incomplete. Use the WebUI password you just set.
  5. Sonarr/Radarr -> Root folders: /data/media/TV Shows and
     /data/media/Movies.
  6. Jellyfin -> Libraries: /data/media/Movies and /data/media/TV Shows
     (do not add /data/torrents).
  7. Immich: open http://${HOST_IP}:2283 and create the admin account.

Update:        edit the image tag@digest in docker-compose.yml, then
               docker compose pull && docker compose up -d
Backup:        see the "Backup" section of README.md
EOF
