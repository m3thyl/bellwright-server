# Bellwright Dedicated Server (Docker)

[![CI](https://github.com/m3thyl/bellwright-server/actions/workflows/ci.yml/badge.svg)](https://github.com/m3thyl/bellwright-server/actions/workflows/ci.yml)
[![Publish](https://github.com/m3thyl/bellwright-server/actions/workflows/publish.yml/badge.svg)](https://github.com/m3thyl/bellwright-server/actions/workflows/publish.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Platform: linux/amd64](https://img.shields.io/badge/platform-linux%2Famd64-lightgrey.svg)](https://github.com/m3thyl/bellwright-server)

Hardened, rootless-ready Docker image and Compose stack for the **Bellwright Dedicated Server** (Steam App ID `4664430`), running pure 64-bit **Wine 11.0** (`ntsync`-ready) on Debian 13 (`trixie`) with zero `i386`/`wine32` or `Xvfb` bloat.

- **Registry (GHCR):** `ghcr.io/m3thyl/bellwright-server:latest`

## Highlights

- **Hardened by Default:** `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, `init: true`, SUID/SGID & file-capability stripped at build time, `noexec` `/tmp` `tmpfs`, bounded memory (`16G`) and PIDs (`512`).
- **Any Non-Root `--user` Works Out of the Box:** Defaults to `1000:1000`, and runs unmodified under any arbitrary `--user <uid>:<gid>` (e.g., `1025:1025`, Unraid `99:100`, TrueNAS `568:568`) with zero `root`/`gosu`.
- **Steam SDR Zero-NAT & Crossplay:** Default `PLATFORM_MODE=Steam` passes official `-SteamServer=1` Valve SDR relay flags (no router port forwarding required); `PLATFORM_MODE=Crossplay` enables Epic Online Services.
- **Built-In Admin CLI (`bellwright-ctl`):** Live `status`, `save`, `broadcast`, `countdown`, `settings`, `set`, `rename`, `cheats`, `exec`, `snapshot`, `backups`, `restore`, `update-check`, `update --if-empty`, and `mods list|check` over loopback-only Mist admin TCP (`127.0.0.1:27900`).
- **Declarative Workshop Mods & Gameplay Settings:** Sync Steam Workshop mods (`WORKSHOP_MODS`, App ID `1812450`) atomically in priority order while preserving local Modkit folders, and reconcile all 23 gameplay settings via `GAME_SETTINGS`.
- **Self-Healing SteamCMD & Deadlock Watchdog:** Cold-cache fix (`+app_info_update 1 +app_info_print`), automatic retry + corrupt/denied `.acf` recovery, `StateFlags == 4` guard, deduplicated pre-boot `savepoint-*.tar.gz` archives (with zero-byte/truncated `.sav` corruption protection), graceful `SIGTERM` world-save flush, and L7 `GameThread` deadlock `HEALTHCHECK`.
- **Optional Linux `/dev/ntsync` Kernel Sync:** On Linux 6.14+ hosts with `/dev/ntsync`, uncomment `devices: ["/dev/ntsync:/dev/ntsync"]` in [compose.yaml](compose.yaml) for kernel-level Wine 11 thread synchronization (automatically falls back to `wineserver` on older kernels).

## Requirements

| Resource | Requirement |
| --- | --- |
| **Architecture** | `linux/amd64` with **AVX2 (`x86-64-v3`)** — required by UE5 Win64 (`BellwrightServer-Win64-Shipping.exe`). On Proxmox/QEMU/KVM VMs, set CPU type to `host` or `x86-64-v3`. |
| **Memory** | `8 GiB` minimum; `16 GiB` recommended (`BELLWRIGHT_MEMORY_LIMIT=16G`). |
| **Disk Space** | `15+ GiB` free (`~6–8 GiB` for server files, `~2.2 GiB` reclaimable with `STRIP_PDB_SYMBOLS=1`). |

## 3-Step Quick Start (Docker Compose)

```bash
# 1. Clone the stack
git clone https://github.com/m3thyl/bellwright-server.git
cd bellwright-server

# 2. Set your server join password (mode 0600, owned by your user)
printf '%s\n' 'replace-with-strong-password' > secrets/server_password
chmod 0600 secrets/server_password

# 3. Start the server (downloads App ID 4664430 on first boot; ~2–5 min)
docker compose up -d
docker compose logs -f
```

> **Note:** On standard Linux hosts (`UID:GID 1000:1000`), `game_files/` and `server_data/` are pre-created by Git with your user ownership. If you use a custom `BELLWRIGHT_UID`/`BELLWRIGHT_GID` in `.env` (for example `1025:1025` or Unraid `99:100`), copy `.env.example` to `.env` and run `sudo ./scripts/init-host-dirs.sh` before `docker compose up -d`.

## Standalone `docker run`, Portainer, Unraid & TrueNAS

### Standalone `docker run`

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

### Portainer / Unraid (`99:100`) / TrueNAS Compose Snippet

GUI platforms without local secret files can pass `SERVER_PASSWORD` as an environment variable (logged with a one-line notice recommending `SERVER_PASSWORD_FILE` for production and strictly redacted from all logs and diagnostics):

```yaml
services:
  bellwright:
    image: ghcr.io/m3thyl/bellwright-server:latest
    platform: linux/amd64
    container_name: bellwright-server
    user: "99:100" # Unraid nobody:users (or 1000:1000 / 568:568)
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

## Networking: `Steam` (SDR) vs `Crossplay` (EOS)

| Mode (`PLATFORM_MODE`) | Relay / Discovery | Inbound Router Port Forwarding | Notes |
| --- | --- | --- | --- |
| **`Steam`** *(default)* | Official Valve Steam Datagram Relay (`-SteamServer=1`) | **Not required** (outbound UDP/TCP only) | Recommended for Steam PC players; hides your home IP behind Valve SDR relays. |
| **`Crossplay`** | Epic Online Services (EOS) | **Required:** `7850/udp`, `27165/udp`, `27265/udp` (or IPv6 via `PUBLIC_IPV6`) | Required when mixing Steam and **Windows Xbox PC App / Microsoft Store (GDK)** clients (`PLATFORM_MODE=Xbox` restricts to Xbox/GDK only). Always keep `REQUIRE_SERVER_PASSWORD=1`. |

- Set `BELLWRIGHT_BIND_IP=192.0.2.10` in `.env` to bind UDP ports to a single host interface; leave empty to bind all interfaces.
- `MIST_ADMIN_PORT` (`27900/tcp`) is strictly loopback-only (`127.0.0.1`) inside the container and must **never** be published.

## Environment Variables

Apply `.env` changes with `docker compose up -d` (not `docker compose restart`).

| Variable | Default | Description |
| --- | --- | --- |
| `SERVER_NAME` | `Bellwright Dedicated Server` | Server name shown in the in-game browser. |
| `SAVE_FILE` | `World` | World save slot prefix (`<SAVE_FILE>_auto.sav`). |
| `MAX_PLAYERS` | `8` | Maximum concurrent players (`MaxSessionPlayers`). |
| `PLATFORM_MODE` | `Steam` | `Steam` (Valve SDR), `Crossplay` (Steam + Windows Xbox PC App / GDK via EOS), or `Xbox` (GDK only). |
| `PUBLIC_IPV6` | *(empty)* | Crossplay only: `auto` or literal IPv6 (e.g. `2001:db8::10`) to pass `-multihome=:: -PublicIPv6=...` (useful behind IPv4 CGNAT). |
| `NET_REVISION` | *(empty)* | Optional integer `-NetRevision=<n>` override for temporary client/server build skew. |
| `GAME_PORT` / `QUERY_PORT` / `PING_PORT` | `7850` / `27165` / `27265` | UDP server ports. |
| `BELLWRIGHT_BIND_IP` | *(empty)* | Optional host IPv4 to bind published UDP ports. |
| `FPS_CAP` | `60` | Server tick-rate ceiling (`-ServerFpsCap`). |
| `REQUIRE_SERVER_PASSWORD` | `1` | Fail-closed (`1`) if no join password is configured. |
| `SERVER_PASSWORD_FILE` | `/run/secrets/server_password` | Recommended `0600` secret file for join password. |
| `SERVER_PASSWORD` | *(empty)* | Optional env fallback when `SERVER_PASSWORD_FILE` is absent/empty (redacted everywhere). |
| `PULL_UPDATES` | `1` | Run SteamCMD update on container start/restart (`0` to pin current install). |
| `VALIDATE_ON_UPDATE` | `0` | Pass `validate` to SteamCMD on every update (`1` to verify all files). |
| `STEAMCMD_RETRIES` | `3` | Retry count with automatic cache clear and `.acf` self-recovery. |
| `STEAM_BRANCH` | *(empty)* | Optional Steam beta/preview branch (e.g. `preview`); empty returns to `public`. |
| `STEAM_BETA_PASSWORD_FILE` | `/run/secrets/steam_beta_password` | Optional `0600` secret file for password-protected Steam beta branches. |
| `STRIP_PDB_SYMBOLS` | `0` | Set `1` to delete `~2.2 GiB` of `.pdb` debug symbols after updates. |
| `SETUP_ONLY` | `0` | Set `1` to install/update files, stage Workshop mods, init Wine prefix, and exit `0` without starting UE5. |
| `AUTO_UPDATE_INTERVAL_MINUTES` | `0` | Optional in-container auto-update check interval (`0` = off, or `>= 5` minutes; controlled by `AUTO_UPDATE_IF_EMPTY=1` & `AUTO_UPDATE_WARN_SECONDS=300`). |
| `WEBHOOK_URL_FILE` / `WEBHOOK_URL` | `/run/secrets/webhook_url` | Optional Discord, Slack, or generic JSON lifecycle webhook (`WEBHOOK_EVENTS=start,ready,update,stop,crash`, strictly redacted). |
| `WORKSHOP_MODS` | *(empty)* | Comma/semicolon list of Steam Workshop IDs (App ID `1812450`), highest priority first. |
| `GAME_SETTINGS` | *(empty)* | Semicolon/comma list of `key=value` gameplay overrides (e.g. `raid_frequency=Low;food_spoilage_speed=0.5`). Individual `BELLWRIGHT_SETTING_<key>` env vars are also supported. |
| `UE_INI_OVERRIDES` | *(empty)* | Semicolon-separated UE5 `-ini:Config:[Section]:Key=Value` overrides. |
| `EXTRA_SERVER_ARGS` | *(empty)* | Optional space-separated extra UE5 CLI flags (tokens must start with `-`; `-ServerPassword` is rejected). |
| `UE_PERF_THREADS` | `0` | Set `1` to enable `-useperfthreads -NoAsyncLoadingThread -UseMultithreadForDS`. |
| `UE_WORKER_THREADS` | *(empty)* | Optional explicit `-NumberOfWorkerThreadsServer=<1..128>`. |
| `UE_LOG_CMDS` | `LogSteamSocketsAPI Off, LogNet Warning` | UE5 `-LogCmds` / `[Core.Log]` filter to suppress verbose socket log spam. |
| `SUPPRESS_STEAMSOCKETS_ADAPTER_SPAM` | `1` | Filters repetitive Wine `GetAdaptersAddresses failed - Invalid data.` stdout noise during active Steam P2P sessions. |
| `WINEFSYNC` | `1` | Enables Wine `fsync` (futex2) synchronization. |
| `MAX_HEARTBEAT_AGE_MS` | `30000` | Maximum `GameThread` heartbeat age (ms) before `HEALTHCHECK` marks container unhealthy. |
| `SAVE_SNAPSHOT_RETENTION` | `10` | Number of deduplicated pre-boot `savepoint-*.tar.gz` archives to keep. |
| `LOG_RETENTION_COUNT` | `14` | Number of `Bellwright-*.log` files and crash dirs to retain. |
| `DEBUG` | `0` | `1` prints startup diagnostics; `exit` prints diagnostics and exits `0` without starting the server. |
| `TZ` | `UTC` | Container timezone. |

## Steam Workshop Mods (`WORKSHOP_MODS`)

List numeric Bellwright Workshop IDs (App ID `1812450`) in priority order (first wins asset conflicts):

```bash
# In .env (then run: docker compose up -d)
WORKSHOP_MODS=3753177525,3843930802
```

On startup, `entrypoint.sh` downloads/updates each item anonymously via SteamCMD, parses UTF-8 or UTF-16LE `modinfo.json`, swaps folders atomically via `Mods.staging`, writes `Saved/Config/modloadorder.json`, and **preserves** manually copied local Modkit folders (`steamId: 0`). Check installed mods or Workshop updates anytime:

```bash
./scripts/ctl.sh mods list
./scripts/ctl.sh mods check
```

UE5 automatically skips mods built for an older `gameVersion` (`gameVer` in `mods list`), prompts joining clients when their load order differs from `Saved/Config/modloadorder.json`, and applies missing/extra mod checks per each mod's `modinfo.json` `"enforceSameMods"` policy (`WarningOnly` vs `Enforce`).

## Administration (`bellwright-ctl`) & Save Rollback

Run commands via `docker exec bellwright-server bellwright-ctl <cmd>` or the host wrapper `./scripts/ctl.sh <cmd>`:

| Command | Description |
| --- | --- |
| `status` | Live JSON telemetry (`players`, `avg_tick_ms`, `memory_mb`, `world_ready`, `uptime_s`). |
| `save` / `snapshot [label]` | Flush live world save, or flush + archive a gzip-verified savepoint in `Backups/`. |
| `broadcast <msg>` / `rename <name>` | Send an in-game announcement or rename the server live. |
| `countdown <sec> [reason]` / `cancel-countdown` | Warn players, save world, and exit cleanly (auto-restarts & updates). |
| `settings [--json]` / `set <k=v> ...` | Inspect or update all 23 gameplay settings live without restarting. |
| `cheats [status\|on\|off]` / `exec <cmd>` / `raw <rpc> [json]` | Toggle temporary admin cheats, run UE5 console commands, or call any raw Mist JSON RPC verb. |
| `update-check` / `update [--if-empty]` / `reboot [--if-empty]` | Check Steam + Workshop for updates or trigger a player-safe maintenance restart (immediately when empty or after `--warn <sec>`). |
| `metrics` / `./scripts/bellwright-status.sh --prometheus` | Emit Prometheus/OpenMetrics server gauges (`bellwright_world_ready`, `players_online`, `tick_duration_ms`, `memory_megabytes`). |
| `backups` / `restore [target]` | List rolling saves & savepoints, or restore offline (`docker compose stop` first; omit `<target>` on a TTY for an interactive picker). |
| `logs` / `game-log` *(via `./scripts/ctl.sh`)* | Tail Docker stdout (`logs`) or the newest on-disk UE5 `Bellwright-*.log` (`game-log [--raw] [--no-follow] [-n N]`). |

### Quick Savepoint Rollback

```bash
./scripts/ctl.sh backups
docker compose stop
./scripts/ctl.sh restore savepoint-20261209T014950Z-preboot.tar.gz   # or: backup0
docker compose up -d
```

### Zero-Secret Diagnostics

```bash
docker compose run --rm --no-deps -e DEBUG=exit bellwright
```

## Documentation & Optional Host Add-Ons

- **[docs/ADMIN-GUIDE.md](docs/ADMIN-GUIDE.md):** Full administration guide (all 23 gameplay settings, hidden UE5 CVars, save import/export, Workshop & local mods, monitoring).
- **[contrib/nftables/bellwright-egress-guard.sh](contrib/nftables/bellwright-egress-guard.sh):** Optional Linux `nftables` ingress rate-limiter + `br-bellwright` lateral-movement & WAN-egress allowlist guard.
- **[contrib/backups/backup-bellwright.sh](contrib/backups/backup-bellwright.sh):** Optional crash-consistent `zstd` (+ optional `age` encryption) cold backup script with idle-day deduplication and [verify-backup.sh](contrib/backups/verify-backup.sh).
- **[contrib/systemd/](contrib/systemd/bellwright-server.service):** Optional `systemd` service & timer unit examples for `/opt/bellwright-server`.
- **[contrib/unraid/bellwright-server.xml](contrib/unraid/bellwright-server.xml):** Optional Unraid Community Apps XML template (`99:100`, hardened runtime flags, UDP ports, and masked password field).

## License

[MIT](LICENSE) — independent community project, not affiliated with Donkey Crew, Snail Games USA, or Valve Corporation.
