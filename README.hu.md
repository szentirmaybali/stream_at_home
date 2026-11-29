# stream_at_home

[English](README.md) | **Magyar**

Kis, **csak LAN-on elérhető** streaming stack Linuxon: Sonarr, Radarr,
Prowlarr, qBittorrent, Jellyfin és Immich. Nincs Cloudflare Tunnel, nincs
Tailscale, nincs reverse proxy — minden közvetlenül a host IP-jén hallgat. VPN
alapból szintén nincs, és a normál telepítéshez nem is kell; csak haladóknak
opcionális, lásd a dokumentum végén.

Két adatgyökér van, mert a konfigok és a nagy fájlok igényei különböznek:

- **`APPDATA_ROOT`** — az alkalmazások konfigjai és az Immich Postgres
  adatbázisa. Alapértelmezés szerint a hívó felhasználó homejában van
  (`/home/<user>/appdata`), tehát a rendszerlemezen.
- **`DATA_ROOT`** — a nagy adatok: `torrents/`, `media/`, az Immich
  `library/` és `model-cache/`. Jellemzően külön, felcsatolt meghajtó
  (alapértelmezés: `/srv/stream-at-home-data`). A torrentek és a media
  egyazon fájlrendszeren, a `DATA_ROOT` alatt vannak, ezért a hardlinkos
  importok működnek.

A repository **csak** a Compose fájlokat, a telepítőt és ezt a dokumentációt
tartalmazza — titkok, konfigok, adatbázisok és médiák nem kerülnek gitbe.

## Tartalom

| Szolgáltatás | Konténer | Port | Szerep |
|---|---|---:|---|
| Sonarr | `sonarr` | 8989 | Sorozatok kezelése |
| Radarr | `radarr` | 7878 | Filmek kezelése |
| Prowlarr | `prowlarr` | 9696 | Indexerek kezelése, Sonarr/Radarr felé szinkron |
| qBittorrent | `qbittorrent` | 8080 | Letöltő (6881 TCP+UDP a torrent forgalomhoz) |
| Jellyfin | `jellyfin` | 8096 | Streaming |
| Immich | `immich_server` | 2283 | Fotók és videók |
| Immich ML | `immich_machine_learning` | — | Okos keresés, arcfelismerés |
| Immich DB | `immich_postgres` | — | PostgreSQL 14 + VectorChord |
| Immich cache | `immich_redis` | — | Valkey 9.2.1 |

Minden image **tag + digest** párosra van rögzítve a
`docker-compose.yml`-ben; a `latest` tiltott. A verziók 2026-11-23-as stabil
kiadások:

- Sonarr `4.0.20.3014-ls6`, Radarr `7.0.3.10918-ls328`,
  Prowlarr `3.0.2.5780-ls169`, qBittorrent `5.3.0_v2.1.2-ls488`,
  Jellyfin `12.4ubu2604-ls60`
- Immich `v3.4.2` (+ machine-learning, Postgres 14, Valkey 9.2.1)
- gluetun `v3.41.3` (csak az opcionális VPN overlayben)

## Telepítés

Előfeltétel: Debian / Ubuntu / Linux Mint (x86_64 vagy arm64), kb. 4 GB RAM,
egy felcsatolt adatmeghajtó a `DATA_ROOT` számára, sudo jog. A telepítő
magától létrehozza mindkét gyökeret, ha hiányoznak, és Docker nélküli, tiszta
rendszeren a Docker CE-t + Compose plugint is feltelepíti.

```bash
git clone https://github.com/szentirmaybali/stream_at_home.git
cd stream_at_home
DATA_ROOT=/mnt/media ./install.sh
```

`APPDATA_ROOT` alapértelmezése `/home/<user>/appdata`; ha a konfigokat és a
Postgres adatbázist másik lemezre szeretnéd, ezt is felülírhatod:

```bash
APPDATA_ROOT=/srv/appdata DATA_ROOT=/mnt/media ./install.sh
```

Ha `DATA_ROOT` nincs megadva környezeti változóval vagy a `.env`-ben, akkor
interaktív terminálban a telepítő listázza a felcsatolt meghajtókat
(`lsblk`/`findmnt`, ha elérhetők; a rendszerpartíciók rejtve maradnak, a
`/home` pedig fel van tüntetve, de a szöveg jelzi, hogy általában a rendszerlemez),
és rákérdez a `DATA_ROOT` csatolási pontra. Nem interaktív módban (pl. SSH,
cloud-init, nincs TTY) a `/srv/stream-at-home-data` alapértelmezést használja,
és figyelmeztet, hogy `DATA_ROOT=/mnt/external ./install.sh`-vel mást is
választhatsz. Az `APPDATA_ROOT` nem kérdezősködik: környezeti változó, majd a
`.env`, végül a home-alapú alapértelmezés a sorrend.

A telepítő bármelyik felhasználóval működik: a hívó numerikus UID/GID-jét
(`sudo` esetén `SUDO_UID`/`SUDO_GID`) beírja a `.env` `PUID`/`PGID` értékébe,
és ezzel a tulajdonossal hozza létre a könyvtárakat. A rendszer időzónáját is
kiolvassa; a stack nincs UID 1000-hez kötve.

A telepítő idempotens:

1. felismeri a hívó felhasználót, és az UID/GID-jét a `.env`-be írja,
2. ellenőrzi a rendszert, és szükség esetén feltelepíti a Docker CE-t +
   Compose plugint a hivatalos repóból (Mint 22 → `noble`, Debian → `debian`),
3. felveszi a felhasználót a `docker` csoportba (új bejelentkezéstől él),
4. létrehozza a `.env`-t az `.env.example` alapján, **véletlenszerű
   `DB_PASSWORD`-t generál**, beállítja az időzónát és mindkét gyökeret, majd
   `chmod 600`-t ad; meglévő `.env`-t nem ír felül, csak a két gyökeret
   frissíti benne,
5. létrehozza az `APPDATA_ROOT` és a `DATA_ROOT` gyökeret (root tulajdonú
   szülő esetén `sudo`-val), majd mindkettő alatt a szükséges könyvtárakat a
   cél-UID/GID tulajdonlással (`setup-folders.sh`); a meglévő alkönyvtárok
   tulajdonjogát nem változtatja meg,
6. előre beállítja a qBittorrent letöltési útvonalait az
   `APPDATA_ROOT/appdata/qbittorrent/qBittorrent/config/qBittorrent.conf`-ban:
   `/data/torrents/completed` és `/data/torrents/incomplete` — meglévő konfigot
   nem ír felül,
7. letölti a pinelt image-eket, elindítja a stacket
   (`up -d --remove-orphans`),
8. megvárja, hogy mind a hat HTTP végpont válaszoljon, majd kiírja az URL-eket
   és mindkét gyökeret.

A qBittorrent WebUI jelszavát a telepítő nem tudja beállítani: azt az első
belépéskor kell megváltoztatni.

Nem interaktív (pl. SSH-s) futtatáshoz:

```bash
SUDO_PASS=<sudo-jelszo> ./install.sh
```

A `SUDO_PASS` csak a sudo hitelesítésre szolgál, nem kerül `.env`-be, logba
vagy commitba. Interaktív terminálban egyszerűen `./install.sh` — a sudo maga
kér jelszót.

A stack VPN nélkül is teljesen működik. A WireGuard-alagút csak opcionális,
haladó beállítás — kezdőknek nem kell, részletek a dokumentum végén, a
[Haladó / Opcionális](#haladó--opcionális) szakaszban.

## Adatok

```text
${APPDATA_ROOT}/                  # konfigok + adatbázis, jellemzően rendszerlemez
├── appdata/
│   ├── sonarr/
│   ├── radarr/
│   ├── prowlarr/
│   ├── qbittorrent/
│   └── jellyfin/
└── immich/
    └── postgres/                 # Immich adatbázis

${DATA_ROOT}/                     # nagy fájlok, jellemzően külső meghajtó
├── torrents/
│   ├── completed/
│   └── incomplete/
├── media/
│   ├── Movies/
│   └── TV Shows/
└── immich/
    ├── library/                  # feltöltött fotók és videók
    └── model-cache/              # ML modellek
```

Az `appdata/` és az `immich/postgres` az `APPDATA_ROOT` alatt a legfontosabb
mentendő adat: konfigok és az Immich adatbázisa. A `media/` és a `torrents/`
újraszerezhető, de a `DATA_ROOT/immich/library` a fotó-/videókönyvtár, ezt
nem szabad elveszteni.

### Útvonalak a konténerekben

A gazdán lévő könyvtárak nem feltétlenül ugyanazon a néven jelennek meg a
konténerekben:

| A gazdán | A konténerben | Látja |
|---|---|---|
| `${APPDATA_ROOT}/appdata/<service>` | `/config` | Sonarr, Radarr, Prowlarr, qBittorrent, Jellyfin |
| `${APPDATA_ROOT}/immich/postgres` | `/var/lib/postgresql/data` | Immich Postgres |
| `${DATA_ROOT}/torrents` | `/data/torrents` | qBittorrent, Sonarr, Radarr |
| `${DATA_ROOT}/media` | `/data/media` | Sonarr, Radarr, Jellyfin |
| `${DATA_ROOT}/immich/library` | `/data` | Immich server |
| `${DATA_ROOT}/immich/model-cache` | `/cache` | Immich machine-learning |

A Sonarr és a Radarr a teljes `DATA_ROOT`-öt `/data` alatt látja, ezért náluk
`/data/torrents/...` és `/data/media/...` is elérhető. A qBittorrent és a két
`*arr` ugyanazt a `/data/torrents/...` útvonalat használja, így az
importokhoz **nincs szükség Remote Path Mappingre**, és a hardlink is működik,
mert a két könyvtár ugyanazon a fájlrendszeren van. Jellyfin csak a kész
`/data/media/...` könyvtárakat látja, a letöltéseket nem.

## Első beállítás

1. **Sonarr / Radarr** — `Settings > General`, kimásolod az API kulcsot.
2. **Prowlarr** — felveszed az indexereket, majd `Settings > Apps` menüben
   hozzáadod a Sonarrt és a Radarrt az API kulcsukkal. **Konténeren belülről
   a szolgáltatásnevet kell használni**, ne a host IP-jét: Sonarr
   `http://sonarr:8989`, Radarr `http://radarr:7878`. A szinkron után az
   indexerek a két `*arr`-ben is megjelennek.
3. **qBittorrent** — **azonnal cseréld ki a WebUI jelszavát**: az LSIO 5.x
   ideiglenes jelszót ír a logba az első indításkor (`docker logs qbittorrent`),
   régebbi image-eknél `admin` / `admin` a belépés. A letöltési útvonalak már be
   vannak állítva: `/data/torrents/completed` és `/data/torrents/incomplete` —
   ezek a `DATA_ROOT/torrents` alá kerülnek, kézzel nem kell beállítani őket.
4. **Sonarr / Radarr letöltőkliens** — qBittorrent, gazdagép `qbittorrent`,
   port `8080`, az előző pontban lévő útvonalakkal és az új WebUI jelszóval.
   Remote Path Mapping nem kell.
5. **Sonarr / Radarr root folderek** — `/data/media/TV Shows` és
   `/data/media/Movies`.
6. **Jellyfin** — könyvtárak: `/data/media/Movies` (Filmek) és
   `/data/media/TV Shows` (Sorozatok). Ne a `torrents/` könyvtárat add hozzá!
7. **Immich** — első indításkor admin fiók létrehozása a `2283`-as porton.

## Frissítés

A digestek miatt a `latest` nem frissít magától. A frissítés szándékos:

```bash
# 1. szerkeszd az image sort (új tag + új digest)
docker buildx imagetools inspect lscr.io/linuxserver/sonarr:<uj-tag>
# 2. alkalmazás
docker compose pull
docker compose up -d
```

### Régi, egygyökeres telepítés átállítása

Korábban a konfigok és a nagy adatok egy gyökér alatt voltak, és a
qBittorrent a torrenteket `/torrents` alá kapta, mostantól `/data/torrents`
alá, ugyanoda, ahol a Sonarr/Radarr látja. A két gyökérre való átálláskor a
fájlokat egyszer kell átköltöztetni:

1. Az `appdata/` és az `immich/postgres` könyvtárat tedd az `APPDATA_ROOT` alá.
2. A `torrents/`, `media/`, `immich/library` és `immich/model-cache` könyvtárat
   tedd a `DATA_ROOT` alá — a torrentek és a media ugyanarra a fájlrendszerre
   kerüljenek, különben a hardlinkos importok nem működnek.
3. Állítsd be mindkét gyökeret a `.env`-ben (vagy add át a telepítőnek:
   `APPDATA_ROOT=/srv/appdata DATA_ROOT=/mnt/media ./install.sh`), és indítsd
   újra a qBittorrentet: `docker compose up -d qbittorrent`. A telepítő a régi,
   elavult gyökeret jelölő sort is eltávolítja a `.env`-ből.
4. Ha régi qBittorrent konfigot vittél át, a **Beállítások → Letöltések** alatt
   írd át az alap mentési útvonalat `/torrents/completed`-ről
   `/data/torrents/completed`-re, a részleges letöltésekét pedig
   `/torrents/incomplete`-ről `/data/torrents/incomplete`-re. A
   Sonarr/Radarr kliense is ezeket a `/data/torrents/...` útvonalakat
   használja, Remote Path Mapping nélkül.

Ami még `/torrents/...` alá mutat, az nem fog importálni, amíg át nem írod.

## Mentés és visszaállítás

### Mentés

A két gyökeret külön kezeld: az `APPDATA_ROOT` kicsi és nélkülözhetetlen, a
`DATA_ROOT` nagy, és a `media/` és `torrents/` újraszerezhető.

```bash
set -a; . ./.env; set +a
docker compose down                       # adatbázis konzisztencia miatt
mkdir -p backups

# konfigok + Immich adatbázis (fontos)
tar czf "backups/appdata-$(date +%F).tar.gz" -C "$APPDATA_ROOT" appdata immich/postgres

# Immich fotók/videók (nagy, de nem újraszerezhető)
tar czf "backups/immich-library-$(date +%F).tar.gz" -C "$DATA_ROOT" immich/library

cp .env backups/
docker compose up -d
```

Teljes pillanatképhez a `DATA_ROOT` alatt a `media` és `torrents` könyvtárakat
is hozzáadhatod egy külön `tar` parancshoz; ezek rendszerint kimaradnak a
kis mentésből. A `backups/` és a `.env` gitignored. A `DB_PASSWORD`
elvesztése esetén az Immich adatbázisa nem olvasható — a `.env`-t külön,
biztonságos helyen is őrizd meg.

### Visszaállítás

```bash
set -a; . ./.env; set +a
docker compose down
tar xzf backups/appdata-YYYY-MM-DD.tar.gz -C "$APPDATA_ROOT"
tar xzf backups/immich-library-YYYY-MM-DD.tar.gz -C "$DATA_ROOT"   # ha van ilyen mentés
cp backups/.env .env && chmod 600 .env
docker compose up -d
```

## Biztonság

- A stack **csak LAN-on** hallgat; nincs Cloudflare, nincs nyilvános domain.
- A qBittorrent WebUI jelszavát az első belépéskor kell beállítani: a telepítő
  az útvonalakat előre beállítja, a jelszót nem állítja be helyetted.
- A `6881` port TCP+UDP nyitva van a hoston a torrent forgalomhoz. Ha nem
  kell WAN-elérés, a routeren ne forwardold, illetve a Compose-ban töröld a
  két `6881` sorát.
- A `.env` `chmod 600` és gitignored; az `.env.example` csak placeholderket
  tartalmaz. Titkok nem kerülnek gitbe.
- Ha később mégis publikussá tennéd valamelyik UI-t, **előbb** tegyél elé
  hitelesítést (Cloudflare Access, Authelia stb.) — ezek az alkalmazások
  alapból nem alkalmasak közvetlen internetre.
- A LinuxServer konténerek a hívó felhasználó UID/GID-jével futnak
  (`PUID`/`PGID`), így a média- és letöltött fájlok a felhasználó tulajdonában
  maradnak. Az Immich saját maga kezeli a tárolási és adatbázisjogokat.

## Hibakeresés

```bash
set -a; . ./.env; set +a   # APPDATA_ROOT és DATA_ROOT a .env-ből
docker compose ps                          # állapot
docker compose logs --tail=100 sonarr      # egy szerviz logja
docker compose logs -f immich-server       # élő log
docker compose restart qbittorrent
sudo ss -tulpn | grep -E '8989|7878|9696|8080|8096|2283'
df -h "$DATA_ROOT"                         # az adatmeghajtó fogyása
df -h "$APPDATA_ROOT"                      # a konfig/DB lemez fogyása
```

Ha a `docker compose` parancs „permission denied”: `newgrp docker`, vagy
jelentkezz ki és vissza a hostra (a csoporttagság csak új sessionben él).

Ha a `docker compose config` hiányzó gyökről panaszkodik: még nincs `.env` —
`cp .env.example .env`, állítsd be az `APPDATA_ROOT`-ot és a `DATA_ROOT`-öt,
majd `docker compose config -q`.

Ha a `.env` más felhasználóhoz tartozik (a `PUID`/`PGID` nem a te UID/GID-d),
a telepítő leáll. Futtasd a tulajdonos felhasználóként, töröld a `.env`-et az
újrageneráláshoz, vagy írd át benne a `PUID`/`PGID` értéket.

Ha a `DATA_ROOT` alá nem tudsz írni, a meghajtó más tulajdonossal van
felcsatolva: `sudo chown -R $(id -u):$(id -g) /path/to/data`.

| Tünet | Ok | Megoldás |
|---|---|---|
| Immich újraindul | Postgres nem egészséges vagy rossz `DB_PASSWORD` | `docker compose logs database`; ellenőrizd, hogy a `.env` nem változott-e az első indítás óta |
| qBittorrent feltölti a lemezt | a részleges letöltések útvonala megváltozott vagy régi konfig került vissza | állítsd vissza `/data/torrents/incomplete`-re, tartsd a kész importokat hardlinkkel |
| Jellyfin nem mutat semmit | a könyvtár a `torrents/`-re mutat vagy üres a media | add hozzá `/data/media/Movies` és `/data/media/TV Shows` könyvtárakat |
| A hardlinkek másolássá válnak | `APPDATA_ROOT` és `DATA_ROOT`, illetve a torrents és a media külön fájlrendszeren van | tartsd a `torrents/` és `media/` könyvtárakat egyazon `DATA_ROOT` alatt |

## Haladó / Opcionális

Ez a rész csak haladó felhasználóknak szól. Kezdőknek nem kell VPN — a normál
telepítéshez nem szükséges, nyugodtan átugorható.

### Opcionális: VPN a torrent alá

A torrentforgalom az, amit az internetszolgáltató jellemzően lát. Ehhez van
egy külön Compose fájl, ami a qBittorrentet gluetun WireGuard-alagútja mögé
teszi (a `.env.example` VPN blokkja is „ADVANCED ONLY” jelöléssel szerepel):

```bash
VPN_ENABLED=true
VPN_SERVICE_PROVIDER=custom            # vagy protonvpn, "private internet access", ...
WIREGUARD_PRIVATE_KEY=...
WIREGUARD_ADDRESSES=10.2.0.2/32
WIREGUARD_PUBLIC_KEY=...
VPN_ENDPOINT_IP=203.0.113.10
VPN_ENDPOINT_PORT=51820
```

Feltétel: Docker Compose 2.24 vagy újabb (a `!reset` miatt), és `/dev/net/tun`
a hoston. Ezután `./install.sh` — a telepítő észleli a `VPN_ENABLED=true`-t,
ellenőrzi a kulcsokat és a verziót, magától hozzáadja a
`docker-compose.vpn.yml` overlay-t, és a logban, valamint a végösszegzésben
„(advanced)” jelöléssel látszódik. Telepítő nélkül:

```bash
docker compose -f docker-compose.yml -f docker-compose.vpn.yml up -d
```

A qBittorrent a gluetun hálózati névterében fut, tehát nem tud kikerülni az
alagutat: a WebUI marad a `:8080`-on, a Sonarr/Radarr továbbra is a
`qbittorrent:8080` címet használja, és ha az alagút elszáll, nincs forgalom —
nem szivárog ki a lakásos IP. Az overlay csak a hálózatot változtatja meg: a
letöltési útvonalak változatlanul a `DATA_ROOT/torrents` alatt vannak
(`/data/torrents/...` a konténerben).

Az **ingyenes csomagok ide nem jók**: a ProtonVPN Free és a Windscribe Free is
kizárja a P2P-t. Port forwardingot natívan csak a ProtonVPN, a PIA és a
PrivateVPN támogat; enélkül a letöltés működik, de a feltöltés korlátozott. A
szolgáltatókról, a kill switch teszteléséről és a hibakeresésről a
[docs/vpn.md](docs/vpn.md) szól.
