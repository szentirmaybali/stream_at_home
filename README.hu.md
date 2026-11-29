# stream_at_home

[English](README.md) | **Magyar**

Kis, **csak LAN-on elérhető** streaming stack Linux Mint VM-en: Sonarr, Radarr,
Prowlarr, qBittorrent, Jellyfin és Immich. Nincs Cloudflare Tunnel, nincs
Tailscale, nincs reverse proxy — minden közvetlenül a VM IP-jén hallgat. VPN
alapból szintén nincs; opcionálisan a torrentforgalom alá tehető, lásd lentebb.

Az adatok egy külön meghajtón vannak, amit a `MEDIA_ROOT` alá csatolsz
(alapértelmezés: `/srv/stream-at-home`, a fő hoston ennek a `/data` felel meg).
A repository **csak** a Compose fájlt, a telepítőt és ezt a dokumentációt
tartalmazza — titkok, konfigok és médiák nem kerülnek gitbe.

## Tartalom

| Szolgáltatás | Port | Szerep |
|---|---:|---|
| Sonarr | 8989 | Sorozatok kezelése |
| Radarr | 7878 | Filmek kezelése |
| Prowlarr | 9696 | Indexerek kezelése, Sonarr/Radarr felé szinkron |
| qBittorrent | 8080 | Letöltő (6881 TCP+UDP a torrent forgalomhoz) |
| Jellyfin | 8096 | Streaming |
| Immich | 2283 | Fotók és videók |

Minden image **tag + digest** párosra van rögzítve a
`docker-compose.yml`-ben. A verziók 2026-11-23-as legújabb stabil kiadások:

- Sonarr `4.0.20.3014-ls6`, Radarr `7.0.3.10918-ls328`,
  Prowlarr `3.0.2.5780-ls169`, qBittorrent `5.3.0_v2.1.2-ls488`,
  Jellyfin `12.4ubu2604-ls60`
- Immich `v3.4.2` (+ machine-learning, Postgres 14, Valkey 9.2.1)

## Telepítés

Előfeltétel: Linux Mint 21/22 (Ubuntu/Debian alap), x86_64, kb. 4 GB RAM,
egy adatmeghajtó a `MEDIA_ROOT` alatt (alapértelmezés: `/srv/stream-at-home`,
a telepítő létrehozza), sudo jog.

```bash
git clone https://github.com/szentirmaybali/stream_at_home.git
cd stream_at_home
./install.sh
```

Más adatgyökérrel:

```bash
MEDIA_ROOT=/mnt/media ./install.sh
```

A telepítő bármelyik felhasználóval működik: a hívó numerikus UID/GID-jét
(`sudo` esetén `SUDO_UID`/`SUDO_GID`) beírja a `.env` `PUID`/`PGID` értékébe,
és ezzel a tulajdonossal hozza létre az adatkönyvtárakat. A rendszer
időzónáját is kiolvassa. Docker nélküli, tiszta rendszeren a Docker CE-t és a
Compose plugint is telepíti.

A telepítő idempotens:

1. felismeri a hívó felhasználót, és az UID/GID-jét a `.env`-be írja,
2. ellenőrzi a rendszert, és szükség esetén feltelepíti a Docker CE-t +
   Compose plugint a hivatalos repóból (Mint 22 → `noble`, Debian → `debian`),
3. felveszi a felhasználót a `docker` csoportba,
4. létrehozza a `.env`-t az `.env.example` alapján, **véletlenszerű
   `DB_PASSWORD`-t generál**, beállítja az időzónát, majd `chmod 600`-t ad,
5. szükség esetén létrehozza a `MEDIA_ROOT`-ot (root tulajdonú szülő esetén
   `sudo`-val), majd az adatkönyvtárakat a cél-UID/GID tulajdonlással
   (`setup-folders.sh`),
6. letölti a pinelt image-eket, elindítja a stacket,
7. megvárja, hogy mind a hat HTTP végpont válaszoljon, majd kiírja az URL-eket.

Nem interaktív (pl. SSH-s) futtatáshoz:

```bash
SUDO_PASS=jelszo ./install.sh
```

A `SUDO_PASS` csak a sudo hitelesítésre szolgál, nem kerül fájlba, logba vagy
commitba. Interaktív terminálban egyszerűen `./install.sh` — a sudo maga kér
jelszót.

### Opcionális: VPN a torrent alá

A stack VPN nélkül is teljesen működik, de a torrentforgalom az, amit az
internetszolgáltató jellemzően lát. Ehhez van egy külön Compose fájl, ami a
qBittorrentet gluetun WireGuard-alagútja mögé teszi:

```bash
VPN_ENABLED=true
VPN_SERVICE_PROVIDER=custom            # vagy protonvpn, "private internet access", ...
WIREGUARD_PRIVATE_KEY=...
WIREGUARD_ADDRESSES=10.2.0.2/32
WIREGUARD_PUBLIC_KEY=...
VPN_ENDPOINT_IP=203.0.113.10
VPN_ENDPOINT_PORT=51820
```

Ezután `./install.sh` — a telepítő észleli a `VPN_ENABLED=true`-t, és magától
hozzáadja a `docker-compose.vpn.yml` overlay-t. Telepítő nélkül:

```bash
docker compose -f docker-compose.yml -f docker-compose.vpn.yml up -d
```

A qBittorrent a gluetun hálózati névterében fut, tehát nem tud kikerülni az
alagutat: a WebUI marad a `:8080`-on, a Sonarr/Radarr továbbra is a
`qbittorrent:8080` címet használja, és ha az alagút elszáll, nincs forgalom —
nem szivárog ki a lakásos IP.

Az **ingyenes csomagok ide nem jók**: a ProtonVPN Free és a Windscribe Free is
kizárja a P2P-t. A szolgáltatókról (port forwarding), a kill switch
teszteléséről és a hibakeresésről a [docs/vpn.md](docs/vpn.md) szól.

## Adatok

```text
${MEDIA_ROOT}/
├── appdata/
│   ├── sonarr/
│   ├── radarr/
│   ├── prowlarr/
│   ├── qbittorrent/
│   └── jellyfin/
├── media/
│   ├── Movies/
│   └── TV Shows/
├── torrents/
│   ├── completed/
│   └── incomplete/
└── immich/
    ├── library/        # feltöltött fotók
    ├── postgres/       # Immich adatbázis
    └── model-cache/    # ML modellek
```

A konténerek az adatgyökeret részben eltérő útvonalon látják: Sonarr/Radarr
`/data`, Jellyfin `/data/media`, qBittorrent `/data/torrents` néven.
A qBittorrent és a két `*arr` ugyanazt a `/data/torrents/...` útvonalat látja,
ezért az importokhoz nem kell Remote Path Mapping.

## Első beállítás

1. **Sonarr / Radarr** — `Settings > General`, kimásolod az API kulcsot.
2. **Prowlarr** — felveszed az indexereket, majd `Settings > Apps` menüben
   hozzáadod a Sonarrt és a Radarrt az API kulcsukkal. **Konténeren belülről
   a szolgáltatásnevet kell használni**, ne a host IP-jét: Sonarr
   `http://sonarr:8989`, Radarr `http://radarr:7878`. A szinkron után az
   indexerek a két `*arr`-ben is megjelennek.
3. **qBittorrent** — az alapértelmezett `admin` / `admin` jelszót **azonnal
   cseréld ki**! A letöltési útvonal legyen `/data/torrents/completed`, a
   részleges letöltéseké `/data/torrents/incomplete`. A Sonarr/Radarr
   letöltőkliense ugyanezeket az útvonalakat használja, a címe pedig
   `qbittorrent:8080` — Remote Path Mapping nem kell.
4. **Jellyfin** — könyvtárak: `/data/media/Movies` (Filmek) és
   `/data/media/TV Shows` (Sorozatok).
5. **Immich** — első indításkor admin fiók létrehozása a `2283`-as porton.

## Ismert probléma — Prowlarr 3.x és a BitHUmen

A Prowlarr `3.0.2` hibásan értelmezi a BitHUmen **hibrid torrent** kiadásait
(a „sima” és a hibrid release-ek összevont parse-ja miatt). Ha ilyen találatnál
hibát látsz, két lehetőség:

- a fő stackben bevált `2.7.0` vagy `2.6.5` verzióra állj vissza. A pin-szabály
  itt is érvényes: előbb kérdezd le a digestet
  (`docker buildx imagetools inspect lscr.io/linuxserver/prowlarr:2.7.0`),
  majd a `prowlarr` `image:` sorába `lscr.io/linuxserver/prowlarr:2.7.0@sha256:…`
  kerüljön, és `docker compose pull && docker compose up -d prowlarr`;
- vagy kerüld a hibrid kiadásokat az indexer szintjén.

A fő `arrstack` ezért fut továbbra is `2.6.5`-ön. Az nCore letöltéseket ez a
probléma nem érinti.

## Frissítés

A digestek miatt a `latest` nem frissít magától. A frissítés szándékos:

```bash
# 1. szerkeszd az image sort (új tag + új digest)
docker buildx imagetools inspect lscr.io/linuxserver/sonarr:<uj-tag>
# 2. alkalmazás
docker compose pull
docker compose up -d
```

### Korábbi telepítés frissítése (qBittorrent útvonal)

A qBittorrent korábban a `${MEDIA_ROOT}/torrents` könyvtárat `/torrents` alá
kapta, mostantól `/data/torrents` alá — ugyanoda, ahol a Sonarr/Radarr látja.
A fájlok a lemezen nem mozdulnak el, csak a konténeren belüli útvonal változik,
ezért ez egyszeri, szándékos törés:

1. Indítsd újra a qBittorrentet: `docker compose up -d qbittorrent`.
2. A **qBittorrent → Beállítások → Letöltések** alatt írd át az alap mentési
   útvonalat `/torrents/completed`-ről `/data/torrents/completed`-re, a részleges
   letöltésekét pedig `/torrents/incomplete`-ről `/data/torrents/incomplete`-re.
3. A Sonarr/Radarr qBittorrent kliense `/data/torrents/completed` és
   `/data/torrents/incomplete` legyen, Remote Path Mapping **nélkül**.

Ami még `/torrents/...` alá mutat, az nem fog importálni, amíg át nem írod.

## Mentés

A konfigok és az adatbázisok a meghajtón vannak, a `.env` pedig a repo mellett:

```bash
set -a; . ./.env; set +a

# megállítás (adatbázis konzisztencia miatt)
docker compose down

# mentés (a média és a torrentek kimaradnak, azok nagy fájlok)
mkdir -p backups
tar czf "backups/stream-$(date +%F).tar.gz" -C "$MEDIA_ROOT" appdata immich
cp .env backups/

# visszaállítás
docker compose up -d
```

A `backups/` és a `.env` gitignored. A `DB_PASSWORD` elvesztése esetén az
Immich adatbázisa nem olvasható — a `.env`-t külön, biztonságos helyen is
őrizd meg.

## Biztonság

- A stack **csak LAN-on** hallgat; nincs Cloudflare, nincs nyilvános domain.
- A `6881` port TCP+UDP nyitva van a VM-en a torrent forgalomhoz. Ha nem
  kell WAN-elérés, a routeren ne forwardold, illetve a Compose-ban töröld a
  két `6881` sorát.
- Ha később mégis publikussá tennéd valamelyik UI-t, **előbb** tegyél elé
  hitelesítést (Cloudflare Access, Authelia stb.) — ezek az alkalmazások
  alapból nem alkalmasak közvetlen internetre.

## Hibakeresés

```bash
set -a; . ./.env; set +a   # MEDIA_ROOT a .env-ből
docker compose ps                          # állapot
docker compose logs --tail=100 sonarr      # egy szerviz logja
docker compose logs -f immich-server       # élő log
docker compose restart qbittorrent
sudo ss -tulpn | grep -E '8989|7878|9696|8080|8096|2283'
df -h "$MEDIA_ROOT"                        # meghajtó fogyása
```

Ha a `docker compose` parancs „permission denied”: `newgrp docker`, vagy
jelentkezz ki és vissza a VM-re (a csoporttagság csak új sessionben él).

Ha a `.env` más felhasználóhoz tartozik (a `PUID`/`PGID` nem a te UID/GID-d),
a telepítő leáll. Futtasd a tulajdonos felhasználóként, töröld a `.env`-et az
újrageneráláshoz, vagy írd át benne a `PUID`/`PGID` értéket.
