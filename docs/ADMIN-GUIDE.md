# Bellwright Dedicated Server Administration Guide (`bellwright-ctl`)

This guide documents day-to-day administration of the containerized **Bellwright Dedicated Server** (Steam App ID `4664430`) using `/usr/local/bin/bellwright-ctl` and the host wrapper `./scripts/ctl.sh`. Commands assume you are inside your stack directory (for example `/opt/bellwright-server` or `./`).

---

## 1. Architecture & Access Model

Bellwright does **not** implement an in-game admin password or network-exposed RCON port:

- **Join Password (`MIST_SERVER_PASSWORD`):** Gates player entry from the in-game server browser. Recommended production storage is `./secrets/server_password` (`mode 0600`, owned by `BELLWRIGHT_UID:BELLWRIGHT_GID`) with `REQUIRE_SERVER_PASSWORD=1` enforced fail-closed. For GUI platforms (Portainer, Unraid, TrueNAS), `SERVER_PASSWORD` is supported as an environment fallback and redacted from all logs and diagnostics.
- **Loopback Mist Admin Socket (`127.0.0.1:27900/tcp`):** The server's JSON admin listener binds strictly to container loopback `127.0.0.1:${MIST_ADMIN_PORT}`. On every boot, [image/entrypoint.sh](../image/entrypoint.sh) generates an ephemeral 256-bit random `MIST_ADMIN_SECRET` (`openssl rand -hex 32`) into `0600` `/tmp/mist_admin_secret` (never logged to stdout).
- **Admin Boundary:** Host `docker exec` access is your admin authentication. [image/bellwright-ctl.sh](../image/bellwright-ctl.sh) reads `/tmp/mist_admin_secret` automatically over loopback.

---

## 2. `bellwright-ctl` Command Reference

Run live commands with `docker exec bellwright-server bellwright-ctl <command>` or `./scripts/ctl.sh <command>` (which also adds `./scripts/ctl.sh logs`, `./scripts/ctl.sh game-log`, `./scripts/ctl.sh host-status`, and offline `./scripts/ctl.sh restore [target]`):

| Command | Purpose | Live / Offline |
| --- | --- | --- |
| `status` | Returns JSON telemetry (`uptime_s`, `save_file`, `players`, `max_players`, `heartbeat_age_ms`, `memory_mb`, `avg_tick_ms`, `build`, `game_version`, `world_ready`). | Live |
| `broadcast <message...>` | Displays an on-screen announcement to all connected players. | Live |
| `rename <new_name...>` | Renames the live server browser listing without restarting (update `SERVER_NAME` in `.env` to persist across restarts). | Live |
| `countdown <sec> [reason...]` | Broadcasts a shutdown countdown, flushes a clean world save, and exits cleanly so Docker (`restart: unless-stopped`) auto-restarts and updates (`PULL_UPDATES=1`). | Live |
| `cancel-countdown` | Cancels an active shutdown countdown before exit. | Live |
| `save` | Triggers an immediate live `saveworld` flush to `Saved/SaveGames/<SAVE_FILE>_auto.sav`. | Live |
| `snapshot [label]` | Flushes a live save (if running) and writes a gzip-verified archive `savepoint-<UTC_TS>-<label>.tar.gz` (`0600`) under `/data/servers/default/Backups/`. | Live or Offline |
| `backups` | Lists built-in UE5 rolling saves (`World_auto.sav*`) and `savepoint-*.tar.gz` archives. | Live or Offline |
| `restore [target] [--with-config]` | Restores a `savepoint-*.tar.gz` archive or rolling slot (`backup0`); omit `<target>` on a TTY for a numbered interactive picker. Refuses to run while online; creates a `pre-restore` safety snapshot first. | **Offline only** |
| `settings [--json]` | Lists all 23 live gameplay settings with current values, defaults, and allowed options/ranges (`--json` outputs raw JSON). | Live |
| `set <k=v> [<k=v> ...]` | Updates one or more gameplay settings live and triggers a world save immediately. | Live |
| `cheats [status\|on\|off]` | Queries or toggles `mist.Cheats.AllowOnDedicatedServer` live in memory (for brief admin adjustments). | Live |
| `exec <ue5_command...>` | Executes a UE5 console variable or command on the dedicated server and returns `{handled, output}`. | Live |
| `raw <mist_cmd> [json_args]` | Sends a raw Mist JSON RPC command (with optional JSON object args) over `127.0.0.1:27900` for forward compatibility with new RPC verbs. | Live |
| `update-check [--json]` | Compares installed `buildid` against Steam (`api.steamcmd.net` with direct `steamcmd` fallback) on the active branch. | Live or Offline |
| `update [--if-empty] [--warn <sec>]` | Checks Steam for a newer server build **or** Workshop mod update; if available, triggers a graceful `countdown` / `shutdown` (skipping when players are online if `--if-empty` is set) so Docker auto-restarts and updates (`PULL_UPDATES=1`). | Live |
| `reboot [--if-empty] [--warn <sec>]` | Triggers a player-safe scheduled maintenance restart (graceful `shutdown` when empty, or `countdown` + `shutdown` after `--warn <sec>`). | Live |
| `metrics` | Emits Prometheus/OpenMetrics gauges (`bellwright_up`, `world_ready`, `players_online`, `tick_duration_ms`, `memory_megabytes`, `heartbeat_age_ms`, `build_info`). | Live or Offline |
| `mods [list\|check] [--json]` | Lists installed Workshop & Local mods in `modloadorder.json` priority order, or queries Steam Workshop (`GetPublishedFileDetails/v1/`, App ID `1812450`) for mod updates. | Live or Offline |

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

## 3. Saving, Loading, Rolling Back, and Importing/Exporting Saves

### 3.1 Live Saves & Labeled Savepoints

```bash
# Flush an immediate in-place world save
./scripts/ctl.sh save

# Flush a live save and archive a named savepoint before a risky raid or update
./scripts/ctl.sh snapshot before-brigand-raid
```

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

# 3. Restore either a savepoint archive or UE5's built-in 'backup0' slot
#    (automatically saves your current world to savepoint-*-pre-restore.tar.gz first)
./scripts/ctl.sh restore savepoint-20261209T014950Z-preboot.tar.gz

# Optional: add --with-config to also restore Saved/Config alongside Saved/SaveGames
# Optional: restore UE5's previous rolling autosave slot directly:
# ./scripts/ctl.sh restore backup0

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

## 4. Live Gameplay Settings Management (`settings` & `set`)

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

| Key | Label | Type | Default | Allowed Values / Range |
| --- | --- | --- | --- | --- |
| `raids_enabled` | Raids enabled | `bool` | `true` | `true`, `false` |
| `raids_on_outposts_enabled` | Raids on outposts enabled | `bool` | `true` | `true`, `false` |
| `raid_frequency` | Raid frequency | `enum` | `Medium` | `Low`, `Medium`, `High` |
| `raid_strength` | Raid strength | `enum` | `Medium` | `Easy`, `Medium`, `Hard`, `VeryHard`, `Impossible` |
| `brigands_raid_frequency` | Brigands reclamation party frequency | `enum` | `Medium` | `Low`, `Medium`, `High` |
| `brigands_raid_strength` | Brigands reclamation party strength | `enum` | `Medium` | `Easy`, `Medium`, `Hard`, `VeryHard`, `Impossible` |
| `bandits_migration_frequency` | Bandits migration frequency | `enum` | `Medium` | `None`, `Low`, `Medium`, `High` |
| `bandit_patrols_frequency` | Bandit patrols frequency | `enum` | `Medium` | `Low`, `Medium`, `High` |
| `bandit_patrols_strength` | Bandit patrols strength | `enum` | `Medium` | `Low`, `Medium`, `High` |
| `multiple_threats_enabled` | Multiple threats at once | `bool` | `false` | `true`, `false` |
| `food_spoilage_speed` | Food spoilage speed | `number` | `1` | `0.25` .. `2` |
| `hunger_speed` | Hunger speed | `number` | `1` | `0.25` .. `2` |
| `equipment_breaking_speed` | Equipment breaking speed | `number` | `1` | `0.25` .. `2` |
| `skills_learning_speed` | Skill learning speed | `number` | `1` | `0.5` .. `2` |
| `melee_damage` | Melee damage | `number` | `1` | `0.25` .. `4` |
| `ranged_damage` | Ranged damage | `number` | `1` | `0.25` .. `4` |
| `weapon_requirements_enabled` | Weapon skill requirements | `bool` | `true` | `true`, `false` |
| `armor_requirements_enabled` | Armor skill requirements | `bool` | `true` | `true`, `false` |
| `fishing_difficulty_preset` | Fishing difficulty preset | `enum` | `Medium` | `Easy`, `Medium`, `Hard`, `VeryHard` |
| `show_dialogue_choice_effects` | Show dialogue choice effects | `bool` | `true` | `true`, `false` |
| `village_needs` | Village needs | `number` | `1` | `0.25` .. `2` |
| `village_needs_prosperity_reward` | Village needs prosperity reward | `number` | `1` | `0.5` .. `2` |
| `village_needs_prosperity_penalty` | Village needs prosperity penalty | `number` | `1` | `0.25` .. `2` |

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

| CVar | Effect | Live (`bellwright-ctl exec`) | Persistent (`.env` `UE_INI_OVERRIDES`) |
| --- | --- | --- | --- |
| `mist.DisableDeathItemDrop` | Prevents dropping items on death (`1` = keep inventory, `0` = default). | `bellwright-ctl exec "mist.DisableDeathItemDrop 1"` | `Engine:[SystemSettings]:mist.DisableDeathItemDrop=1` |
| `mist.GlobalDamageMultiplier` | Scales global combat damage (default `1.0`). | `bellwright-ctl exec "mist.GlobalDamageMultiplier 1.0"` | `Engine:[SystemSettings]:mist.GlobalDamageMultiplier=1.0` |
| `Mist.Navigation.NavmeshLocationCheck` | Auto-unstucks characters/horses off navmesh (`0` = off, `1` = log, `2` = teleport). | `bellwright-ctl exec "Mist.Navigation.NavmeshLocationCheck 2"` | `Engine:[SystemSettings]:Mist.Navigation.NavmeshLocationCheck=2` |
| `Mist.Building.SkipRequireWaterChecks` | Allows placing water-dependent structures anywhere (`1` = skip). | `bellwright-ctl exec "Mist.Building.SkipRequireWaterChecks 1"` | `Engine:[SystemSettings]:Mist.Building.SkipRequireWaterChecks=1` |
| `Mist.Building.SkipNeutralSettlementsChecks` | Allows building near neutral villages (`1` = skip). | `bellwright-ctl exec "Mist.Building.SkipNeutralSettlementsChecks 1"` | `Engine:[SystemSettings]:Mist.Building.SkipNeutralSettlementsChecks=1` |
| `t.MaxFps` | Adjusts live UE5 server tick-rate ceiling. | `bellwright-ctl exec "t.MaxFps 60"` | Configured via `FPS_CAP=60` in `.env` |

Multiple overrides are semicolon-separated in `.env`:

```bash
UE_INI_OVERRIDES=Engine:[SystemSettings]:mist.DisableDeathItemDrop=1;Engine:[SystemSettings]:Mist.Navigation.NavmeshLocationCheck=2
```

---

## 6. Updates, Steam Preview Branches, Tuning & Monitoring

- **Applying `.env` Changes:** Docker Compose does **not** re-read `.env` on `docker compose restart`. Always run `docker compose up -d` after editing `.env`.
- **Crossplay IPv6, Protocol Skew & Extra Flags:** In `PLATFORM_MODE=Crossplay` (Steam + Windows Xbox PC App / GDK), set `PUBLIC_IPV6=auto` or a literal IPv6 address (e.g. `2001:db8::10`) to pass `-multihome=:: -PublicIPv6=...` behind IPv4 CGNAT. Use `NET_REVISION=<n>` to override `-NetRevision` during temporary client/server build skew, or `EXTRA_SERVER_ARGS` for additional space-separated UE5 flags starting with `-`.
- **Inspecting Full UE5 Logs (`./scripts/ctl.sh game-log`):** Tails the newest on-disk `Saved/Logs/Bellwright-*.log` (filtering Wine `GetAdaptersAddresses` noise by default; pass `--raw`, `--no-follow`, or `-n <lines>` as needed).
- **Player-Aware Updates:**
  ```bash
  # Check Steam for a newer buildid on your active branch (no restart)
  ./scripts/ctl.sh update-check

  # Gracefully restart & update only if a server or Workshop mod update exists AND 0 players are online
  ./scripts/ctl.sh update --if-empty
  ```
- **Steam Preview / Beta Branches (`STEAM_BRANCH`):** Set `STEAM_BRANCH=preview` in `.env` and run `docker compose up -d`; clear `STEAM_BRANCH=` and run `docker compose up -d` to return to `-beta public`.
- **`.pdb` Symbol Pruning (`STRIP_PDB_SYMBOLS=1`):** Reclaims `~2.2 GiB` of Visual Studio debug symbol files after SteamCMD updates on storage-constrained hosts.
- **Host-Side JSON & Prometheus Telemetry (`scripts/bellwright-status.sh`):** Emits single-line JSON, pretty JSON (`--pretty`), or Prometheus text exposition format (`--prometheus`) for monitoring tools and `node_exporter` textfile collectors:
  ```bash
  ./scripts/bellwright-status.sh --pretty
  ./scripts/bellwright-status.sh --prometheus
  ```
- **In-Container Auto-Updates & Lifecycle Webhooks:** For NAS/GUI hosts without `systemd`, set `AUTO_UPDATE_INTERVAL_MINUTES=60` (with `AUTO_UPDATE_IF_EMPTY=1`) in `.env` — or install [contrib/systemd/bellwright-auto-update.timer](../contrib/systemd/bellwright-auto-update.timer) on `systemd` hosts. Set `WEBHOOK_URL_FILE=/run/secrets/webhook_url` (or `WEBHOOK_URL`) for Discord, Slack, or generic JSON lifecycle notifications (`start`, `ready`, `update`, `stop`, `crash`).
- **Pre-Provisioning (`SETUP_ONLY=1`):** Run `docker compose run --rm -e SETUP_ONLY=1 bellwright` to download App ID `4664430`, stage `WORKSHOP_MODS`, and initialize `/data/.wine` before starting the server.
- **Zero-Secret Diagnostics (`DEBUG=exit`):**
  ```bash
  docker compose run --rm --no-deps -e DEBUG=exit bellwright
  ```

---

## 7. Mod Management (`WORKSHOP_MODS`, Local Modkit Mods & `bellwright-ctl mods`)

The server loads UE5 Modkit `.pak` / `.utoc` mods from `-ModsDir=Z:\data\servers\default\Mods` (`./server_data/servers/default/Mods/`).

### 7.1 Declarative Steam Workshop Mods (`WORKSHOP_MODS`)

Set `WORKSHOP_MODS` in `.env` to a comma- or semicolon-separated list of numeric Bellwright Steam Workshop item IDs (App ID `1812450`), ordered **highest-to-lowest priority**:

```bash
WORKSHOP_MODS=3753177525,3843930802
```

Apply with `docker compose up -d`. On boot, [image/entrypoint.sh](../image/entrypoint.sh):
1. Validates that every token in `WORKSHOP_MODS` is a positive integer.
2. Downloads/updates each Workshop mod anonymously via SteamCMD (`+workshop_download_item 1812450 <id>`), falling back to intact installed copies during transient Steam outages and failing closed if a newly requested mod cannot be downloaded.
3. Parses `modinfo.json` (UTF-8 and UTF-16LE-BOM), stages files atomically through `Mods.staging` into `./server_data/servers/default/Mods/<folderName>/` with `"active": true`, prunes Workshop mods removed from `WORKSHOP_MODS`, and writes `./server_data/servers/default/Saved/Config/modloadorder.json`.
4. **Never deletes** user-copied Local Modkit folders (`steamId: 0` or absent).

### 7.2 Manual Local Modkit Mods

Copy any non-Workshop Modkit mod folder (containing `modinfo.json` and `.pak`/`.utoc`/`.ucas` files) into `./server_data/servers/default/Mods/<ModFolder>/`, match ownership to `BELLWRIGHT_UID:BELLWRIGHT_GID`, and restart:

```bash
sudo chown -R 1000:1000 ./server_data/servers/default/Mods/<ModFolder>
docker compose restart
```

### 7.3 Inspecting Mods & Checking Workshop Updates

```bash
./scripts/ctl.sh mods list
./scripts/ctl.sh mods list --json
./scripts/ctl.sh mods check
./scripts/ctl.sh update --if-empty
```

- **Compatibility Note:** Only UE5 Modkit `.pak` / `.utoc` mods belong on the dedicated server; client-only DLL injectors (such as UE4SS overlays) belong on the player client. Players should subscribe to the same Steam Workshop mods to match server assets.
- **`gameVersion` Filtering:** UE5 `LogModLoader` automatically disables mods whose `modinfo.json` `gameVersion` is older than the server's `CurrentGameVersion` (`Mod ... is outdated - treating as disabled`); `./scripts/ctl.sh mods list` displays `gameVer=<N>` so outdated Workshop items are easy to spot.
- **Client Load-Order & Mismatch Handshake:** Joining clients whose active mod load order differs from `Saved/Config/modloadorder.json` are prompted in-game with the server's exact `WORKSHOP_MODS` priority order. Missing or extra client mods follow each mod's `modinfo.json` `"enforceSameMods"` policy (`WarningOnly` displays a dismissible warning dialog while allowing login; `Enforce` rejects mismatched joins).
