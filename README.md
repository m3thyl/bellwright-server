# Bellwright Dedicated Server (Docker)

[![CI](https://github.com/m3thyl/bellwright-server/actions/workflows/ci.yml/badge.svg)](https://github.com/m3thyl/bellwright-server/actions/workflows/ci.yml)
[![Publish](https://github.com/m3thyl/bellwright-server/actions/workflows/publish.yml/badge.svg)](https://github.com/m3thyl/bellwright-server/actions/workflows/publish.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: linux/amd64](https://img.shields.io/badge/platform-linux%2Famd64-lightgrey.svg)](https://github.com/m3thyl/bellwright-server)

Hardened, rootless-ready Docker image and Compose stack for the **Bellwright Dedicated Server** (Steam App ID `4664430`), built on Debian 13 (`trixie`) with pure 64-bit **Wine 11.0**.

- **Container Registry (GHCR):** `ghcr.io/m3thyl/bellwright-server:latest`

## Why This Image

- **Zero-NAT Steam Relay & Crossplay:** Uses official Valve Steam Datagram Relay (`PLATFORM_MODE=Steam`) out of the box with zero router port forwarding, or Epic Online Services (`PLATFORM_MODE=Crossplay`) for mixed Steam and Windows Xbox PC App groups.
- **Live Admin CLI (`bellwright-ctl`):** Save worlds, broadcast announcements, run shutdown countdowns, adjust all 23 gameplay settings live, toggle temporary admin cheats, check updates, and roll back saves without hand-editing files.
- **Declarative Mods & Gameplay Config:** Declare `WORKSHOP_MODS` and `GAME_SETTINGS` in `.env`; mods and settings reconcile automatically on startup.
- **Self-Maintaining Operations:** Deduplicated pre-boot savepoint archives, optional player-safe auto-updates, Discord/Slack webhooks, Prometheus metrics, and `GameThread` deadlock healthchecks.
- **Hardened & NAS-Ready:** Runs rootless under any arbitrary `UID:GID` (`1000:1000`, Unraid `99:100`, TrueNAS `568:568`) with `read_only: true` and `cap_drop: [ALL]`.

## Requirements

| Resource | Requirement |
| --- | --- |
| **CPU** | `x86-64` with **AVX2 (`x86-64-v3`)** — required by UE5 (`BellwrightServer-Win64-Shipping.exe`). On Proxmox/QEMU/KVM VMs, set CPU type to `host` or `x86-64-v3`. |
| **Memory** | `8 GiB` minimum; `16 GiB` recommended (`BELLWRIGHT_MEMORY_LIMIT=16G`). |
| **Disk** | `15+ GiB` free (`~6–8 GiB` install; set `STRIP_PDB_SYMBOLS=1` to reclaim `~2.2 GiB`). |

## Quick Start (Docker Compose)

```bash
# 1. Clone the repository
git clone https://github.com/m3thyl/bellwright-server.git
cd bellwright-server

# 2. Set your server join password (mode 0600, owned by your user)
printf '%s\n' 'replace-with-strong-password' > secrets/server_password
chmod 0600 secrets/server_password

# 3. Start the server (first boot downloads ~8 GiB via SteamCMD; ~2–5 min)
docker compose up -d
docker compose logs -f
```

### Joining Your Server

1. Wait for `[entrypoint] World is ready` in the logs (or `docker inspect` to report `healthy`).
2. Open Bellwright -> **Multiplayer -> Join Game**, enable **Show Password Protected**, search for your `SERVER_NAME` (default: `Bellwright Dedicated Server`), and enter your password.

> **Custom `UID:GID` Hosts:** On standard Linux hosts (`1000:1000`), `game_files/` and `server_data/` work immediately. If you set a custom `BELLWRIGHT_UID`/`BELLWRIGHT_GID` in `.env` (for example `1025:1025` or Unraid `99:100`), run `sudo ./scripts/init-host-dirs.sh` before `docker compose up -d`.

<details>
<summary><strong>Portainer / TrueNAS / Dockge (Compose YAML with <code>SERVER_PASSWORD</code>)</strong></summary>

GUI platforms without local secret files can pass `SERVER_PASSWORD` as an environment variable (strictly redacted from all logs and diagnostics):

```yaml
services:
  bellwright:
    image: ghcr.io/m3thyl/bellwright-server:latest
    platform: linux/amd64
    container_name: bellwright-server
    user: "1000:1000" # TrueNAS: 568:568, Unraid: 99:100
    init: true
    restart: unless-stopped
    stop_grace_period: 45s
    read_only: true
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
    tmpfs: ["/tmp:rw,noexec,nosuid,nodev,size=256m"]
    ports:
      - "7850:7850/udp"
      - "27165:27165/udp"
      - "27265:27265/udp"
    environment:
      TZ: UTC
      SERVER_NAME: "My Bellwright Server"
      SERVER_PASSWORD: "replace-with-strong-password"
      PLATFORM_MODE: Steam
    volumes:
      - ./game_files:/opt/bellwright
      - ./server_data:/data
```

</details>

<details>
<summary><strong>Unraid (UID <code>99:100</code> &amp; Community Apps XML)</strong></summary>

An Unraid Community Apps XML template preconfigured for `99:100` (`nobody:users`), hardened runtime flags, UDP ports, and a masked `SERVER_PASSWORD` field is provided at [contrib/unraid/bellwright-server.xml](contrib/unraid/bellwright-server.xml). Ensure `/mnt/user/appdata/bellwright/game_files` and `/mnt/user/appdata/bellwright/server_data` are owned by `99:100`.

</details>

<details>
<summary><strong>Standalone <code>docker run</code></strong></summary>

```bash
mkdir -p ./game_files ./server_data
docker run -d \
  --name bellwright-server \
  --platform linux/amd64 \
  --user 1000:1000 \
  --init \
  --restart unless-stopped \
  --stop-timeout 45 \
  --read-only \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --tmpfs /tmp:rw,noexec,nosuid,nodev,size=256m \
  --memory 16g \
  --pids-limit 512 \
  -p 7850:7850/udp \
  -p 27165:27165/udp \
  -p 27265:27265/udp \
  -e TZ=UTC \
  -e SERVER_NAME="My Bellwright Server" \
  -e SERVER_PASSWORD="replace-with-strong-password" \
  -v "$(pwd)/game_files:/opt/bellwright" \
  -v "$(pwd)/server_data:/data" \
  ghcr.io/m3thyl/bellwright-server:latest
```

</details>

## Networking: `Steam` vs `Crossplay`

| `PLATFORM_MODE` | Players Supported | Router Port Forwarding |
| --- | --- | --- |
| `Steam` *(default)* | Steam (Windows / Linux) | **None required.** Uses Valve Steam Datagram Relay (`-SteamServer=1`) over outbound connections and hides your host IP. |
| `Crossplay` | Steam + Xbox PC App (GDK) | **Required:** forward UDP `7850`, `27165`, and `27265` (or set `PUBLIC_IPV6` when behind IPv4 CGNAT). |
| `Xbox` | Xbox PC App (GDK) only | **Required:** forward UDP `7850`, `27165`, and `27265` via Epic Online Services. |

- Set `BELLWRIGHT_BIND_IP=192.0.2.10` in `.env` to bind published UDP ports to a single host interface; leave empty to bind all interfaces.
- `MIST_ADMIN_PORT` (`27900/tcp`) binds strictly to container loopback `127.0.0.1` and must **never** be published.

## Common Configuration (`.env`)

Copy `.env.example` to `.env` (`chmod 0600 .env`) and apply edits with `docker compose up -d` (Docker Compose does not re-read `.env` on `docker compose restart`):

```bash
SERVER_NAME="Karvenia Co-Op"
MAX_PLAYERS=8
SAVE_FILE=World

# Gameplay overrides reconciled live once the world loads (all 23 keys in docs/ADMIN-GUIDE.md)
GAME_SETTINGS="raid_frequency=Low;food_spoilage_speed=0.5;skills_learning_speed=1.5"

# Steam Workshop mod IDs (App ID 1812450), highest priority first
WORKSHOP_MODS="3753177525,3843930802"

# Optional player-safe hourly update check (restarts only when 0 players are online)
AUTO_UPDATE_INTERVAL_MINUTES=60
```

### Steam Workshop Mods

- List numeric Workshop IDs in `WORKSHOP_MODS` in priority order (first wins asset conflicts). On boot, the container downloads/updates each item anonymously via SteamCMD, stages files atomically, writes `Saved/Config/modloadorder.json`, and **preserves** manually copied local Modkit folders (`server_data/servers/default/Mods/`).
- Check installed mods or pending Workshop updates anytime with `./scripts/ctl.sh mods list` and `./scripts/ctl.sh mods check`.
- UE5 automatically skips mods built for an older `gameVersion` (`gameVer` in `mods list`), prompts joining clients when their load order differs from the server, and enforces missing/extra mods per each mod's `enforceSameMods` policy (`WarningOnly` vs `Enforce`).

## Day-to-Day Administration (`bellwright-ctl`)

Run commands with the host wrapper `./scripts/ctl.sh <cmd>` or directly via `docker exec bellwright-server bellwright-ctl <cmd>`:

| Command | Description |
| --- | --- |
| `status` | Live JSON telemetry (`players`, `avg_tick_ms`, `memory_mb`, `world_ready`, `uptime_s`). |
| `save` | Flush an immediate live world save. |
| `snapshot [label]` | Flush a live save and write a gzip-verified archive in `Backups/`. |
| `backups` | List UE5 rolling saves (`backup0`) and `savepoint-*.tar.gz` archives. |
| `restore [target]` | Restore a savepoint or `backup0` offline (omit target on a TTY for an interactive picker). |
| `broadcast <msg>` | Display an in-game announcement banner to connected players. |
| `rename <name>` | Rename the server browser listing live. |
| `countdown <sec> [msg]` | Warn players, save the world, and exit cleanly so Docker restarts & updates. |
| `cancel-countdown` | Cancel an active shutdown countdown. |
| `settings` | List all 23 live gameplay settings, defaults, and allowed ranges (`--json` supported). |
| `set <k=v> ...` | Update one or more gameplay settings live and save immediately. |
| `cheats [on\|off\|status]` | Toggle temporary server-side admin cheats in memory. |
| `exec <cmd>` | Run a UE5 console command or CVar live on the server. |
| `mods [list\|check]` | List installed Workshop/local mods in load order or check Steam Workshop for updates. |
| `update-check` | Compare installed build against Steam without restarting. |
| `update --if-empty` | Gracefully restart & update if a server or Workshop update is available and 0 players are online. |
| `reboot --if-empty` | Trigger a player-safe maintenance restart (supports `--warn <sec>`). |
| `metrics` | Output Prometheus/OpenMetrics gauges (host wrapper: `./scripts/bellwright-status.sh --prometheus`). |
| `logs` | Tail container stdout logs (`./scripts/ctl.sh logs`). |
| `game-log` | Tail the newest on-disk UE5 `Bellwright-*.log` (`./scripts/ctl.sh game-log`). |

### Rolling Back a Save

```bash
./scripts/ctl.sh backups
docker compose stop
./scripts/ctl.sh restore              # interactive menu (or pass a savepoint filename / backup0)
docker compose up -d
```

See [docs/ADMIN-GUIDE.md](docs/ADMIN-GUIDE.md) for all 23 gameplay setting keys, single-player save import/export, UE5 CVars, `raw` Mist RPC calls, and troubleshooting.

## Environment Variables Reference

### Server & Authentication

| Variable | Default | Description |
| --- | --- | --- |
| `SERVER_NAME` | *(default name)* | Name shown in the server browser (Compose default: `Bellwright Dedicated Server`). |
| `SAVE_FILE` | `World` | World save slot prefix (`<SAVE_FILE>_auto.sav`). |
| `MAX_PLAYERS` | `8` | Maximum concurrent players (`MaxSessionPlayers`). |
| `FPS_CAP` | `60` | Server tick-rate ceiling (`-ServerFpsCap`). |
| `PAUSE_WHEN_EMPTY` | `1` | Pause world simulation when `0` players are online (`0` passes `-NoPauseWhenEmpty`). |
| `REQUIRE_SERVER_PASSWORD` | `1` | Fail closed (`1`) if no join password is configured. |
| `SERVER_PASSWORD_FILE` | *(secret file)* | Recommended `0600` password file (default `/run/secrets/server_password`). |
| `SERVER_PASSWORD` | *(empty)* | Optional env fallback for GUI hosts when `SERVER_PASSWORD_FILE` is unset (redacted everywhere). |
| `TZ` | `UTC` | Container timezone (for example `America/Chicago` or `Europe/London`). |

### Networking & Crossplay

| Variable | Default | Description |
| --- | --- | --- |
| `PLATFORM_MODE` | `Steam` | `Steam` (Valve SDR), `Crossplay` (Steam + Xbox PC App via EOS), or `Xbox` (GDK only). |
| `GAME_PORT` | `7850` | Primary Bellwright UDP game port. |
| `QUERY_PORT` | `27165` | Steam server query UDP port. |
| `PING_PORT` | `27265` | Server browser ping UDP port. |
| `BELLWRIGHT_BIND_IP` | *(empty)* | Optional host IPv4 (e.g. `192.0.2.10`) to bind published UDP ports; empty binds all interfaces. |
| `PUBLIC_IPV6` | *(empty)* | Crossplay only: `auto` or literal IPv6 (e.g. `2001:db8::10`) to pass `-multihome=::` and `-PublicIPv6`. |
| `NET_REVISION` | *(empty)* | Optional integer `-NetRevision` override for temporary client/server build skew. |

### Gameplay, Mods, Updates & Webhooks

| Variable | Default | Description |
| --- | --- | --- |
| `GAME_SETTINGS` | *(empty)* | Semicolon/comma `key=value` gameplay overrides (individual `BELLWRIGHT_SETTING_<key>` vars also work). |
| `WORKSHOP_MODS` | *(empty)* | Comma/semicolon Steam Workshop IDs (App ID `1812450`), highest priority first. |
| `PULL_UPDATES` | `1` | Run SteamCMD update on container start (`0` pins the current install). |
| `STEAM_BRANCH` | *(empty)* | Optional Steam beta branch (e.g. `preview`); empty tracks `public`. |
| `AUTO_UPDATE_INTERVAL_MINUTES` | `0` | In-container update check interval (`0` = off, or `>= 5` minutes). |
| `AUTO_UPDATE_IF_EMPTY` | `1` | Skip auto-update restarts when players are connected (`0` warns then restarts). |
| `AUTO_UPDATE_WARN_SECONDS` | `300` | Countdown warning seconds before restarting when `AUTO_UPDATE_IF_EMPTY=0`. |
| `WEBHOOK_URL_FILE` | *(secret file)* | Optional `0600` secret file for Discord, Slack, or JSON webhooks (`/run/secrets/webhook_url`). |
| `WEBHOOK_URL` | *(empty)* | Optional env fallback for lifecycle webhook URL (strictly redacted). |
| `WEBHOOK_EVENTS` | *(all events)* | Comma list of webhook events: `start`, `ready`, `update`, `stop`, `crash`. |

<details>
<summary><strong>Advanced Host, Storage, Wine &amp; Engine Variables</strong></summary>

| Variable | Default | Description |
| --- | --- | --- |
| `BELLWRIGHT_UID` | `1000` | Container runtime UID (`compose.yaml`). |
| `BELLWRIGHT_GID` | `1000` | Container runtime GID (`compose.yaml`). |
| `BELLWRIGHT_GAME_FILES_PATH` | `./game_files` | Host bind path mounted to `/opt/bellwright`. |
| `BELLWRIGHT_DATA_PATH` | `./server_data` | Host bind path mounted to `/data` (saves, backups, mods, logs, Wine prefix). |
| `BELLWRIGHT_MEMORY_LIMIT` | `16G` | Container memory limit in `compose.yaml`. |
| `BELLWRIGHT_IMAGE` | *(GHCR latest)* | Container image reference (defaults to GHCR `:latest`). |
| `BELLWRIGHT_CONTAINER_NAME` | *(default name)* | Container name (`bellwright-server`). |
| `BELLWRIGHT_BRIDGE_NAME` | `br-bellwright` | Docker bridge interface name for optional firewall rules. |
| `SAVE_SNAPSHOT_RETENTION` | `10` | Deduplicated pre-boot `savepoint-*.tar.gz` archives to retain. |
| `LOG_RETENTION_COUNT` | `14` | Rotated `Bellwright-*.log`, `SaveDump_*.csv`, and crash dirs to retain. |
| `STRIP_PDB_SYMBOLS` | `0` | Set `1` to delete `~2.2 GiB` of `.pdb` debug symbols after updates. |
| `VALIDATE_ON_UPDATE` | `0` | Pass `validate` to SteamCMD on every update (`1` verifies all files). |
| `STEAMCMD_RETRIES` | `3` | Retry count with automatic cache clear and `.acf` self-recovery. |
| `STEAM_BETA_PASSWORD_FILE` | *(secret file)* | Optional `0600` password file under `/run/secrets/` for private Steam branches. |
| `SETUP_ONLY` | `0` | Set `1` to download files, stage mods, init Wine, and exit `0` without starting UE5. |
| `MIN_FREE_DISK_GB` | `8` | Minimum free disk space warning threshold (GiB). |
| `MIN_RECOMMENDED_RAM_MIB` | `6144` | Minimum recommended cgroup RAM warning threshold (MiB). |
| `MAX_HEARTBEAT_AGE_MS` | `30000` | Max `GameThread` heartbeat age (ms) before `HEALTHCHECK` marks unhealthy. |
| `MIST_ADMIN_PORT` | `27900` | Loopback-only (`127.0.0.1`) Mist admin TCP port inside the container. |
| `UE_INI_OVERRIDES` | *(empty)* | Semicolon-separated UE5 `-ini:` config overrides (see [docs/ADMIN-GUIDE.md](docs/ADMIN-GUIDE.md)). |
| `EXTRA_SERVER_ARGS` | *(empty)* | Space-separated extra UE5 CLI flags (tokens must start with `-`; `-ServerPassword` rejected). |
| `UE_PERF_THREADS` | `0` | Set `1` to pass `-useperfthreads`, `-NoAsyncLoadingThread`, and `-UseMultithreadForDS`. |
| `UE_WORKER_THREADS` | *(empty)* | Optional explicit `-NumberOfWorkerThreadsServer` count (`1..128`). |
| `UE_LOG_CMDS` | *(preset)* | UE5 `[Core.Log]` filter (default: `LogSteamSocketsAPI Off`, `LogNet Warning`). |
| `SUPPRESS_STEAMSOCKETS_ADAPTER_SPAM` | `1` | Filters repetitive Wine `GetAdaptersAddresses` stdout noise during Steam P2P sessions. |
| `WINEFSYNC` | `1` | Retained for Wine compatibility; Wine 11 uses `/dev/ntsync` automatically when mounted. |
| `DEBUG` | `0` | `1` logs startup diagnostics; `exit` prints redacted diagnostics and exits `0`. |

</details>

## Architecture, Optional Add-Ons & Diagnostics

- **Linux 6.14+ `/dev/ntsync`:** Uncomment `devices: ["/dev/ntsync:/dev/ntsync"]` in [compose.yaml](compose.yaml) for kernel-level Wine 11 thread synchronization (older kernels fall back to `wineserver` automatically).
- **Security Model:** See [SECURITY.md](SECURITY.md) for the container hardening, build-time supply-chain verification, and loopback admin socket model.
- **Optional Host Add-Ons (`contrib/`):**
  - [contrib/nftables/bellwright-egress-guard.sh](contrib/nftables/bellwright-egress-guard.sh) — `nftables` ingress rate-limiter + `br-bellwright` lateral-movement & WAN-egress guard.
  - [contrib/backups/backup-bellwright.sh](contrib/backups/backup-bellwright.sh) & [verify-backup.sh](contrib/backups/verify-backup.sh) — crash-consistent `zstd` (+ optional `age` encryption) cold backups with idle-day deduplication.
  - [contrib/systemd/bellwright-server.service](contrib/systemd/bellwright-server.service) — `systemd` service, backup timer, and optional host auto-update timer examples for `/opt/bellwright-server` (in-container `AUTO_UPDATE_INTERVAL_MINUTES=60` in `.env` is preferred; the host timer safely no-ops when the stack is stopped).
  - [contrib/unraid/bellwright-server.xml](contrib/unraid/bellwright-server.xml) — Unraid Community Apps XML template.
- **Zero-Secret Diagnostics:**
  ```bash
  docker compose run --rm --no-deps -e DEBUG=exit bellwright
  ```

## License

[MIT](LICENSE) — independent community project, not affiliated with Donkey Crew, Snail Games USA, or Valve Corporation.
