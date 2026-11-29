# stream_at_home — munkamenet kontextus

Ez a munkamenet a **`stream_at_home` GitHub-promórepo** fejlesztéséről szól. Nem éles
deployment: a cél egy angol nyelvű, clone-and-run élményt nyújtó repó. Az `arrstack`
és a chatbot-terv külön munkamenetekben van — innen ne módosítsd azokat.

## Döntések

- **LAN-only alapértelmezés**: nincs Cloudflare Tunnel, Tailscale vagy reverse proxy.
- **Minden image `tag@sha256` párosra pinelve**; a `latest` tiltott. Frissítés tudatos szerkesztés + `pull` + `up -d`.
- Egy adatgyökér: `${MEDIA_ROOT}`, alapértelmezés `/srv/stream-at-home`; `MEDIA_ROOT=/path ./install.sh` felülírja.
- A telepítő numerikus UID/GID-t olvas (vagy `SUDO_UID`/`SUDO_GID`), és `PUID`/`PGID`-t ír a `.env`-be; Docker hiányában maga telepíti a Docker CE + Compose plugint.
- Titkok, `.env`, `backups/`, `appdata/` nem kerülnek gitbe; `.env` `chmod 600`.
- **VPN opcionális overlay**: `docker-compose.vpn.yml` csak akkor, ha `VPN_ENABLED=true`. A qBittorrent egyedül megy gluetun WireGuard alá; a WebUI marad a `8080`-on; a Sonarr/Radarr továbbra is `qbittorrent:8080`-t használ (network alias). `!reset []` miatt Compose **≥ 2.24** kell.
- Ingyenes VPN torrentelésre nem javasolható: ProtonVPN Free és Windscribe Free kizárják a P2P-t. Natív port forwarding: ProtonVPN, PIA, PrivateVPN.
- Portainer nem része a stacknek.

## Verzió és állapot

- `main` lokálisan és remote: **`d30cf75`**; munkafa tiszta.
- Korábbi commitok: `933198a`, `60ffcf3`, `d30cf75`.
- VPN-tesztek zöldek: compose config mindkét módban, install.sh VPN-nel és VPN nélkül, üres kulcs, Compose 2.20 elutasítás.
- Kulcsok: `docs/vpn.md`, `README.md`, `README.hu.md`, `.env.example`, `docker-compose.vpn.yml`.

## Figyelmeztetés

- A GitHub token megjelent a chatben és lejár `2026-12-26 16:17:51 UTC` — rotálás javasolt.
- A `homeserver` repó 404 a tokenhez; oda nem lehet pusholni.

## Ügynökcsapat

A projekt saját ügynökei (`.opencode/agents/`), az alapértelmezett fő ügynök az `orchestrator`:

- **orchestrator** — főnök: teljes build joga van; felbontja a feladatot, alügynököket indít, integrál, commitol.
- **coder** — kód és konfig: compose, `install.sh`, `setup-folders.sh`, `.env.example`.
- **tester** — hibakeresés/tesztelés: olvasó parancsok, hamis harness `/tmp` alatt, titokkeresés.
- **documenter** — `README.md`, `README.hu.md`, `docs/**`.

A fő ügynök csak a három alügynököt indíthatja. Az alügynökök saját fájljaikat szabadon írják, a többibe **ask** joguk van: engedélyt kérnek, nem automatikusan blokkolva.

## Munka módja

- Új változás után: `bash -n install.sh`, `docker compose config`, `docker compose -f docker-compose.yml -f docker-compose.vpn.yml config -q`, `git status`.
- Titokkeresés a diffben: `ghp_`, `github_pat_`, privát kulcs, `WIREGUARD_PRIVATE_KEY=...`.
