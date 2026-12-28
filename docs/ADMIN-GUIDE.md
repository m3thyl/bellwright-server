# Bellwright Dedicated Server Administration Guide

This guide covers day-to-day administration of the containerized **Bellwright Dedicated Server** (Steam App ID `4664430`) using `/usr/local/bin/bellwright-ctl` and the host wrapper `./scripts/ctl.sh`. Commands assume you are inside your stack directory (for example `/opt/bellwright-server` or `./`).

## Contents

1. [Architecture & Access Model](#1-architecture--access-model)
2. [`bellwright-ctl` & `./scripts/ctl.sh` Reference](#2-bellwright-ctl--scriptsctlsh-reference)
3. [Saves, Backups, Rollback & Single-Player Import/Export](#3-saves-backups-rollback--single-player-importexport)
4. [Live Gameplay Settings (`settings` & `set`)](#4-live-gameplay-settings-settings--set)
5. [Temporary Admin Cheats & Server-Side CVars](#5-temporary-admin-cheats--server-side-cvars)
6. [Mod Management (`WORKSHOP_MODS` & Local Modkit Mods)](#6-mod-management-workshop_mods--local-modkit-mods)
7. [Updates, Monitoring & Lifecycle Webhooks](#7-updates-monitoring--lifecycle-webhooks)
8. [Troubleshooting](#8-troubleshooting)

---

## 1. Architecture & Access Model

Bellwright does **not** implement an in-game admin password or network-exposed RCON port:

- **Join Password (`SERVER_PASSWORD_FILE` / `SERVER_PASSWORD`):** Gates player entry from the in-game server browser. Recommended production storage is `./secrets/server_password` (`mode 0600`, owned by `BELLWRIGHT_UID:BELLWRIGHT_GID`) with `REQUIRE_SERVER_PASSWORD=1` enforced fail-closed. For GUI platforms (Portainer, Unraid, TrueNAS), `SERVER_PASSWORD` is supported as an environment fallback and redacted from all logs and diagnostics.
- **Loopback Mist Admin Socket (`127.0.0.1:27900/tcp`):** The server's JSON admin listener binds strictly to container loopback `127.0.0.1:${MIST_ADMIN_PORT}`. On every boot, [image/entrypoint.sh](../image/entrypoint.sh) generates an ephemeral 256-bit random `MIST_ADMIN_SECRET` (`openssl rand -hex 32`) into `0600` `/tmp/mist_admin_secret` (never logged to stdout).
- **Admin Boundary:** Host `docker exec` access is your admin authentication. [image/bellwright-ctl.sh](../image/bellwright-ctl.sh) reads `/tmp/mist_admin_secret` automatically over loopback and serializes access with `flock`.

---

## 2. `bellwright-ctl` & `./scripts/ctl.sh` Reference

Run live commands with `./scripts/ctl.sh <command>` (recommended on Docker Compose hosts) or directly via `docker exec bellwright-server bellwright-ctl <command>`:

| Command | Scope | Purpose |
| --- | --- | --- |
| `status` | Live | Returns JSON telemetry (`uptime_s`, `save_file`, `players`, `max_players`, `memory_mb`, `avg_tick_ms`, `world_ready`). |
| `broadcast <msg>` | Live | Displays an on-screen announcement to all connected players. |
| `rename <new_name>` | Live | Renames the live server browser listing (update `SERVER_NAME` in `.env` to persist). |
| `countdown <sec> [msg]` | Live | Broadcasts a shutdown countdown, flushes a clean world save, and exits cleanly so Docker auto-restarts and updates. |
| `cancel-countdown` | Live | Cancels an active shutdown countdown before exit. |
| `save` | Live | Triggers an immediate live `saveworld` flush to `<SAVE_FILE>_auto.sav` under `Saved/SaveGames/`. |
| `snapshot [label]` | Any | Flushes a live save (if running) and writes a gzip-verified archive under `/data/servers/default/Backups/`. |
| `backups` | Any | Lists built-in UE5 rolling saves (`World_auto.sav*`) and `savepoint-*.tar.gz` archives. |
| `restore [target]` | Offline | Restores a savepoint archive or `backup0` (omit target on a TTY for an interactive picker; supports `--with-config`). |
| `settings [--json]` | Live | Lists all 23 live gameplay settings with current values, defaults, and allowed ranges. |
| `set <k=v> ...` | Live | Updates one or more gameplay settings live and triggers a world save immediately. |
| `cheats [status\|on\|off]` | Live | Queries or toggles temporary server-side admin cheats live in memory. |
| `exec <ue5_cmd>` | Live | Executes a UE5 console variable or command on the dedicated server and returns `{handled, output}`. |
| `raw <rpc> [json]` | Live | Sends a raw Mist JSON RPC command (with optional JSON object args) over `127.0.0.1:27900`. |
| `update-check [--json]` | Any | Compares installed `buildid` against Steam (`api.steamcmd.net` with direct `steamcmd` fallback). |
| `update [--if-empty]` | Live | Checks Steam + Workshop for updates and triggers a graceful restart (supports `--warn <sec>`). |
| `reboot [--if-empty]` | Live | Triggers a player-safe maintenance restart (graceful shutdown when empty, or countdown with `--warn <sec>`). |
| `metrics` | Any | Emits Prometheus/OpenMetrics gauges (`bellwright_up`, `world_ready`, `players_online`, `tick_duration_ms`, `memory_megabytes`). |
| `mods [list\|check]` | Any | Lists installed Workshop & Local mods in priority order, or checks Steam Workshop (App ID `1812450`) for updates. |
| `logs` | Host | Host wrapper (`./scripts/ctl.sh logs`): tails Docker container stdout (`docker compose logs -f`). |
| `game-log` | Host | Host wrapper (`./scripts/ctl.sh game-log`): tails the newest `Bellwright-*.log` (`--raw`, `--no-follow`, `-n <N>`). |
| `host-status` | Host | Host wrapper (`./scripts/ctl.sh host-status`): runs `scripts/bellwright-status.sh --pretty` (or `--prometheus`). |

### Common Day-to-Day Examples

```bash
# Check players, tick time (~16.6 ms = 60 FPS), memory, and world readiness
./scripts/ctl.sh status

# Announce maintenance and trigger a graceful 60-second restart + Steam update
./scripts/ctl.sh countdown 60 "Server update & restart"

# Cancel a countdown if players need more time
./scripts/ctl.sh cancel-countdown

# Broadcast a quick message without restarting
./scripts/ctl.sh broadcast "Raid frequency lowered to Low for tonight."

# Rename the server browser listing on the fly
./scripts/ctl.sh rename "Karvenia Co-Op"
```

---

## 3. Saves, Backups, Rollback & Single-Player Import/Export

### 3.1 Live Saves & Labeled Savepoints

```bash
# Flush an immediate in-place world save
./scripts/ctl.sh save

# Flush a live save and archive a named savepoint before a risky raid or update
./scripts/ctl.sh snapshot before-brigand-raid
```

- **Manual Save Refusal States:** A live `./scripts/ctl.sh save` (`saveworld`) may temporarily refuse with `in_combat`, `travel_pending`, `not_in_progress`, or `no_world` if players are mid-fight or loading; retry once clear (graceful `shutdown` / `countdown` queues the final save automatically on exit).
- **Automatic Deduplicated Pre-Boot Savepoints:** On every container start/restart, `entrypoint.sh` hashes `Saved/SaveGames` (`.last-preboot.sha256`). If the primary save (`<SAVE_FILE>_auto.sav`) appears truncated (`< 64` bytes) or zero-filled, pre-boot rotation is skipped with a warning so healthy archives are never rotated out. Otherwise, if saves changed since the last boot, it archives `Saved/SaveGames` + `Saved/Config` (excluding `CrashReportClient`) into `/data/servers/default/Backups/savepoint-<UTC_TS>-preboot.tar.gz` (`0600`, keeping the newest `SAVE_SNAPSHOT_RETENTION=10` archives).
- **Optional Cold Backups:** Pair with [contrib/backups/backup-bellwright.sh](../contrib/backups/backup-bellwright.sh) (`zstd` + optional `age` encryption, verified with [contrib/backups/verify-backup.sh](../contrib/backups/verify-backup.sh)) and [contrib/systemd/bellwright-backup.timer](../contrib/systemd/bellwright-backup.timer).

### 3.2 Rolling Back to an Earlier Save Point

`bellwright-ctl restore` refuses to run while `bellwright-server` is running (otherwise the server's graceful shutdown save would overwrite the restored files). Always stop the container first:

```bash
cd /opt/bellwright-server

# 1. Inspect available rolling saves (backup0) and savepoint-*.tar.gz archives
./scripts/ctl.sh backups

# 2. Stop the server cleanly
docker compose stop

# 3. Restore interactively on a TTY (automatically creates a pre-restore safety snapshot first):
./scripts/ctl.sh restore

#    Or pass an explicit savepoint archive or rolling 'backup0' slot:
#    ./scripts/ctl.sh restore savepoint-20261209T014950Z-preboot.tar.gz
#    ./scripts/ctl.sh restore backup0
#    (Add --with-config to also restore Saved/Config alongside Saved/SaveGames)

# 4. Start the server again
docker compose up -d
```

### 3.3 Switching World Slots (`SAVE_FILE`)

World saves live under `./server_data/servers/default/Saved/SaveGames/` named `<SAVE_FILE>_auto.sav` (default `SAVE_FILE=World` -> `World_auto.sav` + `World_auto.sav_backup0`). To run an alternate world slot without deleting `World`:

```bash
cd /opt/bellwright-server
docker compose stop
# Edit .env and change SAVE_FILE=World to SAVE_FILE=Campaign2 (chmod 0600 .env)
docker compose up -d
```

### 3.4 Importing a Single-Player / Co-Op Save (or Exporting Back)

Single-player and dedicated server `.sav` files share the same `VSWB` v8 + `MistProto` format:

1. **Take a safety snapshot** (`./scripts/ctl.sh snapshot before-import`) and stop the server (`docker compose stop`).
2. Locate your client `.sav` file:
   - **Windows:** `%LOCALAPPDATA%\Bellwright\Saved\SaveGames\`
   - **Linux (Steam/Proton):** `<SteamLibrary>/steamapps/compatdata/1812450/pfx/drive_c/users/steamuser/AppData/Local/Bellwright/Saved/SaveGames/`
3. Copy it to `./server_data/servers/default/Saved/SaveGames/World_auto.sav` (matching your `SAVE_FILE` in `.env`).
4. Fix ownership to match your container `BELLWRIGHT_UID:BELLWRIGHT_GID` (default `1000:1000`) and remove stale `World_auto.sav_backup*` files so the imported world loads cleanly:
   ```bash
   sudo chown 1000:1000 ./server_data/servers/default/Saved/SaveGames/World_auto.sav
   sudo chmod 0600 ./server_data/servers/default/Saved/SaveGames/World_auto.sav
   sudo rm -f ./server_data/servers/default/Saved/SaveGames/World_auto.sav_backup*
   ```
5. Start the server (`docker compose up -d`) and verify `./scripts/ctl.sh status` shows `"world_ready": true`.
6. To **export** a dedicated server world back to single-player, run `./scripts/ctl.sh save` (or `docker compose stop`) and copy `World_auto.sav` back to your client save directory.

### 3.5 Inspecting Save Health (`mist.DumpSaveFile`)

After a major Bellwright patch, inspect `World_auto.sav` for size bloat or unknown protobuf fields:

```bash
./scripts/ctl.sh exec "mist.DumpSaveFile World_auto.sav"
```

Dumps are written to `Saved/Logs/SaveDump_*.csv` (20+ MiB per run) and automatically rotated to `LOG_RETENTION_COUNT` on container restart.

---

## 4. Live Gameplay Settings (`settings` & `set`)

All **23** gameplay settings exposed by the server can be inspected and modified live without restarting. Every `bellwright-ctl set` call applies immediately and persists into the world save:

```bash
# View all current settings and allowed values
./scripts/ctl.sh settings

# Update one or multiple settings in a single transaction
./scripts/ctl.sh set \
  raid_frequency=Low \
  food_spoilage_speed=0.5 \
  skills_learning_speed=1.5 \
  multiple_threats_enabled=false
```

- **Declarative Settings in `.env` (`GAME_SETTINGS`):** Declare desired gameplay settings in `.env` (for example `GAME_SETTINGS=raid_frequency=Low;food_spoilage_speed=0.5`, or individual `BELLWRIGHT_SETTING_<key>=<value>` env vars in `docker run` / Portainer). On boot, once `world_ready` becomes `true`, `entrypoint.sh` reconciles any differing keys via `bellwright-ctl set` automatically.

### Complete Settings Reference (`23` Settings)

| Key | Default | Allowed Values | Setting |
| --- | --- | --- | --- |
| `raids_enabled` | `true` | `true`, `false` | Raids enabled |
| `raids_on_outposts_enabled` | `true` | `true`, `false` | Raids on outposts enabled |
| `raid_frequency` | `Medium` | `Low`, `Medium`, `High` | Raid frequency |
| `raid_strength` | `Medium` | `Easy`, `Medium`, `Hard`, `VeryHard`, `Impossible` | Raid strength |
| `brigands_raid_frequency` | `Medium` | `Low`, `Medium`, `High` | Brigands reclamation party frequency |
| `brigands_raid_strength` | `Medium` | `Easy`, `Medium`, `Hard`, `VeryHard`, `Impossible` | Brigands reclamation party strength |
| `bandits_migration_frequency` | `Medium` | `None`, `Low`, `Medium`, `High` | Bandits migration frequency |
| `bandit_patrols_frequency` | `Medium` | `Low`, `Medium`, `High` | Bandit patrols frequency |
| `bandit_patrols_strength` | `Medium` | `Low`, `Medium`, `High` | Bandit patrols strength |
| `multiple_threats_enabled` | `false` | `true`, `false` | Multiple threats at once |
| `food_spoilage_speed` | `1` | `0.25` .. `2` | Food spoilage speed |
| `hunger_speed` | `1` | `0.25` .. `2` | Hunger speed |
| `equipment_breaking_speed` | `1` | `0.25` .. `2` | Equipment breaking speed |
| `skills_learning_speed` | `1` | `0.5` .. `2` | Skill learning speed |
| `melee_damage` | `1` | `0.25` .. `4` | Melee damage |
| `ranged_damage` | `1` | `0.25` .. `4` | Ranged damage |
| `weapon_requirements_enabled` | `true` | `true`, `false` | Weapon skill requirements |
| `armor_requirements_enabled` | `true` | `true`, `false` | Armor skill requirements |
| `fishing_difficulty_preset` | `Medium` | `Easy`, `Medium`, `Hard`, `VeryHard` | Fishing difficulty preset |
| `show_dialogue_choice_effects` | `true` | `true`, `false` | Show dialogue choice effects |
| `village_needs` | `1` | `0.25` .. `2` | Village needs |
| `village_needs_prosperity_reward` | `1` | `0.5` .. `2` | Village needs prosperity reward |
| `village_needs_prosperity_penalty` | `1` | `0.25` .. `2` | Village needs prosperity penalty |

---

## 5. Temporary Admin Cheats & Server-Side CVars

### 5.1 Live Cheats Window (`bellwright-ctl cheats`)

Server-side cheat RPCs are gated by `mist.Cheats.AllowOnDedicatedServer` (default `false`), which can be toggled live in memory without restarting:

```bash
# 1. Take a safety savepoint first
./scripts/ctl.sh snapshot before-admin-edit

# 2. Temporarily allow server-side cheat RPCs (applies to all connected players while ON)
./scripts/ctl.sh cheats on

# 3. Perform your in-game adjustments from your operator client

# 4. Immediately lock cheats back off and save the world
./scripts/ctl.sh cheats off
./scripts/ctl.sh save

# 5. Verify cheats are disabled
./scripts/ctl.sh cheats status
```

- **Security Note:** Never leave `mist.Cheats.AllowOnDedicatedServer=1` persisted on a multi-player server; use `bellwright-ctl cheats on` / `off` for brief maintenance windows only.

### 5.2 Useful Server-Side CVars (`exec` & `UE_INI_OVERRIDES`)

| CVar | Default | Effect |
| --- | --- | --- |
| `mist.DisableDeathItemDrop` | `0` | Prevents dropping items on death (`1` = keep inventory). |
| `mist.GlobalDamageMultiplier` | `1.0` | Scales global combat damage. |
| `Mist.Navigation.NavmeshLocationCheck` | `0` | Auto-unstucks characters/horses off navmesh (`1` = log, `2` = teleport). |
| `Mist.Building.SkipRequireWaterChecks` | `0` | Allows placing water-dependent structures anywhere (`1` = skip). |
| `Mist.Building.SkipNeutralSettlementsChecks` | `0` | Allows building near neutral villages (`1` = skip). |
| `t.MaxFps` | `60` | Adjusts live UE5 server tick-rate ceiling (persist via `FPS_CAP` in `.env`). |

Apply any CVar **live** (in memory until restart) with `./scripts/ctl.sh exec`:

```bash
./scripts/ctl.sh exec "mist.DisableDeathItemDrop 1"
./scripts/ctl.sh exec "Mist.Navigation.NavmeshLocationCheck 2"
```

Persist CVars **across restarts** using semicolon-separated `Engine:[SystemSettings]:<CVar>=<Value>` entries in `.env` (then run `docker compose up -d`):

```bash
UE_INI_OVERRIDES="Engine:[SystemSettings]:mist.DisableDeathItemDrop=1;Engine:[SystemSettings]:Mist.Navigation.NavmeshLocationCheck=2"
```

---

## 6. Mod Management (`WORKSHOP_MODS` & Local Modkit Mods)

The server loads UE5 Modkit `.pak` / `.utoc` mods from `-ModsDir=Z:\data\servers\default\Mods` (`./server_data/servers/default/Mods/`).

### 6.1 Declarative Steam Workshop Mods (`WORKSHOP_MODS`)

Set `WORKSHOP_MODS` in `.env` to a comma- or semicolon-separated list of numeric Bellwright Steam Workshop item IDs (App ID `1812450`), ordered **highest-to-lowest priority**:

```bash
WORKSHOP_MODS=3753177525,3843930802
```

Apply with `docker compose up -d`. On boot, [image/entrypoint.sh](../image/entrypoint.sh):
1. Validates that every token in `WORKSHOP_MODS` is a positive integer.
2. Downloads/updates each Workshop mod anonymously via SteamCMD (`+workshop_download_item 1812450 <id>`), falling back to intact installed copies during transient Steam outages and failing closed if a newly requested mod cannot be downloaded.
3. Parses `modinfo.json` (UTF-8 and UTF-16LE-BOM), stages files atomically through `Mods.staging` into `./server_data/servers/default/Mods/<folderName>/` with `"active": true`, prunes Workshop mods removed from `WORKSHOP_MODS`, and writes `./server_data/servers/default/Saved/Config/modloadorder.json`.
4. **Never deletes** user-copied Local Modkit folders (`steamId: 0` or absent).

### 6.2 Manual Local Modkit Mods

Copy any non-Workshop Modkit mod folder (containing `modinfo.json` and `.pak`/`.utoc`/`.ucas` files) into `./server_data/servers/default/Mods/<ModFolder>/`, match ownership to `BELLWRIGHT_UID:BELLWRIGHT_GID`, and restart:

```bash
sudo chown -R 1000:1000 ./server_data/servers/default/Mods/<ModFolder>
docker compose restart
```

### 6.3 Inspecting Mods & Checking Workshop Updates

```bash
./scripts/ctl.sh mods list
./scripts/ctl.sh mods list --json
./scripts/ctl.sh mods check
./scripts/ctl.sh update --if-empty
```

- **Compatibility Note:** Only UE5 Modkit `.pak` / `.utoc` mods belong on the dedicated server; client-only DLL injectors (such as UE4SS overlays) belong on the player client. Players should subscribe to the same Steam Workshop mods to match server assets.
- **`gameVersion` Filtering:** UE5 `LogModLoader` automatically disables mods whose `modinfo.json` `gameVersion` is older than the server's `CurrentGameVersion` (`Mod ... is outdated - treating as disabled`); `./scripts/ctl.sh mods list` displays `gameVer=<N>` so outdated Workshop items are easy to spot.
- **Client Load-Order & Mismatch Handshake:** Joining clients whose active mod load order differs from `Saved/Config/modloadorder.json` are prompted in-game with the server's exact `WORKSHOP_MODS` priority order. Missing or extra client mods follow each mod's `modinfo.json` `"enforceSameMods"` policy (`WarningOnly` displays a dismissible warning dialog while allowing login; `Enforce` rejects mismatched joins).

---

## 7. Updates, Monitoring & Lifecycle Webhooks

### 7.1 Player-Safe Updates, Branches & Maintenance

- **Applying `.env` Changes:** Docker Compose does **not** re-read `.env` on `docker compose restart`. Always run `docker compose up -d` after editing `.env`.
- **Manual Player-Safe Updates:**
  ```bash
  # Check Steam for a newer buildid on your active branch (no restart)
  ./scripts/ctl.sh update-check

  # Gracefully restart & update only if a server or Workshop mod update exists AND 0 players are online
  ./scripts/ctl.sh update --if-empty

  # Scheduled maintenance reboot (immediately if empty, or after a 120s countdown)
  ./scripts/ctl.sh reboot --if-empty --warn 120
  ```
- **Automated Update Checks:**
  - **Recommended (any Docker host — Compose, Portainer, Unraid, TrueNAS):** Set `AUTO_UPDATE_INTERVAL_MINUTES=60` (with `AUTO_UPDATE_IF_EMPTY=1`) in `.env` and run `docker compose up -d`. The loop runs inside the container, needs no host timer or `docker exec`, and pauses automatically when stopped with `docker compose down`.
  - **Optional host `systemd` alternative:** Install [contrib/systemd/bellwright-auto-update.service](../contrib/systemd/bellwright-auto-update.service) and [contrib/systemd/bellwright-auto-update.timer](../contrib/systemd/bellwright-auto-update.timer); `./scripts/ctl.sh update --if-empty` exits `0` cleanly when the container is stopped.
- **Steam Preview / Beta Branches (`STEAM_BRANCH`):** Set `STEAM_BRANCH=preview` in `.env` and run `docker compose up -d` (place private branch passwords in `./secrets/steam_beta_password`, mode `0600`). Clear `STEAM_BRANCH=` and run `docker compose up -d` to return to `public`.
- **Pre-Provisioning (`SETUP_ONLY=1`) & Disk Savings (`STRIP_PDB_SYMBOLS=1`):** Run `docker compose run --rm -e SETUP_ONLY=1 bellwright` to download App ID `4664430`, stage `WORKSHOP_MODS`, and initialize `/data/.wine` without launching UE5. Set `STRIP_PDB_SYMBOLS=1` in `.env` to reclaim `~2.2 GiB` of `.pdb` debug symbols after updates.
- **Empty-Server Pause (`PAUSE_WHEN_EMPTY`):** Defaults to `1` (`[EmptyServerPause]` pauses world time and raids while `0` players are connected). Set `PAUSE_WHEN_EMPTY=0` in `.env` and run `docker compose up -d` to pass `-NoPauseWhenEmpty` so villagers keep working 24/7 while offline.
- **Crossplay IPv6, Protocol Skew & Extra Flags:** In `PLATFORM_MODE=Crossplay`, set `PUBLIC_IPV6=auto` or a literal IPv6 address (e.g. `2001:db8::10`) to pass `-multihome=::` and `-PublicIPv6=...` behind IPv4 CGNAT. Use `NET_REVISION=<n>` for temporary client/server build skew, or `EXTRA_SERVER_ARGS` for additional space-separated UE5 flags starting with `-`.

### 7.2 Logs, Prometheus Metrics & Lifecycle Webhooks

- **Container & Full UE5 Logs:**
  ```bash
  ./scripts/ctl.sh logs                              # Docker stdout (entrypoint + filtered UE5 output)
  ./scripts/ctl.sh game-log                          # Newest on-disk Saved/Logs/Bellwright-*.log
  ./scripts/ctl.sh game-log --raw --no-follow -n 200 # Unfiltered last 200 lines
  ```
- **JSON & Prometheus Telemetry:** `scripts/bellwright-status.sh` emits single-line JSON, pretty JSON (`--pretty`), or Prometheus text exposition format (`--prometheus`) suitable for `node_exporter` textfile collectors:
  ```bash
  ./scripts/bellwright-status.sh --pretty
  ./scripts/bellwright-status.sh --prometheus
  ```
- **Discord, Slack & Generic JSON Webhooks:** Put your webhook URL in `./secrets/webhook_url` (`mode 0600`, owned by `BELLWRIGHT_UID:BELLWRIGHT_GID`) or set `WEBHOOK_URL` on GUI hosts. Customize notified events with `WEBHOOK_EVENTS` (`start`, `ready`, `update`, `stop`, `crash`). Webhook URLs are redacted from all logs and `unset` before launching UE5.

---

## 8. Troubleshooting

- **Server crashes immediately on a VM (`Illegal instruction` / `AVX2` warning):** UE5 Win64 requires `x86-64-v3` (`AVX2`). On Proxmox/QEMU/KVM VMs, change the virtual CPU type to `host` or `x86-64-v3` and restart the VM.
- **`Permission denied` on `/opt/bellwright` or `/data`:** Host bind directories must be writable by `BELLWRIGHT_UID:BELLWRIGHT_GID` (default `1000:1000`). Run `sudo ./scripts/init-host-dirs.sh` after changing `BELLWRIGHT_UID`/`BELLWRIGHT_GID` in `.env`.
- **Server is running but not visible in the in-game browser:**
  1. Confirm `./scripts/ctl.sh status` reports `"world_ready": true` (first boot takes ~2–5 minutes to download and initialize).
  2. In Bellwright's server browser, enable **Show Password Protected** (required because `REQUIRE_SERVER_PASSWORD=1` is enabled by default).
  3. In `PLATFORM_MODE=Crossplay`, verify your router forwards **UDP** (not TCP) `7850`, `27165`, and `27265` — or configure `PUBLIC_IPV6` if your ISP uses IPv4 CGNAT.
- **`.env` edits did not take effect:** Run `docker compose up -d` (not `docker compose restart`) so Docker Compose recreates the container with the updated environment.
- **Workshop mod installed but missing in-game:** Run `./scripts/ctl.sh mods list` and check `gameVer=<N>`. UE5 disables mods built for an older game version until the mod author updates them on Steam Workshop.
- **Collecting sanitized diagnostics for bug reports:**
  ```bash
  docker compose run --rm --no-deps -e DEBUG=exit bellwright
  ```
