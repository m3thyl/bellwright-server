#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

: "${SERVER_NAME:=Bellwright Server}"
: "${SAVE_FILE:=World}"
: "${MAX_PLAYERS:=8}"
: "${GAME_PORT:=7850}"
: "${QUERY_PORT:=27165}"
: "${PING_PORT:=27265}"
: "${FPS_CAP:=60}"
: "${PAUSE_WHEN_EMPTY:=1}"
: "${PLATFORM_MODE:=Steam}"
: "${PUBLIC_IPV6:=}"
: "${NET_REVISION:=}"
: "${MIST_ADMIN_PORT:=27900}"
: "${USER_DIR:=/data/servers/default}"
: "${INSTALL_DIR:=/opt/bellwright}"
: "${STEAMCMD_BIN:=/home/steam/steamcmd/steamcmd.sh}"
: "${STEAM_APP_ID:=4664430}"
: "${STEAM_WORKSHOP_APP_ID:=1812450}"
: "${PULL_UPDATES:=1}"
: "${VALIDATE_ON_UPDATE:=0}"
: "${STEAMCMD_RETRIES:=3}"
: "${STEAM_BRANCH:=}"
: "${STEAM_BETA_PASSWORD_FILE:=/run/secrets/steam_beta_password}"
: "${REQUIRE_SERVER_PASSWORD:=1}"
: "${MAX_HEARTBEAT_AGE_MS:=30000}"
: "${LOG_RETENTION_COUNT:=14}"
: "${SAVE_SNAPSHOT_RETENTION:=10}"
: "${UE_LOG_CMDS:=LogSteamSocketsAPI Off, LogNet Warning}"
: "${SUPPRESS_STEAMSOCKETS_ADAPTER_SPAM:=1}"
: "${UE_INI_OVERRIDES:=}"
: "${EXTRA_SERVER_ARGS:=}"
: "${UE_PERF_THREADS:=0}"
: "${UE_WORKER_THREADS:=}"
: "${GAME_SETTINGS:=}"
: "${WORKSHOP_MODS:=}"
: "${STRIP_PDB_SYMBOLS:=0}"
: "${BELLWRIGHT_PROC_CPUINFO:=/proc/cpuinfo}"
: "${DEBUG:=0}"
: "${MIN_FREE_DISK_GB:=8}"
: "${MIN_RECOMMENDED_RAM_MIB:=6144}"
: "${SERVER_PASSWORD_FILE:=/run/secrets/server_password}"
: "${SERVER_PASSWORD:=}"
: "${WEBHOOK_URL_FILE:=/run/secrets/webhook_url}"
: "${WEBHOOK_URL:=}"
: "${WEBHOOK_EVENTS:=start,ready,update,stop,crash}"
: "${AUTO_UPDATE_INTERVAL_MINUTES:=0}"
: "${AUTO_UPDATE_IF_EMPTY:=1}"
: "${AUTO_UPDATE_WARN_SECONDS:=300}"
: "${SETUP_ONLY:=0}"

if ! current_user="$(id -un 2>/dev/null)" || [[ -z "${current_user}" || "${current_user}" =~ ^[0-9]+$ ]]; then
  current_user="bellwright"
fi
export HOME="/tmp/bellwright-home"
export USER="${current_user}"
export LOGNAME="${current_user}"
export XDG_RUNTIME_DIR="/tmp/runtime"
export WINEPREFIX="/data/.wine"
export WINEARCH="win64"
export WINEDEBUG="-all"
export WINEFSYNC="${WINEFSYNC:-1}"
export WINEDLLOVERRIDES="mscoree,mshtml="

validate_uint() {
  local name="$1"
  local val="$2"
  if ! [[ "${val}" =~ ^[0-9]+$ ]]; then
    echo "[entrypoint] ERROR: ${name} must be a non-negative integer, got '${val}'" >&2
    exit 1
  fi
}

validate_port() {
  local name="$1"
  local val="$2"
  validate_uint "${name}" "${val}"
  if (( val < 1 || val > 65535 )); then
    echo "[entrypoint] ERROR: ${name} must be in 1..65535, got '${val}'" >&2
    exit 1
  fi
}

validate_uint "MAX_PLAYERS" "${MAX_PLAYERS}"
validate_uint "FPS_CAP" "${FPS_CAP}"
case "${PAUSE_WHEN_EMPTY,,}" in
  1|true|yes|on|0|false|no|off) ;;
  *)
    echo "[entrypoint] ERROR: PAUSE_WHEN_EMPTY must be a boolean (1/0, true/false, yes/no, on/off), got '${PAUSE_WHEN_EMPTY}'" >&2
    exit 1
    ;;
esac
validate_uint "STEAMCMD_RETRIES" "${STEAMCMD_RETRIES}"
if (( STEAMCMD_RETRIES < 1 )); then
  echo "[entrypoint] ERROR: STEAMCMD_RETRIES must be >= 1, got '${STEAMCMD_RETRIES}'" >&2
  exit 1
fi
validate_uint "MAX_HEARTBEAT_AGE_MS" "${MAX_HEARTBEAT_AGE_MS}"
if (( MAX_HEARTBEAT_AGE_MS < 1000 )); then
  echo "[entrypoint] ERROR: MAX_HEARTBEAT_AGE_MS must be >= 1000 ms, got '${MAX_HEARTBEAT_AGE_MS}'" >&2
  exit 1
fi
if [[ -n "${UE_WORKER_THREADS}" ]]; then
  validate_uint "UE_WORKER_THREADS" "${UE_WORKER_THREADS}"
  if (( UE_WORKER_THREADS < 1 || UE_WORKER_THREADS > 128 )); then
    echo "[entrypoint] ERROR: UE_WORKER_THREADS must be in 1..128, got '${UE_WORKER_THREADS}'" >&2
    exit 1
  fi
fi
validate_uint "LOG_RETENTION_COUNT" "${LOG_RETENTION_COUNT}"
validate_uint "SAVE_SNAPSHOT_RETENTION" "${SAVE_SNAPSHOT_RETENTION}"
validate_uint "MIN_FREE_DISK_GB" "${MIN_FREE_DISK_GB}"
validate_uint "MIN_RECOMMENDED_RAM_MIB" "${MIN_RECOMMENDED_RAM_MIB}"
validate_uint "AUTO_UPDATE_INTERVAL_MINUTES" "${AUTO_UPDATE_INTERVAL_MINUTES}"
if (( AUTO_UPDATE_INTERVAL_MINUTES > 0 && AUTO_UPDATE_INTERVAL_MINUTES < 5 )); then
  echo "[entrypoint] ERROR: AUTO_UPDATE_INTERVAL_MINUTES must be 0 (disabled) or >= 5, got '${AUTO_UPDATE_INTERVAL_MINUTES}'" >&2
  exit 1
fi
validate_uint "AUTO_UPDATE_WARN_SECONDS" "${AUTO_UPDATE_WARN_SECONDS}"
if (( AUTO_UPDATE_INTERVAL_MINUTES > 0 && AUTO_UPDATE_WARN_SECONDS < 10 )); then
  echo "[entrypoint] ERROR: AUTO_UPDATE_WARN_SECONDS must be >= 10 when AUTO_UPDATE_INTERVAL_MINUTES > 0, got '${AUTO_UPDATE_WARN_SECONDS}'" >&2
  exit 1
fi
validate_port "GAME_PORT" "${GAME_PORT}"
validate_port "QUERY_PORT" "${QUERY_PORT}"
validate_port "PING_PORT" "${PING_PORT}"
validate_port "MIST_ADMIN_PORT" "${MIST_ADMIN_PORT}"

case "${PLATFORM_MODE,,}" in
  steam|crossplay|xbox) ;;
  *)
    echo "[entrypoint] ERROR: PLATFORM_MODE must be Steam, Crossplay, or Xbox, got '${PLATFORM_MODE}'" >&2
    exit 1
    ;;
esac

EXTRA_NET_ARGS=()
if [[ -n "${PUBLIC_IPV6}" ]]; then
  if [[ "${PUBLIC_IPV6}" != "auto" ]] && { [[ "${PUBLIC_IPV6}" != *:* ]] || ! [[ "${PUBLIC_IPV6}" =~ ^[0-9A-Fa-f:]+$ ]]; }; then
    echo "[entrypoint] ERROR: PUBLIC_IPV6 must be 'auto' or a literal IPv6 address, got '${PUBLIC_IPV6}'" >&2
    exit 1
  fi
  if [[ "${PLATFORM_MODE,,}" == "steam" ]]; then
    echo "[entrypoint] NOTE: PUBLIC_IPV6 is intended for Crossplay/EOS mode (Steam mode uses Valve SDR relays)." >&2
  fi
  EXTRA_NET_ARGS+=(-multihome=:: -PublicIPv6="${PUBLIC_IPV6}")
fi
if [[ -n "${NET_REVISION}" ]]; then
  validate_uint "NET_REVISION" "${NET_REVISION}"
  EXTRA_NET_ARGS+=(-NetRevision="${NET_REVISION}")
fi

EXTRA_CUSTOM_ARGS=()
if [[ -n "${EXTRA_SERVER_ARGS}" ]]; then
  if [[ "${EXTRA_SERVER_ARGS}" =~ [[:cntrl:]\"] ]]; then
    echo "[entrypoint] ERROR: EXTRA_SERVER_ARGS must not contain double quotes or control characters." >&2
    exit 1
  fi
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    if [[ "${tok,,}" == -serverpassword* ]]; then
      echo "[entrypoint] ERROR: Do not pass -ServerPassword in EXTRA_SERVER_ARGS (exposes password in process list); use SERVER_PASSWORD_FILE or SERVER_PASSWORD instead." >&2
      exit 1
    fi
    if [[ "${tok}" != -* ]]; then
      echo "[entrypoint] ERROR: EXTRA_SERVER_ARGS token '${tok}' must start with '-' (e.g. -NoLog)." >&2
      exit 1
    fi
    EXTRA_CUSTOM_ARGS+=("${tok}")
  done < <(printf '%s\n' "${EXTRA_SERVER_ARGS}" | tr ' \t' '\n')
fi

if [[ -n "${STEAM_BRANCH}" ]] && ! [[ "${STEAM_BRANCH}" =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "[entrypoint] ERROR: STEAM_BRANCH must match [A-Za-z0-9._-]+, got '${STEAM_BRANCH}'" >&2
  exit 1
fi

if [[ "${SERVER_NAME}" == *\"* || "${SAVE_FILE}" == *\"* || "${UE_LOG_CMDS}" == *\"* ]]; then
  echo "[entrypoint] ERROR: SERVER_NAME, SAVE_FILE, and UE_LOG_CMDS must not contain double quotes." >&2
  exit 1
fi

EXTRA_INI_ARGS=()
if [[ -n "${UE_INI_OVERRIDES}" ]]; then
  while IFS= read -r raw_ini; do
    entry="${raw_ini//$'\r'/}"
    entry="${entry#"${entry%%[![:space:]]*}"}"
    entry="${entry%"${entry##*[![:space:]]}"}"
    [[ -n "${entry}" ]] || continue
    entry="${entry#-ini:}"
    if [[ "${entry}" == *\"* ]] || ! [[ "${entry}" =~ ^[A-Za-z0-9_]+:\[.+\]:[A-Za-z0-9_./-]+=.+$ ]]; then
      echo "[entrypoint] ERROR: Invalid UE_INI_OVERRIDES entry '${entry}' (expected Config:[Section]:Key=Value)." >&2
      exit 1
    fi
    EXTRA_INI_ARGS+=("-ini:${entry}")
  done < <(printf '%s\n' "${UE_INI_OVERRIDES}" | tr ';' '\n')
fi

declare -A DECLARATIVE_SETTINGS_MAP=()
DECLARATIVE_SETTINGS_ORDER=()
register_game_setting() {
  local raw="$1"
  local entry="${raw//$'\r'/}"
  entry="${entry#"${entry%%[![:space:]]*}"}"
  entry="${entry%"${entry##*[![:space:]]}"}"
  [[ -n "${entry}" ]] || return 0
  if [[ "${entry}" == *\"* ]] || ! [[ "${entry}" =~ ^([A-Za-z0-9_]+)=([A-Za-z0-9._-]+)$ ]]; then
    echo "[entrypoint] ERROR: Invalid GAME_SETTINGS entry '${entry}' (expected key=value matching [A-Za-z0-9_]+=[A-Za-z0-9._-]+)." >&2
    exit 1
  fi
  local k="${BASH_REMATCH[1],,}"
  local v="${BASH_REMATCH[2]}"
  if [[ -z "${DECLARATIVE_SETTINGS_MAP[${k}]+x}" ]]; then
    DECLARATIVE_SETTINGS_ORDER+=("${k}")
  fi
  DECLARATIVE_SETTINGS_MAP["${k}"]="${v}"
}

if [[ -n "${GAME_SETTINGS}" ]]; then
  while IFS= read -r raw_setting; do
    register_game_setting "${raw_setting}"
  done < <(printf '%s\n' "${GAME_SETTINGS}" | tr ';,' '\n')
fi

while IFS= read -r env_name; do
  [[ -n "${env_name}" ]] || continue
  setting_key="${env_name#BELLWRIGHT_SETTING_}"
  setting_val="${!env_name}"
  [[ -n "${setting_val}" ]] || continue
  register_game_setting "${setting_key}=${setting_val}"
done < <(compgen -v BELLWRIGHT_SETTING_ || true)

DECLARATIVE_SETTINGS=()
for k in "${DECLARATIVE_SETTINGS_ORDER[@]}"; do
  DECLARATIVE_SETTINGS+=("${k}=${DECLARATIVE_SETTINGS_MAP[${k}]}")
done

WORKSHOP_MOD_IDS=()
declare -A WORKSHOP_MOD_SET=()
if [[ -n "${WORKSHOP_MODS}" ]]; then
  while IFS= read -r raw_mod_id; do
    mod_id="${raw_mod_id//$'\r'/}"
    mod_id="${mod_id#"${mod_id%%[![:space:]]*}"}"
    mod_id="${mod_id%"${mod_id##*[![:space:]]}"}"
    [[ -n "${mod_id}" ]] || continue
    if ! [[ "${mod_id}" =~ ^[1-9][0-9]*$ ]]; then
      echo "[entrypoint] ERROR: Invalid WORKSHOP_MODS item ID '${mod_id}' (expected positive integer Steam Workshop ID)." >&2
      exit 1
    fi
    if [[ -z "${WORKSHOP_MOD_SET[${mod_id}]+x}" ]]; then
      WORKSHOP_MOD_SET["${mod_id}"]=1
      WORKSHOP_MOD_IDS+=("${mod_id}")
    fi
  done < <(printf '%s\n' "${WORKSHOP_MODS}" | tr ',; \t' '\n')
fi

mkdir -p "${HOME}" "${XDG_RUNTIME_DIR}"
chmod 0700 "${HOME}" "${XDG_RUNTIME_DIR}"

SERVER_EXE="${INSTALL_DIR}/Bellwright/Binaries/Win64/BellwrightServer-Win64-Shipping.exe"
MANIFEST_PATH="${INSTALL_DIR}/steamapps/appmanifest_${STEAM_APP_ID}.acf"
SERVER_PID=""
CHILD_PID=""
SETTINGS_SYNC_PID=""
AUTO_UPDATE_PID=""
CPU_ISA_STATUS="unknown"
WINE_SYNC_MODE="wineserver (/dev/ntsync not mounted)"
if [[ -c /dev/ntsync ]]; then
  if [[ -r /dev/ntsync && -w /dev/ntsync ]]; then
    WINE_SYNC_MODE="ntsync (/dev/ntsync active)"
  else
    WINE_SYNC_MODE="wineserver (/dev/ntsync permission denied for UID $(id -u))"
  fi
fi
SERVER_PASSWORD_NOTICE_LOGGED=0
ACTIVE_WEBHOOK_URL=""
WEBHOOK_SOURCE="not present"

if [[ -n "${WEBHOOK_URL_FILE}" && -r "${WEBHOOK_URL_FILE}" ]]; then
  ACTIVE_WEBHOOK_URL="$(tr -d '\r\n' < "${WEBHOOK_URL_FILE}")"
  if [[ -n "${ACTIVE_WEBHOOK_URL}" ]]; then
    WEBHOOK_SOURCE="present via file (redacted)"
  fi
elif [[ -n "${WEBHOOK_URL_FILE}" && -e "${WEBHOOK_URL_FILE}" && ! -r "${WEBHOOK_URL_FILE}" ]]; then
  WEBHOOK_SOURCE="unreadable (${WEBHOOK_URL_FILE} permission denied)"
fi
if [[ -z "${ACTIVE_WEBHOOK_URL}" && -n "${WEBHOOK_URL}" ]]; then
  ACTIVE_WEBHOOK_URL="$(printf '%s' "${WEBHOOK_URL}" | tr -d '\r\n')"
  if [[ -n "${ACTIVE_WEBHOOK_URL}" ]]; then
    WEBHOOK_SOURCE="present via env (redacted)"
  fi
fi
unset WEBHOOK_URL
if [[ -n "${ACTIVE_WEBHOOK_URL}" ]]; then
  if [[ "${ACTIVE_WEBHOOK_URL}" =~ [[:space:][:cntrl:]] ]] || ! [[ "${ACTIVE_WEBHOOK_URL}" =~ ^https?://.+ ]]; then
    unset ACTIVE_WEBHOOK_URL
    echo "[entrypoint] ERROR: Webhook URL must start with https:// or http:// and contain no whitespace or control characters (value redacted)." >&2
    exit 1
  fi
fi

send_webhook() {
  local event="$1"
  local title="$2"
  local msg="$3"
  local level="${4:-info}"
  [[ -n "${ACTIVE_WEBHOOK_URL}" ]] || return 0
  [[ "${WEBHOOK_EVENTS,,}" != "none" ]] || return 0
  if [[ "${WEBHOOK_EVENTS,,}" != "all" ]]; then
    local matched=0 ev_tok
    while IFS= read -r ev_tok; do
      ev_tok="${ev_tok#"${ev_tok%%[![:space:]]*}"}"
      ev_tok="${ev_tok%"${ev_tok##*[![:space:]]}"}"
      if [[ "${ev_tok,,}" == "${event,,}" ]]; then
        matched=1
        break
      fi
    done < <(printf '%s\n' "${WEBHOOK_EVENTS}" | tr ',;' '\n')
    (( matched == 1 )) || return 0
  fi

  local color=3447003
  case "${level}" in
    success) color=3066993 ;;
    warn)    color=15105570 ;;
    error)   color=15158332 ;;
  esac

  local iso_ts payload
  iso_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  case "${ACTIVE_WEBHOOK_URL}" in
    *discord.com/api/webhooks/*|*discordapp.com/api/webhooks/*)
      payload="$(jq -nc --arg t "${title}" --arg d "${msg}" --arg s "${SERVER_NAME}" --arg ts "${iso_ts}" --argjson c "${color}" \
        '{embeds: [{title: $t, description: $d, color: $c, footer: {text: $s}, timestamp: $ts}]}')"
      ;;
    *hooks.slack.com/*)
      payload="$(jq -nc --arg txt "*[${SERVER_NAME}] ${title}*"$'\n'"${msg}" '{text: $txt}')"
      ;;
    *)
      payload="$(jq -nc --arg ev "${event}" --arg lvl "${level}" --arg s "${SERVER_NAME}" --arg t "${title}" --arg d "${msg}" --arg ts "${iso_ts}" \
        '{event: $ev, level: $lvl, server_name: $s, title: $t, message: $d, timestamp: $ts}')"
      ;;
  esac

  curl -fsSL --connect-timeout 5 --max-time 10 \
    -H 'Content-Type: application/json' \
    -X POST \
    -d "${payload}" \
    "${ACTIVE_WEBHOOK_URL}" >/dev/null 2>&1 \
    || echo "[entrypoint] WARNING: Failed to deliver '${event}' webhook notification (endpoint redacted)." >&2
}

check_cpu_portability() {
  local cpuinfo="${BELLWRIGHT_PROC_CPUINFO}"
  local cpu_mhz=""
  if [[ -r "${cpuinfo}" ]]; then
    cpu_mhz="$(awk -F: '/^cpu MHz[[:space:]]*:/ { gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2; exit }' "${cpuinfo}" 2>/dev/null || true)"
    local flags_line=""
    flags_line="$(awk -F: '/^flags[[:space:]]*:/ { print $2; exit }' "${cpuinfo}" 2>/dev/null || true)"
    if [[ -n "${flags_line}" ]]; then
      local has_avx=0 has_avx2=0
      [[ " ${flags_line} " == *" avx "* ]] && has_avx=1
      [[ " ${flags_line} " == *" avx2 "* ]] && has_avx2=1
      if (( has_avx == 1 && has_avx2 == 1 )); then
        CPU_ISA_STATUS="avx+avx2"
      elif (( has_avx == 1 )); then
        CPU_ISA_STATUS="avx-only (missing avx2)"
      else
        CPU_ISA_STATUS="missing-avx-avx2"
      fi
    fi
  fi

  if ! [[ "${cpu_mhz}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || [[ "${cpu_mhz%%.*}" == "0" ]]; then
    if [[ -z "${CPU_MHZ:-}" ]]; then
      export CPU_MHZ="1500.000"
      echo "[entrypoint] NOTE: 'cpu MHz' not reported in ${cpuinfo}; exporting CPU_MHZ=${CPU_MHZ} for SteamCMD compatibility."
    fi
  fi
}

check_cpu_portability

is_true() {
  case "${1:-}" in
    1|true|TRUE|True|yes|YES|Yes|on|ON|On) return 0 ;;
    *) return 1 ;;
  esac
}

nearest_existing_dir() {
  local p="$1"
  while [[ -n "${p}" && "${p}" != "/" && ! -d "${p}" ]]; do
    p="$(dirname "${p}")"
  done
  if [[ -d "${p}" ]]; then
    printf '%s\n' "${p}"
  else
    printf '/\n'
  fi
}

yn_writable() {
  local probe
  probe="$(nearest_existing_dir "$1")"
  if [[ -w "${probe}" ]]; then
    printf 'yes\n'
  else
    printf 'no\n'
  fi
}

manifest_get_field() {
  local field="$1"
  [[ -f "${MANIFEST_PATH}" ]] || return 0
  awk -v k="\"${field}\"" '$1 == k { gsub(/^"|"$/, "", $2); print $2; exit }' "${MANIFEST_PATH}" 2>/dev/null || true
}

manifest_is_fully_installed() {
  [[ -f "${MANIFEST_PATH}" ]] && grep -qE '"StateFlags"[[:space:]]+"4"' "${MANIFEST_PATH}"
}

manifest_is_structurally_valid() {
  [[ -r "${MANIFEST_PATH}" ]] || return 1
  awk -F '"' -v expected_appid="${STEAM_APP_ID}" '
    { sub(/\r$/, "") }
    /^[[:space:]]*$/ { next }
    !header {
      header = 1
      if ($0 !~ /^[[:space:]]*"AppState"[[:space:]]*$/) invalid = 1
      next
    }
    closed { invalid = 1 }
    /^[[:space:]]*\{[[:space:]]*$/ { depth++; next }
    /^[[:space:]]*\}[[:space:]]*$/ {
      if (--depth < 0) invalid = 1
      if (depth == 0) closed = 1
      next
    }
    depth < 1 { invalid = 1 }
    depth == 1 && ($2 == "appid" || $2 == "buildid") {
      if ($0 !~ /^[[:space:]]*"(appid|buildid)"[[:space:]]+"[0-9]+"[[:space:]]*$/) invalid = 1
      values[$2] = $4
      counts[$2]++
    }
    END {
      if (invalid || !closed || depth != 0 ||
          counts["appid"] != 1 || counts["buildid"] != 1 ||
          values["appid"] != expected_appid || values["buildid"] !~ /[1-9]/) exit 1
    }
  ' "${MANIFEST_PATH}"
}

free_disk_mib() {
  local dir
  dir="$(nearest_existing_dir "$1")"
  local avail_blocks=0 block_size=0
  if read -r avail_blocks block_size < <(stat -f -c '%a %S' "${dir}" 2>/dev/null); then
    if [[ "${avail_blocks}" =~ ^[0-9]+$ && "${block_size}" =~ ^[0-9]+$ ]]; then
      echo $(( avail_blocks * block_size / 1048576 ))
      return 0
    fi
  fi
  echo 0
}

MEM_TOTAL_MIB=0
MEM_AVAIL_MIB=0
CGROUP_LIMIT_MIB="unlimited"
EFF_RAM_MIB=0

read_ram_info() {
  MEM_TOTAL_MIB="$(awk '/^MemTotal:/ {printf "%d", $2 / 1024}' /proc/meminfo 2>/dev/null || echo 0)"
  MEM_AVAIL_MIB="$(awk '/^MemAvailable:/ {printf "%d", $2 / 1024}' /proc/meminfo 2>/dev/null || echo 0)"
  EFF_RAM_MIB="${MEM_AVAIL_MIB}"
  CGROUP_LIMIT_MIB="unlimited"

  local cg_raw=""
  if [[ -r /sys/fs/cgroup/memory.max ]]; then
    cg_raw="$(tr -d '[:space:]' < /sys/fs/cgroup/memory.max 2>/dev/null || true)"
  elif [[ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]]; then
    cg_raw="$(tr -d '[:space:]' < /sys/fs/cgroup/memory/memory.limit_in_bytes 2>/dev/null || true)"
  fi

  if [[ "${cg_raw}" =~ ^[0-9]{1,18}$ ]]; then
    local cg_mib=$(( cg_raw / 1048576 ))
    if (( cg_mib > 0 && (MEM_TOTAL_MIB == 0 || cg_mib <= MEM_TOTAL_MIB) )); then
      CGROUP_LIMIT_MIB="${cg_mib}"
      if (( EFF_RAM_MIB == 0 || cg_mib < EFF_RAM_MIB )); then
        EFF_RAM_MIB="${cg_mib}"
      fi
    fi
  fi
}

log_server_password_env_notice() {
  if (( SERVER_PASSWORD_NOTICE_LOGGED == 0 )); then
    echo "[entrypoint] NOTICE: Using SERVER_PASSWORD environment variable fallback; for production, prefer SERVER_PASSWORD_FILE (/run/secrets/server_password, mode 0600)." >&2
    SERVER_PASSWORD_NOTICE_LOGGED=1
  fi
}

print_debug_diagnostics() {
  local cpu_model wine_ver install_mib data_mib tmp_mib
  local pw_status="not present" beta_pw_status="not present"
  local state_flags build_id beta_key exe_status="missing"
  local file_pw="" env_pw=""

  cpu_model="$(awk -F': ' '/^model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null || uname -m)"
  wine_ver="$(wine --version 2>/dev/null || echo unknown)"
  install_mib="$(free_disk_mib "${INSTALL_DIR}")"
  data_mib="$(free_disk_mib "${USER_DIR}")"
  tmp_mib="$(free_disk_mib "/tmp")"

  if [[ -n "${SERVER_PASSWORD_FILE}" && -r "${SERVER_PASSWORD_FILE}" ]]; then
    file_pw="$(tr -d '\r\n' < "${SERVER_PASSWORD_FILE}")"
  fi
  if [[ -n "${SERVER_PASSWORD}" ]]; then
    env_pw="$(printf '%s' "${SERVER_PASSWORD}" | tr -d '\r\n')"
  fi

  if [[ -n "${file_pw}" && "${file_pw}" != "\${BELLWRIGHT_SERVER_PASSWORD}" ]]; then
    pw_status="present via file (redacted)"
  elif [[ -n "${env_pw}" && "${env_pw}" != "\${BELLWRIGHT_SERVER_PASSWORD}" ]]; then
    log_server_password_env_notice
    pw_status="present via env (redacted)"
  elif [[ -n "${SERVER_PASSWORD_FILE}" && -e "${SERVER_PASSWORD_FILE}" && ! -r "${SERVER_PASSWORD_FILE}" ]]; then
    pw_status="unreadable (${SERVER_PASSWORD_FILE} permission denied)"
  fi
  unset file_pw env_pw

  if [[ -n "${STEAM_BETA_PASSWORD_FILE}" && -r "${STEAM_BETA_PASSWORD_FILE}" && -s "${STEAM_BETA_PASSWORD_FILE}" ]]; then
    beta_pw_status="present (redacted)"
  fi
  [[ -f "${SERVER_EXE}" ]] && exe_status="present"
  state_flags="$(manifest_get_field StateFlags)"
  build_id="$(manifest_get_field buildid)"
  beta_key="$(manifest_get_field betakey)"

  cat <<EOF
[entrypoint] === Bellwright Diagnostic Summary (DEBUG=${DEBUG}) ===
  OS / Kernel   : $(uname -srmo)
  Wine          : ${wine_ver} (sync=${WINE_SYNC_MODE})
  CPU           : ${cpu_model} ($(nproc 2>/dev/null || echo "?") logical cores, ISA=${CPU_ISA_STATUS}, CPU_MHZ=${CPU_MHZ:-auto})
  Memory (MiB)  : effective=${EFF_RAM_MIB}, cgroup_limit=${CGROUP_LIMIT_MIB}, host_avail=${MEM_AVAIL_MIB}, host_total=${MEM_TOTAL_MIB}
  Disk Free     : ${INSTALL_DIR}=${install_mib} MiB, ${USER_DIR}=${data_mib} MiB, /tmp=${tmp_mib} MiB
  Identity      : $(id)
  Writable      : install=$(yn_writable "${INSTALL_DIR}"), data=$(yn_writable "${USER_DIR}"), tmp=$(yn_writable "/tmp")
  Install State : exe=${exe_status}, buildid=${build_id:-none}, StateFlags=${state_flags:-none}, betakey=${beta_key:-public}, STRIP_PDB_SYMBOLS=${STRIP_PDB_SYMBOLS}
  Config        : PLATFORM_MODE=${PLATFORM_MODE}, PUBLIC_IPV6=${PUBLIC_IPV6:-none}, NET_REVISION=${NET_REVISION:-default}, SETUP_ONLY=${SETUP_ONLY}, AUTO_UPDATE=${AUTO_UPDATE_INTERVAL_MINUTES}m (if_empty=${AUTO_UPDATE_IF_EMPTY}, warn=${AUTO_UPDATE_WARN_SECONDS}s), PULL_UPDATES=${PULL_UPDATES}, VALIDATE_ON_UPDATE=${VALIDATE_ON_UPDATE}, STEAMCMD_RETRIES=${STEAMCMD_RETRIES}, STEAM_BRANCH=${STEAM_BRANCH:-public}
  Ports         : GAME=${GAME_PORT}/udp, QUERY=${QUERY_PORT}/udp, PING=${PING_PORT}/udp, MIST_ADMIN=127.0.0.1:${MIST_ADMIN_PORT}/tcp
  Limits/Logs   : MAX_PLAYERS=${MAX_PLAYERS}, FPS_CAP=${FPS_CAP}, PAUSE_WHEN_EMPTY=${PAUSE_WHEN_EMPTY}, WINEFSYNC=${WINEFSYNC}, MAX_HEARTBEAT_AGE_MS=${MAX_HEARTBEAT_AGE_MS}, SAVE_SNAPSHOT_RETENTION=${SAVE_SNAPSHOT_RETENTION}, LOG_RETENTION_COUNT=${LOG_RETENTION_COUNT}
  UE Flags      : UE_PERF_THREADS=${UE_PERF_THREADS}, UE_WORKER_THREADS=${UE_WORKER_THREADS:-auto}, UE_LOG_CMDS=${UE_LOG_CMDS:-none}, SUPPRESS_STEAMSOCKETS_ADAPTER_SPAM=${SUPPRESS_STEAMSOCKETS_ADAPTER_SPAM}, UE_INI_OVERRIDES=${#EXTRA_INI_ARGS[@]} override(s), EXTRA_SERVER_ARGS=${#EXTRA_CUSTOM_ARGS[@]} flag(s), GAME_SETTINGS=${#DECLARATIVE_SETTINGS[@]} override(s), WORKSHOP_MODS=${#WORKSHOP_MOD_IDS[@]} configured
  Secrets       : REQUIRE_SERVER_PASSWORD=${REQUIRE_SERVER_PASSWORD}, server_password=${pw_status}, steam_beta_password=${beta_pw_status}, webhook=${WEBHOOK_SOURCE} (events=${WEBHOOK_EVENTS})
[entrypoint] ====================================================
EOF
}

if [[ "${CPU_ISA_STATUS}" != "avx+avx2" && "${CPU_ISA_STATUS}" != "unknown" ]]; then
  echo "[entrypoint] WARNING: Host CPU flags are missing AVX/AVX2 (${CPU_ISA_STATUS}). Unreal Engine 5 (BellwrightServer-Win64-Shipping.exe) requires x86-64-v3 (AVX2); on Proxmox/QEMU/KVM VMs set CPU type to 'host' or 'x86-64-v3'." >&2
fi

read_ram_info
if [[ "${DEBUG,,}" == "exit" ]]; then
  print_debug_diagnostics
  unset SERVER_PASSWORD
  exit 0
elif is_true "${DEBUG}"; then
  print_debug_diagnostics
fi

# Ensure runtime data and install mount points are writable by the active container UID:GID
if [[ ! -d "${INSTALL_DIR}" || ! -w "${INSTALL_DIR}" ]]; then
  echo "[entrypoint] ERROR: ${INSTALL_DIR} is not writable by container UID:GID $(id -u):$(id -g). Run 'sudo chown -R $(id -u):$(id -g) ./game_files ./server_data' on the host (or match BELLWRIGHT_UID/BELLWRIGHT_GID in .env)." >&2
  exit 1
fi

if ! mkdir -p \
  "${WINEPREFIX}" \
  "${USER_DIR}/Backups" \
  "${USER_DIR}/Mods" \
  "${USER_DIR}/Saved/Config" \
  "${USER_DIR}/Saved/SaveGames" \
  "${USER_DIR}/Saved/Logs" 2>/dev/null; then
  echo "[entrypoint] ERROR: Cannot create runtime directories under ${USER_DIR} or ${WINEPREFIX} as UID:GID $(id -u):$(id -g). Run 'sudo chown -R $(id -u):$(id -g) ./server_data' on the host (or match BELLWRIGHT_UID/BELLWRIGHT_GID in .env)." >&2
  exit 1
fi

if [[ ! -w "${USER_DIR}" || ! -w "${WINEPREFIX}" ]]; then
  echo "[entrypoint] ERROR: ${USER_DIR} or ${WINEPREFIX} is not writable by container UID:GID $(id -u):$(id -g). Run 'sudo chown -R $(id -u):$(id -g) ./server_data' on the host." >&2
  exit 1
fi

wineprefix_uid="$(stat -c '%u' "${WINEPREFIX}" 2>/dev/null || echo "")"
if [[ -n "${wineprefix_uid}" && "${wineprefix_uid}" != "$(id -u)" ]]; then
  echo "[entrypoint] ERROR: Wine prefix ${WINEPREFIX} is owned by UID ${wineprefix_uid}, but container is running as UID $(id -u). Wine requires WINEPREFIX to be owned by the active UID; run 'sudo chown -R $(id -u):$(id -g) ./server_data' on the host." >&2
  exit 1
fi

if (( MIN_RECOMMENDED_RAM_MIB > 0 && EFF_RAM_MIB > 0 && EFF_RAM_MIB < MIN_RECOMMENDED_RAM_MIB )); then
  echo "[entrypoint] WARNING: Effective available memory is ${EFF_RAM_MIB} MiB (< ${MIN_RECOMMENDED_RAM_MIB} MiB recommended); Bellwright may OOM under load." >&2
fi
DATA_FREE_MIB="$(free_disk_mib "${USER_DIR}")"
if (( DATA_FREE_MIB > 0 && DATA_FREE_MIB < 1024 )); then
  echo "[entrypoint] WARNING: Low free disk space on ${USER_DIR} (${DATA_FREE_MIB} MiB free); world saves and savepoints may fail." >&2
fi

# shellcheck disable=SC2329
admin_shutdown() {
  [[ -n "${MIST_ADMIN_SECRET:-}" ]] || return 1
  local lock_file="/tmp/mist_admin.lock"
  exec 4>"${lock_file}" 2>/dev/null || true
  flock -w 10 4 2>/dev/null || true
  if ! exec 3<>"/dev/tcp/127.0.0.1/${MIST_ADMIN_PORT}" 2>/dev/null; then
    exec 4>&- 2>/dev/null || true
    return 1
  fi
  printf '{"secret":"%s"}\n' "${MIST_ADMIN_SECRET}" >&3
  IFS= read -r -t 5 -u 3 _ || true
  printf '{"id":1,"cmd":"shutdown"}\n' >&3
  IFS= read -r -t 5 -u 3 _ || true
  exec 3>&- 3<&- 4>&- 2>/dev/null || true
}

# shellcheck disable=SC2329
cleanup() {
  local graceful=0
  echo "[entrypoint] SIGTERM/SIGINT received; shutting down..."
  if [[ -n "${SETTINGS_SYNC_PID}" ]]; then
    kill -TERM "${SETTINGS_SYNC_PID}" 2>/dev/null || true
    SETTINGS_SYNC_PID=""
  fi
  if [[ -n "${AUTO_UPDATE_PID}" ]]; then
    kill -TERM "${AUTO_UPDATE_PID}" 2>/dev/null || true
    AUTO_UPDATE_PID=""
  fi
  if [[ -n "${CHILD_PID}" ]]; then
    kill -TERM "${CHILD_PID}" 2>/dev/null || true
    for _ in $(seq 1 10); do
      kill -0 "${CHILD_PID}" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "${CHILD_PID}" 2>/dev/null; then
      kill -KILL "${CHILD_PID}" 2>/dev/null || true
    fi
    rm -f /tmp/mist_admin_secret /tmp/mist_admin.lock /tmp/bellwright_webhook_url
    exit 143
  fi
  if [[ -n "${SERVER_PID}" ]]; then
    echo "[entrypoint] Requesting graceful Mist admin shutdown..."
    if admin_shutdown; then
      echo "[entrypoint] Mist admin shutdown command sent; waiting up to 35s for clean exit..."
      graceful=1
    else
      echo "[entrypoint] Mist admin socket unavailable; sending SIGTERM to PID ${SERVER_PID}..." >&2
      kill -TERM "${SERVER_PID}" 2>/dev/null || true
    fi
    for _ in $(seq 1 35); do
      kill -0 "${SERVER_PID}" 2>/dev/null || break
      sleep 1
    done
    if kill -0 "${SERVER_PID}" 2>/dev/null; then
      echo "[entrypoint] Server did not exit within 35s; sending SIGKILL and wineserver -k..." >&2
      kill -KILL "${SERVER_PID}" 2>/dev/null || true
      wineserver -k 2>/dev/null || true
      graceful=0
    fi
  fi
  wineserver -w 2>/dev/null || true
  rm -f /tmp/mist_admin_secret /tmp/mist_admin.lock /tmp/bellwright_webhook_url
  if (( graceful == 1 )); then
    send_webhook "stop" "Bellwright Server Stopped" "${SERVER_NAME} saved world and stopped cleanly." "info"
  fi
  echo "[entrypoint] Shutdown complete."
  if (( graceful == 1 )); then
    exit 0
  fi
  exit 143
}
trap cleanup TERM INT

run_interruptible() {
  "$@" &
  CHILD_PID=$!
  local rc=0
  wait "${CHILD_PID}" || rc=$?
  CHILD_PID=""
  return "${rc}"
}

run_steam_update() {
  local steamcmd_exec="${STEAMCMD_BIN}"
  local steam_home="${HOME}"
  local runtime_dir=""
  if [[ "${STEAMCMD_BIN}" == "/home/steam/steamcmd/steamcmd.sh" ]]; then
    runtime_dir="${INSTALL_DIR}/.steamcmd"
    steam_home="${INSTALL_DIR}/.steam-home"
    mkdir -p "${runtime_dir}" "${steam_home}"
    chmod 0700 "${steam_home}"
    if [[ ! -x "${runtime_dir}/steamcmd.sh" ]]; then
      echo "[entrypoint] Bootstrapping writable SteamCMD runtime at ${runtime_dir}..."
      cp -pR /home/steam/steamcmd/. "${runtime_dir}/"
    fi
    steamcmd_exec="${runtime_dir}/steamcmd.sh"
  fi

  local force_validate=0
  if [[ -f "${MANIFEST_PATH}" ]] && ! manifest_is_structurally_valid; then
    echo "[entrypoint] WARNING: Installed Steam manifest ${MANIFEST_PATH} is corrupt or truncated; moving aside to ${MANIFEST_PATH}.corrupt and re-validating existing files..." >&2
    mv -f "${MANIFEST_PATH}" "${MANIFEST_PATH}.corrupt"
    force_validate=1
  fi

  local base_args=(
    "+@sSteamCmdForcePlatformType" windows
    "+force_install_dir" "${INSTALL_DIR}"
    "+login" anonymous
    "+app_info_update" 1
    "+app_info_print" "${STEAM_APP_ID}"
    "+app_update" "${STEAM_APP_ID}"
  )
  local current_betakey=""
  current_betakey="$(manifest_get_field betakey)"
  if [[ -n "${STEAM_BRANCH}" ]]; then
    echo "[entrypoint] Selecting Steam branch '${STEAM_BRANCH}'..."
    base_args+=("-beta" "${STEAM_BRANCH}")
    if [[ -n "${STEAM_BETA_PASSWORD_FILE}" && -r "${STEAM_BETA_PASSWORD_FILE}" ]]; then
      local beta_pw=""
      beta_pw="$(tr -d '\r\n' < "${STEAM_BETA_PASSWORD_FILE}")"
      if [[ -n "${beta_pw}" ]]; then
        base_args+=("-betapassword" "${beta_pw}")
        echo "[entrypoint] Loaded Steam beta branch password from ${STEAM_BETA_PASSWORD_FILE}."
      fi
      unset beta_pw
    fi
  elif [[ -n "${current_betakey}" && "${current_betakey}" != "public" ]]; then
    echo "[entrypoint] Switching from Steam branch '${current_betakey}' back to 'public'..."
    base_args+=("-beta" "public")
  fi

  local args=("${base_args[@]}")
  if (( force_validate == 1 )) || is_true "${VALIDATE_ON_UPDATE}"; then
    args+=(validate)
  fi
  args+=("+quit")

  local content_log=""
  if [[ -n "${runtime_dir}" ]]; then
    content_log="${runtime_dir}/logs/content_log.txt"
  else
    content_log="${steam_home}/Steam/logs/content_log.txt"
  fi

  local attempt=1 rc=0 denied_recovered=0
  for (( attempt = 1; attempt <= STEAMCMD_RETRIES; attempt++ )); do
    local log_id="" log_offset=0
    if [[ -f "${content_log}" ]]; then
      log_id="$(stat -c '%d:%i' "${content_log}" 2>/dev/null || true)"
      log_offset="$(stat -c '%s' "${content_log}" 2>/dev/null || echo 0)"
    fi

    echo "[entrypoint] Running SteamCMD update for App ID ${STEAM_APP_ID} (attempt ${attempt}/${STEAMCMD_RETRIES})..."
    rc=0
    run_interruptible env HOME="${steam_home}" "${steamcmd_exec}" "${args[@]}" || rc=$?
    if (( rc == 0 )); then
      return 0
    fi
    echo "[entrypoint] WARNING: SteamCMD exited with status ${rc} (attempt ${attempt}/${STEAMCMD_RETRIES})." >&2

    # Self-recovery when Valve revokes anonymous access to an old installed depot manifest
    if (( denied_recovered == 0 )) && [[ -f "${MANIFEST_PATH}" && -f "${content_log}" ]]; then
      local cur_log_id="" cur_log_size=0
      cur_log_id="$(stat -c '%d:%i' "${content_log}" 2>/dev/null || true)"
      cur_log_size="$(stat -c '%s' "${content_log}" 2>/dev/null || echo 0)"
      if [[ ( -z "${log_id}" || "${log_id}" == "${cur_log_id}" ) ]] && (( cur_log_size > log_offset )); then
        if grep -Eq "Failed to get manifest request code|'Access Denied'|Access Denied" < <(tail -c "+$((log_offset + 1))" "${content_log}" 2>/dev/null); then
          denied_recovered=1
          echo "[entrypoint] WARNING: Steam denied anonymous access to the installed depot manifest; moving ${MANIFEST_PATH} -> ${MANIFEST_PATH}.denied and re-validating existing files..." >&2
          mv -f "${MANIFEST_PATH}" "${MANIFEST_PATH}.denied"
          args=("${base_args[@]}" validate "+quit")
          echo "[entrypoint] Running SteamCMD manifest recovery validation for App ID ${STEAM_APP_ID}..."
          rc=0
          run_interruptible env HOME="${steam_home}" "${steamcmd_exec}" "${args[@]}" || rc=$?
          if (( rc == 0 )); then
            return 0
          fi
          echo "[entrypoint] WARNING: SteamCMD manifest recovery exited with status ${rc}." >&2
        fi
      fi
    fi

    if (( attempt < STEAMCMD_RETRIES )); then
      if [[ -n "${runtime_dir}" && -d "${runtime_dir}/package" ]]; then
        echo "[entrypoint] Clearing cached SteamCMD package state (${runtime_dir}/package) before retry..." >&2
        rm -rf "${runtime_dir}/package"
      fi
      run_interruptible sleep 5
    fi
  done
  return "${rc}"
}

# Validate join password early (fail closed before downloading game files if misconfigured)
pw=""
pw_source=""
if [[ -n "${SERVER_PASSWORD_FILE}" ]]; then
  if [[ -r "${SERVER_PASSWORD_FILE}" ]]; then
    pw="$(tr -d '\r\n' < "${SERVER_PASSWORD_FILE}")"
    if [[ -n "${pw}" && "${pw}" != "\${BELLWRIGHT_SERVER_PASSWORD}" ]]; then
      pw_source="file"
    else
      pw=""
    fi
  elif [[ -e "${SERVER_PASSWORD_FILE}" ]]; then
    echo "[entrypoint] WARNING: ${SERVER_PASSWORD_FILE} exists but is not readable by container UID:GID $(id -u):$(id -g) (check host ownership: chown $(id -u):$(id -g) ./secrets/server_password)." >&2
  fi
fi

if [[ -z "${pw}" && -n "${SERVER_PASSWORD}" ]]; then
  env_pw_clean="$(printf '%s' "${SERVER_PASSWORD}" | tr -d '\r\n')"
  if [[ -n "${env_pw_clean}" && "${env_pw_clean}" != "\${BELLWRIGHT_SERVER_PASSWORD}" ]]; then
    pw="${env_pw_clean}"
    pw_source="env"
  fi
  unset env_pw_clean
fi

if [[ "${pw_source}" == "file" ]]; then
  export MIST_SERVER_PASSWORD="${pw}"
  echo "[entrypoint] Loaded server join password from ${SERVER_PASSWORD_FILE}."
elif [[ "${pw_source}" == "env" ]]; then
  log_server_password_env_notice
  export MIST_SERVER_PASSWORD="${pw}"
elif is_true "${SETUP_ONLY}"; then
  echo "[entrypoint] SETUP_ONLY=1: Skipping join password requirement during pre-provisioning."
elif is_true "${REQUIRE_SERVER_PASSWORD}"; then
  unset pw SERVER_PASSWORD
  echo "[entrypoint] ERROR: REQUIRE_SERVER_PASSWORD=1, but neither ${SERVER_PASSWORD_FILE} nor SERVER_PASSWORD is set (or contains an unreplaced placeholder). Populate ./secrets/server_password (mode 0600), set SERVER_PASSWORD, or set REQUIRE_SERVER_PASSWORD=0 explicitly." >&2
  exit 1
else
  echo "[entrypoint] WARNING: Starting WITHOUT a server join password (REQUIRE_SERVER_PASSWORD=0). Do NOT expose WAN NAT port forwards without a password." >&2
fi
unset pw pw_source SERVER_PASSWORD

sav_is_truncated_or_zeroed() {
  local f="$1" sz=0 hdr=""
  [[ -f "${f}" ]] || return 1
  sz="$(stat -c '%s' "${f}" 2>/dev/null || echo 0)"
  if (( sz < 64 )); then
    return 0
  fi
  hdr="$(od -An -tx1 -N4 "${f}" 2>/dev/null | tr -d ' \n' || true)"
  [[ "${hdr}" == "00000000" ]]
}

create_boot_savepoint() {
  (( SAVE_SNAPSHOT_RETENTION > 0 )) || return 0
  if ! grep -q . < <(find "${USER_DIR}/Saved/SaveGames" -maxdepth 1 -type f -name '*.sav*' 2>/dev/null); then
    return 0
  fi
  local primary_sav="${USER_DIR}/Saved/SaveGames/${SAVE_FILE}_auto.sav"
  if sav_is_truncated_or_zeroed "${primary_sav}"; then
    echo "[entrypoint] WARNING: Primary save ${primary_sav} appears truncated or zero-filled; skipping pre-boot savepoint rotation to protect existing healthy archives in ${USER_DIR}/Backups (use 'bellwright-ctl backups' / 'bellwright-ctl restore backup0' to inspect or roll back)." >&2
    return 0
  fi
  local -a paths=("Saved/SaveGames")
  if [[ -d "${USER_DIR}/Saved/Config" ]]; then
    paths+=("Saved/Config")
  fi

  local fp_file="${USER_DIR}/Backups/.last-preboot.sha256"
  local fingerprint="" prev_fingerprint=""
  # Fingerprint only Saved/SaveGames (UE5 writes a fresh CrashReportClient GUID dir under Saved/Config on every boot/crash)
  fingerprint="$(
    cd "${USER_DIR}" || exit 1
    find "Saved/SaveGames" -type f -print0 2>/dev/null \
      | LC_ALL=C sort -z \
      | xargs -0 sha256sum 2>/dev/null \
      | sha256sum \
      | awk '{print $1}'
  )"
  if [[ -r "${fp_file}" ]]; then
    prev_fingerprint="$(tr -d '[:space:]' < "${fp_file}")"
  fi
  if [[ -n "${fingerprint}" && "${fingerprint}" == "${prev_fingerprint}" ]] \
     && grep -q . < <(find "${USER_DIR}/Backups" -maxdepth 1 -type f -name 'savepoint-*.tar.gz' 2>/dev/null); then
    echo "[entrypoint] Save files unchanged since last pre-boot savepoint; skipping duplicate archive."
    return 0
  fi

  local snap_ts snap_out snap_tmp
  snap_ts="$(date -u +%Y%m%dT%H%M%SZ)"
  snap_out="${USER_DIR}/Backups/savepoint-${snap_ts}-preboot.tar.gz"
  snap_tmp="${USER_DIR}/Backups/.savepoint-${snap_ts}-preboot.tar.gz.tmp"
  echo "[entrypoint] Creating pre-boot savepoint ${snap_out}..."
  tar -C "${USER_DIR}" --exclude='Saved/Config/CrashReportClient' -czf "${snap_tmp}" "${paths[@]}"
  gzip -t "${snap_tmp}"
  chmod 0600 "${snap_tmp}"
  mv -f "${snap_tmp}" "${snap_out}"
  if [[ -n "${fingerprint}" ]]; then
    printf '%s\n' "${fingerprint}" > "${fp_file}"
    chmod 0600 "${fp_file}"
  fi

  mapfile -t snaps < <(find "${USER_DIR}/Backups" -maxdepth 1 -type f -name 'savepoint-*.tar.gz' -printf '%T@ %p\n' 2>/dev/null | sort -rn | awk '{print $2}')
  if (( ${#snaps[@]} > SAVE_SNAPSHOT_RETENTION )); then
    for old_snap in "${snaps[@]:SAVE_SNAPSHOT_RETENTION}"; do
      rm -f -- "${old_snap}"
    done
  fi
}

create_boot_savepoint

INSTALL_FREE_MIB="$(free_disk_mib "${INSTALL_DIR}")"
if [[ -f "${SERVER_EXE}" ]]; then
  if is_true "${PULL_UPDATES}"; then
    if (( INSTALL_FREE_MIB > 0 && INSTALL_FREE_MIB < 2048 )); then
      echo "[entrypoint] WARNING: Low free disk space on ${INSTALL_DIR} (${INSTALL_FREE_MIB} MiB free); SteamCMD update may fail." >&2
    fi
    if ! run_steam_update; then
      if [[ -f "${MANIFEST_PATH}" ]] && ! manifest_is_fully_installed; then
        echo "[entrypoint] ERROR: SteamCMD update failed partway through (appmanifest_${STEAM_APP_ID}.acf StateFlags != 4). Refusing to launch a partially updated server against world saves." >&2
        exit 1
      fi
      echo "[entrypoint] WARNING: SteamCMD update failed, but existing installation is intact; continuing with installed build." >&2
    fi
  else
    echo "[entrypoint] Using installed game files (PULL_UPDATES=0)."
  fi
else
  if (( INSTALL_FREE_MIB > 0 && INSTALL_FREE_MIB < 6144 )); then
    echo "[entrypoint] ERROR: Insufficient free disk space on ${INSTALL_DIR} (${INSTALL_FREE_MIB} MiB free; fresh App ID ${STEAM_APP_ID} install requires at least 6144 MiB)." >&2
    exit 1
  elif (( MIN_FREE_DISK_GB > 0 && INSTALL_FREE_MIB > 0 && INSTALL_FREE_MIB < MIN_FREE_DISK_GB * 1024 )); then
    echo "[entrypoint] WARNING: Low free disk space on ${INSTALL_DIR} (${INSTALL_FREE_MIB} MiB free; ${MIN_FREE_DISK_GB} GiB recommended for fresh install)." >&2
  fi
  echo "[entrypoint] Server binary absent in ${INSTALL_DIR}; downloading App ID ${STEAM_APP_ID}..."
  run_steam_update
fi

if [[ ! -f "${SERVER_EXE}" ]]; then
  echo "[entrypoint] ERROR: Server binary missing after SteamCMD setup: ${SERVER_EXE}" >&2
  exit 1
fi
if [[ -f "${MANIFEST_PATH}" ]] && ! manifest_is_fully_installed; then
  echo "[entrypoint] ERROR: Game installation in ${INSTALL_DIR} is incomplete (appmanifest_${STEAM_APP_ID}.acf StateFlags != 4). Enable PULL_UPDATES=1 (or VALIDATE_ON_UPDATE=1) to complete the update." >&2
  exit 1
fi

if is_true "${STRIP_PDB_SYMBOLS}" && [[ -d "${INSTALL_DIR}/Bellwright" ]]; then
  pdb_count=0
  pdb_bytes=0
  while IFS= read -r -d '' pdb_file; do
    fsize="$(stat -c '%s' "${pdb_file}" 2>/dev/null || echo 0)"
    pdb_bytes=$(( pdb_bytes + fsize ))
    pdb_count=$(( pdb_count + 1 ))
    rm -f -- "${pdb_file}"
  done < <(find "${INSTALL_DIR}/Bellwright" -type f -name '*.pdb' -print0 2>/dev/null)
  if (( pdb_count > 0 )); then
    echo "[entrypoint] STRIP_PDB_SYMBOLS=1: Removed ${pdb_count} .pdb debug symbol file(s) ($(( pdb_bytes / 1048576 )) MiB reclaimed)."
  fi
fi

read_json_utf8() {
  local file="$1"
  [[ -r "${file}" ]] || return 1
  local bom=""
  bom="$(od -An -tx1 -N3 "${file}" 2>/dev/null | tr -d ' \n' || true)"
  case "${bom}" in
    fffe*)
      iconv -f UTF-16LE -t UTF-8 "${file}" 2>/dev/null | sed '1s/^\xef\xbb\xbf//'
      ;;
    feff*)
      iconv -f UTF-16BE -t UTF-8 "${file}" 2>/dev/null | sed '1s/^\xef\xbb\xbf//'
      ;;
    efbbbf)
      tail -c +4 "${file}"
      ;;
    *)
      cat "${file}"
      ;;
  esac
}

validate_mod_folder_name() {
  local name="$1"
  [[ -n "${name}" ]] || return 1
  [[ "${name}" != "." && "${name}" != ".." ]] || return 1
  [[ "${name}" != */* && "${name}" != *\\* ]] || return 1
  [[ "${name}" != [[:space:]]* && "${name}" != *[[:space:]] ]] || return 1
  [[ "${name}" != .* && "${name}" != *. ]] || return 1
  if [[ "${name}" =~ [[:cntrl:]\:\*\?\"\<\>\|] ]]; then
    return 1
  fi
  return 0
}

run_workshop_steamcmd() {
  local -a ids=("$@")
  (( ${#ids[@]} > 0 )) || return 0

  local steamcmd_exec="${STEAMCMD_BIN}"
  local steam_home="${HOME}"
  local runtime_dir=""
  if [[ "${STEAMCMD_BIN}" == "/home/steam/steamcmd/steamcmd.sh" ]]; then
    runtime_dir="${INSTALL_DIR}/.steamcmd"
    steam_home="${INSTALL_DIR}/.steam-home"
    mkdir -p "${runtime_dir}" "${steam_home}"
    chmod 0700 "${steam_home}"
    if [[ ! -x "${runtime_dir}/steamcmd.sh" ]]; then
      echo "[entrypoint] Bootstrapping writable SteamCMD runtime at ${runtime_dir}..."
      cp -pR /home/steam/steamcmd/. "${runtime_dir}/"
    fi
    steamcmd_exec="${runtime_dir}/steamcmd.sh"
  fi

  local -a args=(
    "+force_install_dir" "${INSTALL_DIR}"
    "+login" anonymous
  )
  local wid
  for wid in "${ids[@]}"; do
    args+=("+workshop_download_item" "${STEAM_WORKSHOP_APP_ID}" "${wid}")
  done
  args+=("+quit")

  local attempt=1 rc=0
  for (( attempt = 1; attempt <= STEAMCMD_RETRIES; attempt++ )); do
    echo "[entrypoint] Downloading/updating ${#ids[@]} Steam Workshop mod(s) for App ID ${STEAM_WORKSHOP_APP_ID} (attempt ${attempt}/${STEAMCMD_RETRIES})..."
    rc=0
    run_interruptible env HOME="${steam_home}" "${steamcmd_exec}" "${args[@]}" || rc=$?
    local all_present=1
    for wid in "${ids[@]}"; do
      if [[ ! -r "${INSTALL_DIR}/steamapps/workshop/content/${STEAM_WORKSHOP_APP_ID}/${wid}/modinfo.json" ]]; then
        all_present=0
        break
      fi
    done
    if (( rc == 0 && all_present == 1 )); then
      return 0
    fi
    echo "[entrypoint] WARNING: SteamCMD Workshop download attempt ${attempt}/${STEAMCMD_RETRIES} incomplete (rc=${rc}, all_present=${all_present})." >&2
    if (( attempt < STEAMCMD_RETRIES )); then
      run_interruptible sleep 5
    fi
  done
  return 1
}

sync_workshop_mods() {
  local mods_dir="${USER_DIR}/Mods"
  local staging_dir="${USER_DIR}/Mods.staging"
  local config_dir="${USER_DIR}/Saved/Config"
  local load_order_file="${config_dir}/modloadorder.json"
  local forced_file="${config_dir}/forceenabledmods.json"
  local workshop_content_dir="${INSTALL_DIR}/steamapps/workshop/content/${STEAM_WORKSHOP_APP_ID}"

  mkdir -p "${mods_dir}" "${config_dir}"
  rm -rf -- "${staging_dir}"

  # Index currently installed mods under ${USER_DIR}/Mods
  declare -A installed_ws_folder=()
  local existing_dir_count=0
  local mod_path dir_name info_json sid
  for mod_path in "${mods_dir}"/*; do
    [[ -d "${mod_path}" ]] || continue
    existing_dir_count=$(( existing_dir_count + 1 ))
    dir_name="$(basename "${mod_path}")"
    if [[ -r "${mod_path}/modinfo.json" ]] && info_json="$(read_json_utf8 "${mod_path}/modinfo.json")"; then
      sid="$(printf '%s' "${info_json}" | jq -r '(.steamId // 0) | tostring' 2>/dev/null || echo 0)"
      if [[ "${sid}" =~ ^[1-9][0-9]*$ ]]; then
        installed_ws_folder["${sid}"]="${dir_name}"
      fi
    fi
  done

  # Fast no-op path when unmodded and no mods are installed
  if (( ${#WORKSHOP_MOD_IDS[@]} == 0 && existing_dir_count == 0 )); then
    if [[ -f "${forced_file}" ]]; then
      local tmp_f="${forced_file}.tmp"
      printf '{\n\t"forcedEnabledMods": []\n}\n' > "${tmp_f}"
      chmod 0600 "${tmp_f}"
      mv -f "${tmp_f}" "${forced_file}"
    fi
    return 0
  fi

  # Determine which Workshop IDs require SteamCMD download/update
  local -a to_download=()
  local wid
  for wid in "${WORKSHOP_MOD_IDS[@]}"; do
    if is_true "${PULL_UPDATES}"; then
      to_download+=("${wid}")
    elif [[ ! -r "${workshop_content_dir}/${wid}/modinfo.json" && -z "${installed_ws_folder[${wid}]+x}" ]]; then
      to_download+=("${wid}")
    fi
  done

  if (( ${#to_download[@]} > 0 )); then
    if ! run_workshop_steamcmd "${to_download[@]}"; then
      echo "[entrypoint] WARNING: One or more Workshop mod downloads failed; verifying installed fallbacks..." >&2
    fi
  fi

  # Stage each requested Workshop mod atomically into ${USER_DIR}/Mods/<folderName>
  local -a ordered_ws_folders=()
  declare -A active_ws_folders=()

  for wid in "${WORKSHOP_MOD_IDS[@]}"; do
    local src_dir="${workshop_content_dir}/${wid}"
    if [[ -r "${src_dir}/modinfo.json" ]]; then
      local src_json="" folder_name="" mod_title=""
      if ! src_json="$(read_json_utf8 "${src_dir}/modinfo.json")" || ! printf '%s' "${src_json}" | jq -e 'type == "object"' >/dev/null 2>&1; then
        echo "[entrypoint] ERROR: Workshop item ${wid} has an unreadable or invalid modinfo.json." >&2
        exit 1
      fi
      folder_name="$(printf '%s' "${src_json}" | jq -r '.folderName // empty')"
      mod_title="$(printf '%s' "${src_json}" | jq -r '.title // .folderName // "Unknown"')"
      if ! validate_mod_folder_name "${folder_name}"; then
        echo "[entrypoint] ERROR: Workshop item ${wid} has an unusable folderName '${folder_name}' in modinfo.json." >&2
        exit 1
      fi

      local dest_dir="${mods_dir}/${folder_name}"
      if [[ -d "${dest_dir}" && -r "${dest_dir}/modinfo.json" ]]; then
        local dest_json="" dest_sid="0"
        if dest_json="$(read_json_utf8 "${dest_dir}/modinfo.json")"; then
          dest_sid="$(printf '%s' "${dest_json}" | jq -r '(.steamId // 0) | tostring' 2>/dev/null || echo 0)"
        fi
        if [[ "${dest_sid}" != "${wid}" ]]; then
          echo "[entrypoint] ERROR: Mods/${folder_name} already holds another mod (steamId=${dest_sid}, requested=${wid})." >&2
          exit 1
        fi
      fi
      if [[ -n "${active_ws_folders[${folder_name}]+x}" ]]; then
        echo "[entrypoint] ERROR: Duplicate Workshop mod folderName '${folder_name}' requested (steamId=${wid})." >&2
        exit 1
      fi

      rm -rf -- "${staging_dir}"
      mkdir -p "${staging_dir}/new"
      cp -pR "${src_dir}/." "${staging_dir}/new/"
      printf '%s' "${src_json}" \
        | jq --argjson sid "${wid}" '. + {steamId: $sid, active: true}' \
        > "${staging_dir}/new/modinfo.json"
      chmod 0644 "${staging_dir}/new/modinfo.json"

      if [[ -d "${dest_dir}" ]]; then
        mv "${dest_dir}" "${staging_dir}/old"
      fi
      if ! mv "${staging_dir}/new" "${dest_dir}"; then
        if [[ -d "${staging_dir}/old" ]]; then
          mv "${staging_dir}/old" "${dest_dir}" || true
        fi
        rm -rf -- "${staging_dir}"
        echo "[entrypoint] ERROR: Failed to swap staged Workshop mod '${folder_name}' (${wid}) into ${dest_dir}." >&2
        exit 1
      fi
      rm -rf -- "${staging_dir}"

      ordered_ws_folders+=("${folder_name}")
      active_ws_folders["${folder_name}"]="${wid}"
      echo "[entrypoint] Staged Workshop mod '${mod_title}' (steamId=${wid}, folder=${folder_name})."
    elif [[ -n "${installed_ws_folder[${wid}]+x}" ]]; then
      local fallback_folder="${installed_ws_folder[${wid}]}"
      echo "[entrypoint] WARNING: Using existing installed copy of Workshop mod ${wid} (Mods/${fallback_folder}) after SteamCMD failure." >&2
      ordered_ws_folders+=("${fallback_folder}")
      active_ws_folders["${fallback_folder}"]="${wid}"
    else
      echo "[entrypoint] ERROR: Workshop mod ${wid} could not be downloaded and has no installed copy in ${mods_dir}. Refusing to boot without requested mod." >&2
      exit 1
    fi
  done

  # Prune deactivated Workshop mods while strictly preserving user-copied Local Modkit folders
  local -a local_folders=()
  for mod_path in "${mods_dir}"/*; do
    [[ -d "${mod_path}" ]] || continue
    dir_name="$(basename "${mod_path}")"
    if [[ -n "${active_ws_folders[${dir_name}]+x}" ]]; then
      continue
    fi
    if [[ -r "${mod_path}/modinfo.json" ]] && info_json="$(read_json_utf8 "${mod_path}/modinfo.json")"; then
      sid="$(printf '%s' "${info_json}" | jq -r '(.steamId // 0) | tostring' 2>/dev/null || echo 0)"
      if [[ "${sid}" =~ ^[1-9][0-9]*$ ]]; then
        echo "[entrypoint] Removing deactivated Workshop mod 'Mods/${dir_name}' (steamId=${sid})..."
        rm -rf -- "${mod_path}"
        continue
      fi
      local_folders+=("${dir_name}")
    fi
  done

  # Build Saved/Config/modloadorder.json: WORKSHOP_MODS first (declared order), then Local mods (preserving prior order)
  # Exact UE5 MistModManager schema: { "modLoadOrder": [ { "name": "<folderName>", "steamId": <int> }, ... ] }
  local -a final_order=("${ordered_ws_folders[@]}")
  declare -A in_final_order=()
  local f
  for f in "${final_order[@]}"; do
    in_final_order["${f}"]=1
  done

  declare -A local_set=()
  for f in "${local_folders[@]}"; do
    local_set["${f}"]=1
  done

  local prev_order_json=""
  if [[ -r "${load_order_file}" ]] && prev_order_json="$(read_json_utf8 "${load_order_file}")"; then
    while IFS= read -r prev_folder; do
      [[ -n "${prev_folder}" ]] || continue
      if [[ -n "${local_set[${prev_folder}]+x}" && -z "${in_final_order[${prev_folder}]+x}" ]]; then
        final_order+=("${prev_folder}")
        in_final_order["${prev_folder}"]=1
      fi
    done < <(printf '%s' "${prev_order_json}" | jq -r '(.modLoadOrder // [])[] | if type == "object" then (.name // empty) else tostring end' 2>/dev/null || true)
  fi

  if (( ${#local_folders[@]} > 0 )); then
    while IFS= read -r lf; do
      [[ -n "${lf}" ]] || continue
      if [[ -z "${in_final_order[${lf}]+x}" ]]; then
        final_order+=("${lf}")
        in_final_order["${lf}"]=1
      fi
    done < <(printf '%s\n' "${local_folders[@]}" | LC_ALL=C sort)
  fi

  local order_entries='[]'
  for f in "${final_order[@]}"; do
    local entry_sid="${active_ws_folders[${f}]:-0}"
    order_entries="$(jq -nc --argjson arr "${order_entries}" --arg name "${f}" --argjson sid "${entry_sid}" '$arr + [{name: $name, steamId: $sid}]')"
  done
  local order_json=""
  order_json="$(jq -n --argjson items "${order_entries}" '{modLoadOrder: $items}')"
  local tmp_order="${load_order_file}.tmp"
  printf '%s\n' "${order_json}" > "${tmp_order}"
  chmod 0600 "${tmp_order}"
  mv -f "${tmp_order}" "${load_order_file}"

  # Prune stale Workshop entries from Saved/Config/forceenabledmods.json if present
  local forced_json=""
  if [[ -r "${forced_file}" ]] && forced_json="$(read_json_utf8 "${forced_file}")"; then
    local active_ids_json="[]"
    if (( ${#WORKSHOP_MOD_IDS[@]} > 0 )); then
      active_ids_json="$(printf '%s\n' "${WORKSHOP_MOD_IDS[@]}" | jq -R 'tonumber' | jq -s '.')"
    fi
    local pruned_forced=""
    if pruned_forced="$(printf '%s' "${forced_json}" | jq --argjson keep "${active_ids_json}" '{forcedEnabledMods: [(.forcedEnabledMods // [])[] | select((.steamId // 0) as $id | ($keep | index($id)) != null)]}' 2>/dev/null)"; then
      local tmp_forced="${forced_file}.tmp"
      printf '%s\n' "${pruned_forced}" > "${tmp_forced}"
      chmod 0600 "${tmp_forced}"
      mv -f "${tmp_forced}" "${forced_file}"
    fi
  fi

  echo "[entrypoint] Reconciled mod load order (${#ordered_ws_folders[@]} Workshop, ${#local_folders[@]} Local) -> ${load_order_file}."
}

sync_workshop_mods

if [[ ! -f "${WINEPREFIX}/system.reg" ]]; then
  echo "[entrypoint] Initializing Wine prefix at ${WINEPREFIX}..."
  run_interruptible wineboot --init
  wineserver -w 2>/dev/null || true
fi

if ! grep -q '"ShowCrashDialog"=dword:00000000' "${WINEPREFIX}/user.reg" 2>/dev/null; then
  echo "[entrypoint] Disabling Wine crash dialog (HKCU\\Software\\Wine\\WineDbg ShowCrashDialog=0)..."
  run_interruptible wine reg add 'HKCU\Software\Wine\WineDbg' /v ShowCrashDialog /t REG_DWORD /d 0 /f >/dev/null
  wineserver -w 2>/dev/null || true
fi

if is_true "${SETUP_ONLY}"; then
  wineserver -w 2>/dev/null || true
  echo "[entrypoint] SETUP_ONLY=1: Game files (buildid $(manifest_get_field buildid)), Workshop mods (${#WORKSHOP_MOD_IDS[@]}), and Wine prefix initialized. Exiting 0."
  exit 0
fi

if [[ -n "${ACTIVE_WEBHOOK_URL}" ]]; then
  printf '%s' "${ACTIVE_WEBHOOK_URL}" > /tmp/bellwright_webhook_url
  chmod 0600 /tmp/bellwright_webhook_url
fi
export WEBHOOK_EVENTS SERVER_NAME

if [[ -z "${MIST_ADMIN_SECRET:-}" ]]; then
  MIST_ADMIN_SECRET="$(openssl rand -hex 32)"
fi
if ! [[ "${MIST_ADMIN_SECRET}" =~ ^[A-Za-z0-9_-]{32,128}$ ]]; then
  echo "[entrypoint] ERROR: MIST_ADMIN_SECRET must be 32-128 chars matching [A-Za-z0-9_-]." >&2
  exit 1
fi
printf '%s' "${MIST_ADMIN_SECRET}" > /tmp/mist_admin_secret
chmod 0600 /tmp/mist_admin_secret
echo "[entrypoint] Mist admin socket configured on 127.0.0.1:${MIST_ADMIN_PORT} (secret stored in /tmp/mist_admin_secret, not logged)."

export MIST_ADMIN_SECRET MIST_ADMIN_PORT

prune_logs() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  (( LOG_RETENTION_COUNT > 0 )) || return 0
  mapfile -t log_files < <(find "${dir}" -maxdepth 1 -type f -name 'Bellwright-*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn | awk '{print $2}')
  if (( ${#log_files[@]} > LOG_RETENTION_COUNT )); then
    for old_log in "${log_files[@]:LOG_RETENTION_COUNT}"; do
      rm -f -- "${old_log}"
    done
  fi
  mapfile -t dump_files < <(find "${dir}" -maxdepth 1 -type f -name 'SaveDump*.csv' -printf '%T@ %p\n' 2>/dev/null | sort -rn | awk '{print $2}')
  if (( ${#dump_files[@]} > LOG_RETENTION_COUNT )); then
    for old_dump in "${dump_files[@]:LOG_RETENTION_COUNT}"; do
      rm -f -- "${old_dump}"
    done
  fi
}

prune_crash_dirs() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  (( LOG_RETENTION_COUNT > 0 )) || return 0
  mapfile -t crash_dirs < <(find "${dir}" -mindepth 1 -maxdepth 1 -type d -name 'UECC-Windows-*' -printf '%T@ %p\n' 2>/dev/null | sort -rn | awk '{print $2}')
  if (( ${#crash_dirs[@]} > LOG_RETENTION_COUNT )); then
    for old_dir in "${crash_dirs[@]:LOG_RETENTION_COUNT}"; do
      rm -rf -- "${old_dir}"
    done
  fi
}

prune_logs "${USER_DIR}/Saved/Logs"
prune_logs "${INSTALL_DIR}/Bellwright/Saved/Logs"
prune_crash_dirs "${USER_DIR}/Saved/Config/CrashReportClient"

win_path() { printf 'Z:%s' "${1//\//\\}"; }
USERDIR_WIN="$(win_path "${USER_DIR}")"
MODSDIR_WIN="$(win_path "${USER_DIR}/Mods")"

EXTRA_PLATFORM_ARGS=()
if [[ "${PLATFORM_MODE,,}" == "steam" ]]; then
  EXTRA_PLATFORM_ARGS=(
    -SteamServer=1
    -SteamGSGameDir=
    -SteamGSProductName=Bellwright
    -SteamGSGameDesc=Bellwright
  )
fi

EXTRA_LOG_ARGS=()
if [[ -n "${UE_LOG_CMDS}" ]]; then
  EXTRA_LOG_ARGS+=(-LogCmds="${UE_LOG_CMDS}")
  while IFS= read -r raw_log_cmd; do
    log_entry="${raw_log_cmd//$'\r'/}"
    log_entry="${log_entry#"${log_entry%%[![:space:]]*}"}"
    log_entry="${log_entry%"${log_entry##*[![:space:]]}"}"
    [[ -n "${log_entry}" ]] || continue
    if [[ "${log_entry}" =~ ^([A-Za-z0-9_]+)[[:space:]]+([A-Za-z]+)$ ]]; then
      EXTRA_LOG_ARGS+=("-ini:Engine:[Core.Log]:${BASH_REMATCH[1]}=${BASH_REMATCH[2]}")
    fi
  done < <(printf '%s\n' "${UE_LOG_CMDS}" | tr ',;' '\n')
fi

EXTRA_PERF_ARGS=()
if is_true "${UE_PERF_THREADS}"; then
  EXTRA_PERF_ARGS+=(
    -useperfthreads
    -NoAsyncLoadingThread
    -UseMultithreadForDS
  )
fi
if [[ -n "${UE_WORKER_THREADS}" ]]; then
  EXTRA_PERF_ARGS+=(-NumberOfWorkerThreadsServer="${UE_WORKER_THREADS}")
fi

EXTRA_SIM_ARGS=()
if ! is_true "${PAUSE_WHEN_EMPTY}"; then
  if [[ " ${EXTRA_CUSTOM_ARGS[*]} " != *" -NoPauseWhenEmpty "* ]]; then
    EXTRA_SIM_ARGS+=(-NoPauseWhenEmpty)
  fi
fi

cd "${INSTALL_DIR}/Bellwright/Binaries/Win64" || exit 1
TS="$(date -u +%Y.%m.%d-%H.%M.%S)"
echo "[entrypoint] Starting BellwrightServer-Win64-Shipping.exe (headless Wine, PLATFORM_MODE=${PLATFORM_MODE}, sync=${WINE_SYNC_MODE}, PAUSE_WHEN_EMPTY=${PAUSE_WHEN_EMPTY}, UE_PERF_THREADS=${UE_PERF_THREADS})..."
send_webhook "start" "Bellwright Server Starting" "Launching ${SERVER_NAME} (buildid $(manifest_get_field buildid), mode=${PLATFORM_MODE}, mods=${#WORKSHOP_MOD_IDS[@]})." "info"
WINE_ARGS=(
  "./BellwrightServer-Win64-Shipping.exe"
  "Karvenia_08?listen?MaxSessionPlayers=${MAX_PLAYERS}"
  -PlatformMode="${PLATFORM_MODE}"
  "${EXTRA_PLATFORM_ARGS[@]}"
  "${EXTRA_NET_ARGS[@]}"
  -ServerName="${SERVER_NAME}"
  -SaveFile="${SAVE_FILE}"
  -UserDir="${USERDIR_WIN}"
  -ModsDir="${MODSDIR_WIN}"
  -Port="${GAME_PORT}"
  -QueryPort="${QUERY_PORT}"
  -PingPort="${PING_PORT}"
  -ServerFpsCap="${FPS_CAP}"
  "${EXTRA_SIM_ARGS[@]}"
  -nullrhi
  -unattended
  "${EXTRA_PERF_ARGS[@]}"
  "${EXTRA_LOG_ARGS[@]}"
  "${EXTRA_INI_ARGS[@]}"
  "${EXTRA_CUSTOM_ARGS[@]}"
  -LOG="Bellwright-${TS}.log"
)
if is_true "${SUPPRESS_STEAMSOCKETS_ADAPTER_SPAM}"; then
  wine "${WINE_ARGS[@]}" > >(grep --line-buffered -vF 'GetAdaptersAddresses failed - Invalid data.') 2>&1 &
else
  wine "${WINE_ARGS[@]}" &
fi
SERVER_PID=$!

post_boot_ready_worker() {
  local srv_pid="$1"
  shift
  local -a desired=("$@")
  local ready=0
  for _ in $(seq 1 90); do
    kill -0 "${srv_pid}" 2>/dev/null || return 0
    if /usr/local/bin/healthcheck.sh >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 2
  done
  if (( ready == 0 )); then
    if (( ${#desired[@]} > 0 )); then
      echo "[entrypoint] WARNING: Timed out waiting for world_ready before applying declarative GAME_SETTINGS." >&2
    fi
    return 0
  fi

  if (( ${#desired[@]} > 0 )); then
    local live_json=""
    if ! live_json="$(/usr/local/bin/bellwright-ctl settings --json 2>/dev/null)"; then
      echo "[entrypoint] WARNING: Failed to read live settings for GAME_SETTINGS reconciliation." >&2
    else
      local -a to_apply=()
      local pair k v cur_val
      for pair in "${desired[@]}"; do
        k="${pair%%=*}"
        v="${pair#*=}"
        cur_val="$(printf '%s' "${live_json}" | jq -r --arg k "${k}" '(.[] | select(.name == $k) | .value | tostring) // "__MISSING__"' 2>/dev/null || echo "__MISSING__")"
        if [[ "${cur_val}" != "${v}" ]]; then
          to_apply+=("${pair}")
        fi
      done

      if (( ${#to_apply[@]} == 0 )); then
        echo "[entrypoint] Declarative GAME_SETTINGS (${#desired[@]} key(s)) already match world save; no update needed."
      elif /usr/local/bin/bellwright-ctl set "${to_apply[@]}" >/dev/null; then
        echo "[entrypoint] Applied declarative GAME_SETTINGS: ${to_apply[*]}"
      else
        echo "[entrypoint] WARNING: Failed to apply one or more declarative GAME_SETTINGS (${to_apply[*]})." >&2
      fi
    fi
  fi

  send_webhook "ready" "Bellwright Server Online" "${SERVER_NAME} is ready for players (save=${SAVE_FILE}, max_players=${MAX_PLAYERS}, buildid=$(manifest_get_field buildid))." "success"
}

auto_update_worker() {
  local srv_pid="$1"
  local slp_pid=""
  trap '[[ -n "${slp_pid}" ]] && kill "${slp_pid}" 2>/dev/null || true; exit 0' TERM INT
  local interval_sec=$(( AUTO_UPDATE_INTERVAL_MINUTES * 60 ))
  for _ in $(seq 1 90); do
    kill -0 "${srv_pid}" 2>/dev/null || return 0
    if /usr/local/bin/healthcheck.sh >/dev/null 2>&1; then
      break
    fi
    sleep 2 &
    slp_pid=$!
    wait "${slp_pid}" || return 0
    slp_pid=""
  done
  while kill -0 "${srv_pid}" 2>/dev/null; do
    sleep "${interval_sec}" &
    slp_pid=$!
    wait "${slp_pid}" || return 0
    slp_pid=""
    kill -0 "${srv_pid}" 2>/dev/null || return 0
    local -a upd_args=(update --warn "${AUTO_UPDATE_WARN_SECONDS}")
    if is_true "${AUTO_UPDATE_IF_EMPTY}"; then
      upd_args+=(--if-empty)
    fi
    /usr/local/bin/bellwright-ctl "${upd_args[@]}" || echo "[entrypoint] WARNING: Scheduled auto-update check returned non-zero status." >&2
  done
}

if (( ${#DECLARATIVE_SETTINGS[@]} > 0 )) || [[ -n "${ACTIVE_WEBHOOK_URL}" ]]; then
  post_boot_ready_worker "${SERVER_PID}" "${DECLARATIVE_SETTINGS[@]}" &
  SETTINGS_SYNC_PID=$!
fi

if (( AUTO_UPDATE_INTERVAL_MINUTES > 0 )); then
  if ! is_true "${PULL_UPDATES}"; then
    echo "[entrypoint] WARNING: AUTO_UPDATE_INTERVAL_MINUTES=${AUTO_UPDATE_INTERVAL_MINUTES} ignored because PULL_UPDATES=${PULL_UPDATES}." >&2
  else
    echo "[entrypoint] Scheduled in-container auto-update loop enabled (every ${AUTO_UPDATE_INTERVAL_MINUTES}m, if_empty=${AUTO_UPDATE_IF_EMPTY}, warn=${AUTO_UPDATE_WARN_SECONDS}s)."
    auto_update_worker "${SERVER_PID}" &
    AUTO_UPDATE_PID=$!
  fi
fi

EXIT_CODE=0
wait "${SERVER_PID}" || EXIT_CODE=$?
if [[ -n "${SETTINGS_SYNC_PID}" ]]; then
  kill -TERM "${SETTINGS_SYNC_PID}" 2>/dev/null || true
  wait "${SETTINGS_SYNC_PID}" 2>/dev/null || true
  SETTINGS_SYNC_PID=""
fi
if [[ -n "${AUTO_UPDATE_PID}" ]]; then
  kill -TERM "${AUTO_UPDATE_PID}" 2>/dev/null || true
  wait "${AUTO_UPDATE_PID}" 2>/dev/null || true
  AUTO_UPDATE_PID=""
fi
wineserver -w 2>/dev/null || true
rm -f /tmp/mist_admin_secret /tmp/mist_admin.lock /tmp/bellwright_webhook_url
if (( EXIT_CODE == 0 )); then
  send_webhook "stop" "Bellwright Server Stopped" "${SERVER_NAME} exited cleanly (code 0)." "info"
else
  send_webhook "crash" "Bellwright Server Exited Unexpectedly" "${SERVER_NAME} exited with status ${EXIT_CODE}." "error"
fi
exit "${EXIT_CODE}"
