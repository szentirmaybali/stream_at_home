# stream_at_home

[![License: GPL v3](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE)
[![Docker Compose](https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white)](docker-compose.yml)
[![Platform](https://img.shields.io/badge/platform-Linux%20%7C%20Docker-informational)](https://docs.docker.com/engine/install/)
[![Network](https://img.shields.io/badge/network-LAN--only-success)](#design-decisions)

**A LAN-only self-hosted media stack: one Compose file, nine containers, no cloud, no tunnel, no surprise updates.**

Sonarr, Radarr, Prowlarr, qBittorrent, Jellyfin and Immich wired together on a private Docker network, running on a single small Linux box with one data drive. It was built for a Linux Mint VM, but nothing in it is Mint-specific — any Debian/Ubuntu host with Docker will do.

> **English** | [Magyar](README.hu.md)

This repository is the *infrastructure*: the Compose file, the installer, the folder layout and the operational notes. Secrets, configs, databases and media never enter git.

---

## Highlights

- **Automated pipeline** — Prowlarr feeds indexers to Sonarr/Radarr, which grab through qBittorrent and import into a shared media library.
- **Playback that just works** — Jellyfin scans only the finished `Movies` / `TV Shows` folders, never the download directory.
- **Photos included** — Immich runs alongside with its own Postgres, Valkey and machine-learning container.
- **Reproducible** — every image is pinned to `tag@sha256:…`, so a `pull` six months later gives you the same stack.
- **Idempotent installer** — one script installs Docker, creates the `.env` with a generated database password, prepares the folder layout, starts everything and waits for health.
- **Split storage** — `DATA_ROOT` lives on an external drive for large data (torrents, media, Immich library and ML cache); `APPDATA_ROOT` stays on the system disk for app configs and the Immich Postgres database. Hardlinks stay reliable when downloads and the library share the same filesystem under `DATA_ROOT`.
- **VPN opt-in (advanced)** — one extra Compose file puts qBittorrent behind a WireGuard tunnel with a real kill switch, while the rest of the stack stays on the LAN. Not needed for the standard setup; see [Advanced / Optional](#advanced--optional).

---

## Stack

| Service | Container | Port | Role |
|---|---|--:|---|
| Sonarr | `sonarr` | 8989 | TV series automation |
| Radarr | `radarr` | 7878 | Movie automation |
| Prowlarr | `prowlarr` | 9696 | Indexer management, syncs to Sonarr/Radarr |
| qBittorrent | `qbittorrent` | 8080 | Download client |
| | | 6881/tcp + udp | Torrent traffic |
| Jellyfin | `jellyfin` | 8096 | Media server for movies and shows |
| Immich | `immich_server` | 2283 | Photo and video library |
| Immich ML | `immich_machine_learning` | — | Smart search / face recognition |
| Immich DB | `immich_postgres` | — | PostgreSQL 14 + VectorChord |
| Immich cache | `immich_redis` | — | Valkey 9.2.1 |

Pinned versions (2026-11-23): Sonarr `4.0.20.3014-ls6`, Radarr `7.0.3.10918-ls328`,
Prowlarr `3.0.2.5780-ls169`, qBittorrent `5.3.0_v2.1.2-ls488`,
Jellyfin `12.4ubu2604-ls60`, Immich `v3.4.2`, Valkey `9.2.1`, Postgres `14-vectorchord0.4.3-pgvectors0.2.0`.

---

## Architecture

```mermaid
flowchart LR
    subgraph Indexers
        P[Prowlarr<br/>:9696]
    end

    subgraph Automation
        S[Sonarr<br/>:8989]
        R[Radarr<br/>:7878]
    end

    Q[qBittorrent<br/>:8080]
    T[(torrents/<br/>completed · incomplete)]
    M[(media/<br/>Movies · TV Shows)]
    J[Jellyfin<br/>:8096]

    subgraph Photos
        I[Immich<br/>:2283]
        DB[(Postgres)]
        V[(Valkey)]
        ML[Machine Learning]
    end

    P -- indexers --> S
    P -- indexers --> R
    S -- grab --> Q
    R -- grab --> Q
    Q --> T
    T -- import / hardlink --> M
    M -- read-only playback --> J
    I --- DB
    I --- V
    I --- ML

    classDef app fill:#1f6feb22,stroke:#1f6feb,color:#1f6feb;
    classDef store fill:#2da44e22,stroke:#2da44e,color:#2da44e;
    class S,R,P,Q,J,I,ML,DB,V app;
    class T,M store;
```

**Flow:** Prowlarr syncs your indexers into Sonarr and Radarr. Those two search, pick a release, and hand the torrent to qBittorrent. Completed downloads land in `${DATA_ROOT}/torrents/completed`; the arrs import them (hardlink when possible) into `${DATA_ROOT}/media` (same filesystem under `DATA_ROOT`). Jellyfin only ever sees the finished library. Immich stores uploads and ML cache under `DATA_ROOT` while its Postgres data lives under `APPDATA_ROOT`.

---

## Design decisions

**LAN-only by default.** No Cloudflare Tunnel, no Tailscale, no reverse proxy. Every UI listens on the host's LAN IP. That is a deliberate constraint, not an unfinished feature: these tools were never designed to face the internet, and a homelab does not need to.

**The VPN is an optional overlay for advanced users.** The standard, beginner-facing install is LAN-only and needs no tunnel. If you do need to hide torrent egress from your ISP, `docker-compose.vpn.yml` puts **qBittorrent only** behind gluetun's WireGuard tunnel: the container shares the tunnel's network namespace, so it has no route around it, and gluetun's firewall drops packets when the tunnel dies. Jellyfin, Immich and the arrs stay direct, because tunnelling a media server only adds latency and breaks LAN discovery. Details at [Advanced / Optional](#advanced--optional).

**Pin by tag *and* digest.** `latest` tags are banned. Each image line carries an exact tag and `sha256` digest. Upgrades are a conscious edit of that line followed by `pull` and `up -d` — never an accidental side effect of a restart.

**Two roots, one consistent view.** Large data lives on the external drive as `DATA_ROOT`: torrents under `/data/torrents` (seen the same way by qBittorrent and by Sonarr/Radarr), and the media library under `/data/media` for the arrs and Jellyfin. Because those paths match, imports need no Remote Path Mapping and can hardlink when on the same filesystem. App configuration (and Immich’s Postgres data) lives under `APPDATA_ROOT` (often on the system disk) so the big media drive can be formatted or replaced without touching your service configs.

**Containers talk by service name, not host IP.** Prowlarr reaches Sonarr at `http://sonarr:8989`; Sonarr and Radarr reach qBittorrent at `qbittorrent:8080`. Host-published ports are for *you*, not for other containers. (This one is learned the hard way: a container calling `192.168.x.x:8989` often gets nothing, while `sonarr:8989` answers immediately.)

**Idempotent installer, generated secret.** `install.sh` can be re-run safely. It creates `.env` only when missing, derives `PUID`/`PGID` from the invoking user instead of assuming UID 1000, generates a 48-character `DB_PASSWORD`, sets `chmod 600`, and never echoes the secret. Non-interactive sudo is supported via `SUDO_PASS` without writing it anywhere.

**Health checks with real dependencies.** Immich waits for Postgres and Valkey to be healthy before starting. Every HTTP service exposes a health check, and the installer polls six endpoints until they answer.

**Bounded logs.** Docker's `json-file` driver is capped at 10 MB × 3 files per container, so a chatty service cannot fill the disk.

---

## Repository layout

```text
.
├── docker-compose.yml    # 9 services, pinned images, health checks, log caps
├── docker-compose.vpn.yml  # optional (advanced) overlay: qBittorrent behind WireGuard
├── install.sh            # idempotent installer (Docker, .env, folders, qBittorrent paths, start, wait)
├── setup-folders.sh      # creates the folder trees under APPDATA_ROOT and DATA_ROOT
├── .env.example          # template; the real .env is generated and gitignored
├── README.md             # this file
├── README.hu.md          # Hungarian version
├── docs/vpn.md           # (advanced) VPN setup, providers, kill-switch test
├── docs/screenshots/     # screenshots used by the README
└── LICENSE               # GPL-3.0
```

---

## Quick start

### Requirements

| | |
|---|---|
| OS | Debian / Ubuntu / Linux Mint (x86_64 or arm64) |
| Docker | Docker CE + Compose plugin — installed automatically if missing |
| RAM | ~4 GB (Immich ML is the hungry one) |
| Disk | an external/data drive mounted for `DATA_ROOT` (created if missing) |
| Access | a normal user with sudo — the installer reads your UID/GID, nothing is tied to UID 1000 |

### 1. Clone

```bash
git clone https://github.com/szentirmaybali/stream_at_home.git
cd stream_at_home
```

That is the whole preparation. The installer installs Docker if needed, generates secrets, and sets up the folder trees. By default `APPDATA_ROOT` is created under your home directory (for example `/home/youruser/appdata`) for app configs and the Immich Postgres database. `DATA_ROOT` is where large data goes (torrents, media, Immich library and ML cache). If you do not pass anything, the installer will list mounted drives (via `lsblk`/`findmnt` when available) and ask you to choose `DATA_ROOT`. You can also set it explicitly:

```bash
DATA_ROOT=/mnt/media ./install.sh
```

`APPDATA_ROOT` can also be overridden if you want configs on a different disk:

```bash
APPDATA_ROOT=/srv/appdata DATA_ROOT=/mnt/media ./install.sh
```

### 2. Install

```bash
./install.sh
```

For a non-interactive run (e.g. over SSH), where sudo cannot prompt:

```bash
SUDO_PASS=your-sudo-password ./install.sh
```

`SUDO_PASS` is used only for sudo authentication. It is not written to `.env`, not logged, and not committed. On a normal terminal just run `./install.sh` and let sudo ask.

The installer works for **any user**: it takes the caller's numeric UID/GID (or `SUDO_UID`/`SUDO_GID` when started with `sudo`), writes them into `.env` as `PUID`/`PGID`, and creates the data tree with that ownership. It also reads the system timezone instead of assuming one.

### 3. Open the UIs

The installer prints the addresses at the end:

```text
Sonarr       http://<host-ip>:8989
Radarr       http://<host-ip>:7878
Prowlarr     http://<host-ip>:9696
qBittorrent  http://<host-ip>:8080
Jellyfin     http://<host-ip>:8096
Immich       http://<host-ip>:2283
```

### What the installer does

1. Detects the invoking user (or `SUDO_UID`/`SUDO_GID`) and stores that numeric UID/GID in `.env`.
2. Verifies a Debian/Ubuntu-based system and maps it to the right Docker repository (Mint 22 → `noble`, Debian → `debian`).
3. Installs Docker CE + the Compose plugin from Docker's official repository when missing, and starts the Docker service.
4. Adds the user to the `docker` group (effective after the next login).
5. Creates `.env` from `.env.example` with a random `DB_PASSWORD`, the detected UID/GID and the system timezone; `chmod 600`.
6. Determines `APPDATA_ROOT` and `DATA_ROOT` (defaults: `APPDATA_ROOT` under the invoking user’s home, e.g. `/home/<user>/appdata`; `DATA_ROOT` defaults to `/srv/stream-at-home-data` if not set). If you run interactively without setting `DATA_ROOT`, the installer lists mounted drives (using `lsblk`/`findmnt` when available) and prompts you to choose it. `DATA_ROOT=/path ./install.sh` overrides the data root.
7. Creates the required directory trees under `APPDATA_ROOT` and `DATA_ROOT` with the target ownership (existing subdirectories are left alone). Seeds `APPDATA_ROOT/appdata/qbittorrent/qBittorrent/config/qBittorrent.conf` when it is missing with `/data/torrents/completed` and `/data/torrents/incomplete` as save paths; an existing config is never overwritten.
8. Pulls the pinned images, runs `docker compose up -d --remove-orphans`, and polls all six HTTP endpoints (up to ~3 minutes). The summary lists `APPDATA_ROOT` and `DATA_ROOT` and notes that large data lives on the external drive.

The stack runs fine without a VPN. The tunnel is an optional, advanced-only extra — see [Advanced / Optional](#advanced--optional) at the end of this document.

---

## First-run checklist

1. **Sonarr / Radarr** — `Settings → General`, copy the API key.
2. **Prowlarr** — add your indexers, then `Settings → Apps` and add Sonarr and Radarr **using container URLs**:
   - Sonarr: `http://sonarr:8989`
   - Radarr: `http://radarr:7878`

   After sync, the indexers appear in both arrs automatically.
3. **qBittorrent** — change the WebUI password immediately (check the container logs for a temporary password on first start, LSIO 5.x; older images use `admin` / `admin`). Download/save paths are preconfigured to `/data/torrents/completed` and `/data/torrents/incomplete` — no manual setup needed.
4. **Sonarr / Radarr download client** — add qBittorrent at `qbittorrent:8080` and use the same `/data/torrents/completed` / `/data/torrents/incomplete` paths. No Remote Path Mapping is needed: qBittorrent and the arrs see the download directory identically.
5. **Sonarr / Radarr root folders** — `/data/media/TV Shows` and `/data/media/Movies`.
6. **Jellyfin** — add libraries `/data/media/Movies` and `/data/media/TV Shows`. Do not point it at `torrents/`.
7. **Immich** — create the admin account on port `2283`.

> **Path mapping cheat sheet**
>
> | Same file on disk | qBittorrent sees | Sonarr / Radarr see | Jellyfin sees |
> |---|---|---|---|
> | `${DATA_ROOT}/torrents/completed` | `/data/torrents/completed` | `/data/torrents/completed` | — |
> | `${DATA_ROOT}/media/Movies` | — | `/data/media/Movies` | `/data/media/Movies` |
> | `${DATA_ROOT}/media/TV Shows` | — | `/data/media/TV Shows` | `/data/media/TV Shows` |

qBittorrent and the arrs share the same `/data/torrents/...` paths, so the download client settings line up directly — no Remote Path Mapping.

---

## Data layout

```text
${APPDATA_ROOT}/
├── appdata/
│   ├── sonarr/
│   ├── radarr/
│   ├── prowlarr/
│   ├── qbittorrent/
│   └── jellyfin/
└── immich/
    └── postgres/       # Immich database

${DATA_ROOT}/
├── torrents/
│   ├── completed/
│   └── incomplete/
├── media/
│   ├── Movies/
│   └── TV Shows/
└── immich/
    ├── library/        # uploaded photos and videos
    └── model-cache/    # ML models
```

Configs (under `${APPDATA_ROOT}/appdata`) and the Immich Postgres data (under `${APPDATA_ROOT}/immich/postgres`) are the crown jewels. Back them up carefully. Large media and downloads live under `${DATA_ROOT}` and can often be re-acquired, but `${DATA_ROOT}/immich/library` is your photo/video library and should not be treated as disposable.

---

## Day-2 operations

### Status and logs

```bash
set -a; . ./.env; set +a   # APPDATA_ROOT and DATA_ROOT from .env
docker compose ps
docker compose logs --tail=100 sonarr
docker compose logs -f immich-server
docker compose restart qbittorrent
sudo ss -tulpn | grep -E '8989|7878|9696|8080|8096|2283'
df -h "$DATA_ROOT"
```

### Updating an image

Digest pinning means nothing updates by itself. Upgrades are explicit:

```bash
# 1. look up the new tag and digest
docker buildx imagetools inspect lscr.io/linuxserver/sonarr:<new-tag>
# 2. edit the image: line in docker-compose.yml (tag@sha256:…)
# 3. apply
docker compose pull
docker compose up -d
```

### Upgrading from the previous layout (single `MEDIA_ROOT` → split `APPDATA_ROOT`/`DATA_ROOT`)

Older installs used a single `${MEDIA_ROOT}` for everything. The new layout splits data:

- **Move to `APPDATA_ROOT`**: `${MEDIA_ROOT}/appdata` → `${APPDATA_ROOT}/appdata`, and `${MEDIA_ROOT}/immich/postgres` → `${APPDATA_ROOT}/immich/postgres` (create `${APPDATA_ROOT}/immich` if needed). App configs and the Immich Postgres database must stay together under `APPDATA_ROOT`.
- **Move to `DATA_ROOT`**: `${MEDIA_ROOT}/torrents` → `${DATA_ROOT}/torrents`, `${MEDIA_ROOT}/media` → `${DATA_ROOT}/media`, `${MEDIA_ROOT}/immich/library` → `${DATA_ROOT}/immich/library`, and `${MEDIA_ROOT}/immich/model-cache` → `${DATA_ROOT}/immich/model-cache`.
- Stop the stack, copy/move the directories to the new locations (preserve ownership; files can be large), set `APPDATA_ROOT` and `DATA_ROOT` in `.env`, then run `docker compose up -d`.
- qBittorrent save paths must be `/data/torrents/completed` and `/data/torrents/incomplete` inside the container (the installer seeds this for fresh installs). If you carried over an old `qBittorrent.conf`, update those paths in **qBittorrent → Options → Downloads** and ensure Sonarr/Radarr still use `qbittorrent:8080` with no Remote Path Mapping.

### Backup

```bash
set -a; . ./.env; set +a
docker compose down
mkdir -p backups
# Back up app configs and Immich Postgres (from APPDATA_ROOT)
tar czf "backups/stream-appdata-$(date +%F).tar.gz" -C "$APPDATA_ROOT" appdata immich/postgres
# Back up Immich library (from DATA_ROOT) — large; torrents/media are usually re-acquirable
tar czf "backups/stream-immich-library-$(date +%F).tar.gz" -C "$DATA_ROOT" immich/library
cp .env backups/
docker compose up -d
```

Prioritize `${APPDATA_ROOT}/appdata` and `${APPDATA_ROOT}/immich/postgres` (configs and the Immich database). `${DATA_ROOT}/immich/library` is your photos/videos and should be backed up separately (it can be large). `torrents/` and `media/` can often be re-acquired; include them only if you want a full snapshot. `backups/` and `.env` are gitignored.

> Losing `DB_PASSWORD` means losing access to the Immich database. Keep a copy of `.env` somewhere safe, separate from the host.

### Restore

```bash
set -a; . ./.env; set +a
docker compose down
# Restore appdata/postgres into APPDATA_ROOT
tar xzf backups/stream-appdata-YYYY-MM-DD.tar.gz -C "$APPDATA_ROOT"
# Restore Immich library into DATA_ROOT (if you backed it up)
tar xzf backups/stream-immich-library-YYYY-MM-DD.tar.gz -C "$DATA_ROOT"
cp backups/.env .env && chmod 600 .env
docker compose up -d
```

---

## Security notes

- **LAN only.** Nothing is forwarded to the internet by this repo. The `6881` port is open on the host for torrent traffic; do not port-forward it unless you actually need WAN peers.
- **No default passwords.** The database password is generated per install. Set your own qBittorrent WebUI password on first login — the installer preconfigures the save paths but cannot set the password. LSIO 5.x logs a temporary password on first start.
- **Secrets stay out of git.** `.env` is gitignored and `chmod 600`; `.env.example` contains placeholders only.
- **If you ever expose a UI,** put an authenticating proxy in front of it (Cloudflare Access, Authelia, Traefik + forward-auth). None of these apps are safe to publish raw.
- **LinuxServer containers run as the invoking user's UID/GID** (`PUID`/`PGID`, detected and written by the installer), so media and download files stay owned by you rather than root. Immich manages its own storage and database permissions.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `permission denied` on `docker compose` | docker group not active in this shell | `newgrp docker`, or log out and back in |
| `APPDATA_ROOT`/`DATA_ROOT` not set when running compose manually | no `.env` yet | `cp .env.example .env`, set `APPDATA_ROOT` and `DATA_ROOT`, then `docker compose config -q` |
| `.env is configured for PUID:PGID … but … is …` | `.env` was generated by another user | run as that user, delete `.env` to regenerate, or edit `PUID`/`PGID` |
| `permission denied` writing under data paths | drive/filesystem owned by another user | `sudo chown -R $(id -u):$(id -g) "$DATA_ROOT" "$APPDATA_ROOT"` (adjust paths as needed) |
| Sonarr/Radarr cannot reach qBittorrent | host IP used instead of service name | use `qbittorrent:8080` |
| Prowlarr app test fails | same, or wrong API key | use `http://sonarr:8989` / `http://radarr:7878` and paste the API key |
| Immich keeps restarting | Postgres not healthy or wrong `DB_PASSWORD` | `docker compose logs database`, check `.env` was not changed after first start |
| qBittorrent downloads fill the disk | incomplete path was changed or an old config was restored | reset it to the preconfigured `/data/torrents/incomplete`, keep completed imports hardlinked |
| Jellyfin shows nothing | library points to `torrents/` or empty media folders | add `/data/media/Movies` and `/data/media/TV Shows` |

---

## Screenshots

<!--
Drop the images into docs/screenshots/ and uncomment this section.
Suggested files and captions are listed in docs/screenshots/README.md.

| Jellyfin | Sonarr |
|---|---|
| ![Jellyfin library](docs/screenshots/jellyfin-library.png) | ![Sonarr series](docs/screenshots/sonarr-series.png) |

| Prowlarr indexers | Immich timeline |
|---|---|
| ![Prowlarr indexers](docs/screenshots/prowlarr-indexers.png) | ![Immich timeline](docs/screenshots/immich-timeline.png) |
-->

*Screenshots are on the way — the stack is documented first, the pretty pictures second.*

---

## Advanced / Optional

This is optional and intended for advanced users. Beginners should skip this — a normal install needs no VPN.

### Optional: VPN for qBittorrent

Torrent traffic is the one thing you may not want your ISP to see. Set the flag and a WireGuard config in `.env` (the VPN block in `.env.example` is marked "ADVANCED ONLY"):

```bash
VPN_ENABLED=true
VPN_SERVICE_PROVIDER=custom            # or protonvpn, "private internet access", ...
WIREGUARD_PRIVATE_KEY=...
WIREGUARD_ADDRESSES=10.2.0.2/32
WIREGUARD_PUBLIC_KEY=...
VPN_ENDPOINT_IP=203.0.113.10
VPN_ENDPOINT_PORT=51820
```

Requires Docker Compose 2.24 or newer and `/dev/net/tun` on the host. Re-run `./install.sh` — it notices `VPN_ENABLED=true` and adds the overlay automatically, marking it "(advanced)" in the log and summary. Without the installer:

```bash
docker compose -f docker-compose.yml -f docker-compose.vpn.yml up -d
```

qBittorrent then runs inside gluetun's network namespace: the WebUI stays on `:8080`, Sonarr and Radarr keep using `qbittorrent:8080`, and a dead tunnel means no traffic instead of a leak.

Free VPN tiers are **not** usable here — ProtonVPN Free and Windscribe Free both exclude P2P. [docs/vpn.md](docs/vpn.md) covers providers with port forwarding, the kill-switch test and troubleshooting.

---

## License

[GPL-3.0](LICENSE). Use it, fork it, learn from it.
