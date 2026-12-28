#!/usr/bin/env bash
# Read-only, zero-secret host-side JSON telemetry helper for Bellwright Dedicated Server.
# Combines Docker container health, installed Steam buildid/branch, and live Mist admin
# telemetry for monitoring tools (Home Assistant, Prometheus, Uptime Kuma, Zabbix, etc.)
# without exposing the loopback-only Mist admin socket.
set -Eeuo pipefail
export LC_ALL=C

STACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
read_env_container() {
  local env_file="${STACK_DIR}/.env"
  [[ -r "${env_file}" ]] || return 0
  awk '
    /^[[:space:]]*BELLWRIGHT_CONTAINER_NAME=/ {
      val = substr($0, index($0, "=") + 1)
      sub(/[[:space:]]+#.*/, "", val)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      gsub(/^["'\'']|["'\'']$/, "", val)
      sub(/\r$/, "", val)
      res = val
    }
    END { if (res != "") print res }
  ' "${env_file}"
}
CONTAINER_NAME="${BELLWRIGHT_CONTAINER_NAME:-$(read_env_container)}"
CONTAINER_NAME="${CONTAINER_NAME:-bellwright-server}"
PRETTY=0
PROMETHEUS=0
FAIL_WHEN_UNHEALTHY=0

usage() {
  cat <<'EOF'
Usage: bellwright-status.sh [--pretty | --prometheus] [--container <name>] [--fail-when-unhealthy]

Emits valid single-line JSON (or pretty JSON with --pretty, or Prometheus text exposition
format with --prometheus) combining Docker container state, installed Steam buildid/branch,
and live Mist admin status.
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --pretty)
      PRETTY=1
      shift
      ;;
    --prometheus)
      PROMETHEUS=1
      shift
      ;;
    --container)
      (( $# >= 2 )) || { usage >&2; exit 2; }
      CONTAINER_NAME="$2"
      shift 2
      ;;
    --fail-when-unhealthy)
      FAIL_WHEN_UNHEALTHY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option '$1'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

command -v docker >/dev/null 2>&1 || { echo "ERROR: docker CLI not found" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "ERROR: python3 not found" >&2; exit 1; }

emit_offline() {
  local cstatus="$1" chealth="$2"
  python3 -c '
import json, sys
pretty = sys.argv[1] == "1"
prom = sys.argv[2] == "1"
container, cstatus, chealth = sys.argv[3:6]
if prom:
    esc = container.replace("\\", "\\\\").replace("\"", "\\\"")
    print("# HELP bellwright_up Whether the Bellwright Mist admin socket is reachable (1 = up, 0 = down).")
    print("# TYPE bellwright_up gauge")
    print(f"bellwright_up{{container=\"{esc}\"}} 0")
    print("# HELP bellwright_container_healthy Whether Docker reports the container healthy (1 = healthy, 0 = not healthy).")
    print("# TYPE bellwright_container_healthy gauge")
    print(f"bellwright_container_healthy{{container=\"{esc}\"}} 0")
    print("# HELP bellwright_world_ready Whether the Bellwright world is loaded and ready for players.")
    print("# TYPE bellwright_world_ready gauge")
    print(f"bellwright_world_ready{{container=\"{esc}\"}} 0")
    print("# HELP bellwright_players_online Number of currently connected players.")
    print("# TYPE bellwright_players_online gauge")
    print(f"bellwright_players_online{{container=\"{esc}\"}} 0")
else:
    payload = {
        "container": container,
        "online": False,
        "container_status": cstatus,
        "container_health": chealth,
        "world_ready": False,
        "players": 0,
        "max_players": 0,
    }
    print(json.dumps(payload, indent=2) if pretty else json.dumps(payload, separators=(",", ":")))
' "${PRETTY}" "${PROMETHEUS}" "${CONTAINER_NAME}" "${cstatus}" "${chealth}"
  (( FAIL_WHEN_UNHEALTHY == 1 )) && exit 1
  exit 0
}

inspect_out=""
if ! inspect_out="$(docker inspect --format '{{.State.Status}}|{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${CONTAINER_NAME}" 2>/dev/null)"; then
  emit_offline "absent" "none"
fi

container_status="${inspect_out%%|*}"
container_health="${inspect_out#*|}"

if [[ "${container_status}" != "running" ]]; then
  emit_offline "${container_status}" "${container_health}"
fi

mist_json=""
if ! mist_json="$(docker exec "${CONTAINER_NAME}" bellwright-ctl status 2>/dev/null)"; then
  emit_offline "${container_status}" "${container_health}"
fi

manifest_info="$(docker exec "${CONTAINER_NAME}" bash -c '
  m="${INSTALL_DIR:-/opt/bellwright}/steamapps/appmanifest_${STEAM_APP_ID:-4664430}.acf"
  if [[ -f "$m" ]]; then
    bid="$(awk '\''$1 == "\"buildid\"" { gsub(/^"|"$/, "", $2); print $2; exit }'\'' "$m")"
    br="${STEAM_BRANCH:-}"
    if [[ -z "$br" ]]; then
      br="$(awk '\''$1 == "\"betakey\"" { gsub(/^"|"$/, "", $2); print $2; exit }'\'' "$m")"
    fi
    printf "%s|%s\n" "${bid:-unknown}" "${br:-public}"
  else
    printf "unknown|public\n"
  fi
' 2>/dev/null || echo "unknown|public")"
buildid="${manifest_info%%|*}"
branch="${manifest_info#*|}"

rc=0
python3 -c '
import json, sys
pretty = sys.argv[1] == "1"
prom = sys.argv[2] == "1"
fail_unhealthy = sys.argv[3] == "1"
container, cstatus, chealth, buildid, branch = sys.argv[4:9]
try:
    mist = json.loads(sys.argv[9])
    if not isinstance(mist, dict):
        raise ValueError("not an object")
except Exception:
    sys.exit(2)

world_ready = bool(mist.get("world_ready", False))
if prom:
    def esc(v):
        return str(v).replace("\\", "\\\\").replace("\"", "\\\"")
    c = esc(container)
    br = esc(branch)
    bid = esc(buildid)
    gv = esc(mist.get("game_version", 0))
    healthy_i = 1 if chealth == "healthy" else 0
    ready_i = 1 if world_ready else 0
    players = mist.get("players", 0)
    max_players = mist.get("max_players", 0)
    tick_ms = mist.get("avg_tick_ms", 0)
    mem_mb = mist.get("memory_mb", 0)
    hb_ms = mist.get("heartbeat_age_ms", 0)
    uptime_s = mist.get("uptime_s", 0)
    print("# HELP bellwright_build_info Installed Bellwright dedicated server build metadata.")
    print("# TYPE bellwright_build_info gauge")
    print(f"bellwright_build_info{{container=\"{c}\",branch=\"{br}\",buildid=\"{bid}\",game_version=\"{gv}\"}} 1")
    print("# HELP bellwright_up Whether the Bellwright Mist admin socket is reachable (1 = up, 0 = down).")
    print("# TYPE bellwright_up gauge")
    print(f"bellwright_up{{container=\"{c}\"}} 1")
    print("# HELP bellwright_container_healthy Whether Docker reports the container healthy (1 = healthy, 0 = not healthy).")
    print("# TYPE bellwright_container_healthy gauge")
    print(f"bellwright_container_healthy{{container=\"{c}\"}} {healthy_i}")
    print("# HELP bellwright_world_ready Whether the Bellwright world is loaded and ready for players.")
    print("# TYPE bellwright_world_ready gauge")
    print(f"bellwright_world_ready{{container=\"{c}\"}} {ready_i}")
    print("# HELP bellwright_players_online Number of currently connected players.")
    print("# TYPE bellwright_players_online gauge")
    print(f"bellwright_players_online{{container=\"{c}\"}} {players}")
    print("# HELP bellwright_players_max Configured maximum concurrent players.")
    print("# TYPE bellwright_players_max gauge")
    print(f"bellwright_players_max{{container=\"{c}\"}} {max_players}")
    print("# HELP bellwright_tick_duration_ms Average server game-thread tick duration in milliseconds.")
    print("# TYPE bellwright_tick_duration_ms gauge")
    print(f"bellwright_tick_duration_ms{{container=\"{c}\"}} {tick_ms}")
    print("# HELP bellwright_memory_megabytes Server process memory usage in megabytes.")
    print("# TYPE bellwright_memory_megabytes gauge")
    print(f"bellwright_memory_megabytes{{container=\"{c}\"}} {mem_mb}")
    print("# HELP bellwright_heartbeat_age_ms Milliseconds elapsed since last UE5 GameThread heartbeat.")
    print("# TYPE bellwright_heartbeat_age_ms gauge")
    print(f"bellwright_heartbeat_age_ms{{container=\"{c}\"}} {hb_ms}")
    print("# HELP bellwright_uptime_seconds Server process uptime in seconds.")
    print("# TYPE bellwright_uptime_seconds gauge")
    print(f"bellwright_uptime_seconds{{container=\"{c}\"}} {uptime_s}")
else:
    payload = {
        "container": container,
        "online": world_ready,
        "container_status": cstatus,
        "container_health": chealth,
        "steam_buildid": buildid,
        "steam_branch": branch,
    }
    payload.update(mist)
    print(json.dumps(payload, indent=2) if pretty else json.dumps(payload, separators=(",", ":")))
if fail_unhealthy and (chealth != "healthy" or not world_ready):
    sys.exit(1)
' "${PRETTY}" "${PROMETHEUS}" "${FAIL_WHEN_UNHEALTHY}" "${CONTAINER_NAME}" "${container_status}" "${container_health}" "${buildid}" "${branch}" "${mist_json}" || rc=$?

if (( rc == 2 )); then
  emit_offline "${container_status}" "${container_health}"
fi
exit "${rc}"
