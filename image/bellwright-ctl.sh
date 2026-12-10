#!/usr/bin/env bash
# Self-contained administration and save-point rollback CLI for Bellwright Dedicated Server.
# Runs inside the container over loopback 127.0.0.1:${MIST_ADMIN_PORT} (zero external deps).
set -Eeuo pipefail
export LC_ALL=C
umask 077

PORT="${MIST_ADMIN_PORT:-27900}"
SECRET_FILE="/tmp/mist_admin_secret"
LOCK_FILE="/tmp/mist_admin.lock"
WEBHOOK_URL_RUNTIME_FILE="/tmp/bellwright_webhook_url"
USER_DIR="${USER_DIR:-/data/servers/default}"
INSTALL_DIR="${INSTALL_DIR:-/opt/bellwright}"
STEAM_APP_ID="${STEAM_APP_ID:-4664430}"
STEAM_WORKSHOP_APP_ID="${STEAM_WORKSHOP_APP_ID:-1812450}"
MANIFEST_PATH="${INSTALL_DIR}/steamapps/appmanifest_${STEAM_APP_ID}.acf"
WORKSHOP_ACF_PATH="${INSTALL_DIR}/steamapps/workshop/appworkshop_${STEAM_WORKSHOP_APP_ID}.acf"
BELLWRIGHT_UPDATE_API_URL="${BELLWRIGHT_UPDATE_API_URL:-https://api.steamcmd.net/v1/info/${STEAM_APP_ID}}"
BELLWRIGHT_WORKSHOP_API_URL="${BELLWRIGHT_WORKSHOP_API_URL:-https://api.steampowered.com/ISteamRemoteStorage/GetPublishedFileDetails/v1/}"
SAVE_FILE="${SAVE_FILE:-World}"
SAVE_DIR="${USER_DIR}/Saved/SaveGames"
BACKUP_DIR="${USER_DIR}/Backups"
MODS_DIR="${USER_DIR}/Mods"
MOD_LOAD_ORDER_FILE="${USER_DIR}/Saved/Config/modloadorder.json"
FORCE_ENABLED_MODS_FILE="${USER_DIR}/Saved/Config/forceenabledmods.json"

usage() {
  cat <<'EOF'
Usage: bellwright-ctl <command> [args...]

Live server commands (run via: docker exec bellwright-server bellwright-ctl ...):
  status                        Show live server status (players, tick ms, memory, uptime)
  save                          Trigger an immediate live world save (saveworld)
  broadcast <message...>        Display an on-screen message to all connected players
  countdown <sec> [reason...]   Warn players, save world, and exit cleanly (auto-restarts & updates)
  cancel-countdown              Cancel an active shutdown countdown
  settings [--json]             List all live gameplay settings (or raw JSON with --json)
  set <k=v> [<k=v> ...]         Update gameplay setting(s) live and save the world
  rename <new_name...>          Rename the live server browser listing
  cheats [status|on|off]        Query or toggle mist.Cheats.AllowOnDedicatedServer live
  exec <command...>             Run a UE5 admin exec command
  raw <mist_cmd> [json_args]    Send a raw Mist JSON RPC command (optional JSON object args)
  snapshot [label]              Flush live save (if running) and archive a savepoint in Backups/
  update-check [--json]         Check Steam for a newer buildid on the active branch
  update [--if-empty] [--warn <sec>]
                                If a newer Steam build or Workshop mod update exists,
                                trigger graceful countdown & auto-update
  reboot [--if-empty] [--warn <sec>]
                                Player-aware graceful maintenance restart (flushes save & exits 0)
  metrics                       Emit Prometheus/OpenMetrics server gauges (works online or offline)
  mods [list|check] [--json]    List installed Workshop/Local mods & load order, or check
                                Steam Workshop (App ID 1812450) for mod updates

Save-point & rollback commands:
  backups                       List built-in rolling saves and savepoint-*.tar.gz archives
  restore [target] [--with-config]
                                Restore a savepoint archive or rolling slot (e.g. backup0).
                                Omit <target> on an interactive TTY for a numbered picker.
                                Server MUST be stopped first:
                                  docker compose stop
                                  docker compose run --rm --no-deps --entrypoint bellwright-ctl bellwright restore <target>
                                  docker compose up -d
EOF
}

server_is_running() {
  if pgrep -f "BellwrightServer-Win64-Shipping.exe" >/dev/null 2>&1; then
    return 0
  fi
  if (
    exec 4>"${LOCK_FILE}" 2>/dev/null || exit 1
    flock -w 5 4 || exit 1
    exec 9<>"/dev/tcp/127.0.0.1/${PORT}" 2>/dev/null
  ); then
    return 0
  fi
  return 1
}

mist_rpc() {
  local cmd="$1"
  local args_json="${2:-null}"

  [[ -r "${SECRET_FILE}" ]] || { echo "ERROR: ${SECRET_FILE} not readable (is bellwright-server running?)" >&2; exit 1; }
  local secret
  secret="$(tr -d '\r\n' < "${SECRET_FILE}")"
  [[ -n "${secret}" ]] || { echo "ERROR: Empty admin secret in ${SECRET_FILE}" >&2; exit 1; }

  { exec 4>"${LOCK_FILE}"; } 2>/dev/null || { echo "ERROR: Cannot open Mist admin lock file ${LOCK_FILE}" >&2; exit 1; }
  trap 'exec 3>&- 3<&- 4>&- 2>/dev/null || true' RETURN
  flock -w 25 4 || { echo "ERROR: Timed out waiting for Mist admin lock (${LOCK_FILE})" >&2; exit 1; }

  { exec 3<>"/dev/tcp/127.0.0.1/${PORT}"; } 2>/dev/null || { echo "ERROR: Cannot connect to Mist admin socket on 127.0.0.1:${PORT}" >&2; exit 1; }

  local auth_req auth_resp req resp
  auth_req="$(jq -nc --arg s "${secret}" '{secret: $s}')"
  printf '%s\n' "${auth_req}" >&3
  IFS= read -r -t 5 -u 3 auth_resp || { echo "ERROR: Timed out waiting for Mist admin handshake" >&2; exit 1; }
  if ! printf '%s' "${auth_resp}" | jq -e '.hello == true' >/dev/null 2>&1; then
    echo "ERROR: Mist admin handshake failed: ${auth_resp}" >&2
    exit 1
  fi

  req="$(jq -nc --arg cmd "${cmd}" --argjson args "${args_json}" 'if $args == null then {id: 1, cmd: $cmd} else {id: 1, cmd: $cmd, args: $args} end')"
  printf '%s\n' "${req}" >&3
  resp=""
  local deadline=$(( SECONDS + 20 )) rem line
  while (( SECONDS < deadline )); do
    rem=$(( deadline - SECONDS ))
    (( rem >= 1 )) || rem=1
    IFS= read -r -t "${rem}" -u 3 line || break
    if printf '%s' "${line}" | jq -e '.id == 1' >/dev/null 2>&1; then
      resp="${line}"
      break
    fi
  done
  [[ -n "${resp}" ]] || { echo "ERROR: Timed out waiting for Mist admin response to '${cmd}'" >&2; exit 1; }

  if ! printf '%s' "${resp}" | jq -e '.ok == true' >/dev/null 2>&1; then
    echo "ERROR: Mist command '${cmd}' failed: ${resp}" >&2
    exit 1
  fi
  printf '%s\n' "${resp}"
}

manifest_get_field() {
  local field="$1"
  [[ -f "${MANIFEST_PATH}" ]] || return 0
  awk -v k="\"${field}\"" '$1 == k { gsub(/^"|"$/, "", $2); print $2; exit }' "${MANIFEST_PATH}" 2>/dev/null || true
}

ctl_send_webhook() {
  local event="$1"
  local title="$2"
  local msg="$3"
  local level="${4:-info}"
  [[ -r "${WEBHOOK_URL_RUNTIME_FILE}" ]] || return 0
  local url events
  url="$(tr -d '\r\n' < "${WEBHOOK_URL_RUNTIME_FILE}")"
  [[ -n "${url}" ]] || return 0
  events="${WEBHOOK_EVENTS:-start,ready,update,stop,crash}"
  [[ "${events,,}" != "none" ]] || return 0
  if [[ "${events,,}" != "all" ]]; then
    local matched=0 ev_tok
    while IFS= read -r ev_tok; do
      ev_tok="${ev_tok#"${ev_tok%%[![:space:]]*}"}"
      ev_tok="${ev_tok%"${ev_tok##*[![:space:]]}"}"
      if [[ "${ev_tok,,}" == "${event,,}" ]]; then
        matched=1
        break
      fi
    done < <(printf '%s\n' "${events}" | tr ',;' '\n')
    (( matched == 1 )) || return 0
  fi

  local color=3447003
  case "${level}" in
    success) color=3066993 ;;
    warn)    color=15105570 ;;
    error)   color=15158332 ;;
  esac

  local srv_name="${SERVER_NAME:-Bellwright Dedicated Server}"
  local iso_ts payload
  iso_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  case "${url}" in
    *discord.com/api/webhooks/*|*discordapp.com/api/webhooks/*)
      payload="$(jq -nc --arg t "${title}" --arg d "${msg}" --arg s "${srv_name}" --arg ts "${iso_ts}" --argjson c "${color}" \
        '{embeds: [{title: $t, description: $d, color: $c, footer: {text: $s}, timestamp: $ts}]}')"
      ;;
    *hooks.slack.com/*)
      payload="$(jq -nc --arg txt "*[${srv_name}] ${title}*"$'\n'"${msg}" '{text: $txt}')"
      ;;
    *)
      payload="$(jq -nc --arg ev "${event}" --arg lvl "${level}" --arg s "${srv_name}" --arg t "${title}" --arg d "${msg}" --arg ts "${iso_ts}" \
        '{event: $ev, level: $lvl, server_name: $s, title: $t, message: $d, timestamp: $ts}')"
      ;;
  esac

  curl -fsSL --connect-timeout 5 --max-time 10 \
    -H 'Content-Type: application/json' \
    -X POST \
    -d "${payload}" \
    "${url}" >/dev/null 2>&1 \
    || echo "[bellwright-ctl] WARNING: Failed to deliver '${event}' webhook notification (endpoint redacted)." >&2
}

resolve_active_branch() {
  if [[ -n "${STEAM_BRANCH:-}" ]]; then
    printf '%s\n' "${STEAM_BRANCH}"
    return 0
  fi
  local betakey=""
  betakey="$(manifest_get_field betakey)"
  if [[ -n "${betakey}" ]]; then
    printf '%s\n' "${betakey}"
    return 0
  fi
  printf 'public\n'
}

query_remote_buildid() {
  local branch="$1"
  local remote_id=""

  if command -v curl >/dev/null 2>&1 && [[ -n "${BELLWRIGHT_UPDATE_API_URL}" ]]; then
    local api_json=""
    if api_json="$(curl -fsSL --connect-timeout 5 --max-time 15 "${BELLWRIGHT_UPDATE_API_URL}" 2>/dev/null)"; then
      remote_id="$(printf '%s' "${api_json}" | jq -r --arg app "${STEAM_APP_ID}" --arg br "${branch}" '.data[$app].depots.branches[$br].buildid // empty' 2>/dev/null || true)"
      if [[ "${remote_id}" =~ ^[0-9]+$ ]]; then
        printf '%s|api.steamcmd.net\n' "${remote_id}"
        return 0
      fi
    fi
  fi

  local steamcmd_exec=""
  local steam_home="${INSTALL_DIR}/.steam-home"
  if [[ -x "${INSTALL_DIR}/.steamcmd/steamcmd.sh" ]]; then
    steamcmd_exec="${INSTALL_DIR}/.steamcmd/steamcmd.sh"
  elif [[ -x "/home/steam/steamcmd/steamcmd.sh" && -w "/home/steam/steamcmd" ]]; then
    steamcmd_exec="/home/steam/steamcmd/steamcmd.sh"
  fi
  [[ -n "${steamcmd_exec}" ]] || return 1

  mkdir -p "${steam_home}"
  local raw_vdf=""
  raw_vdf="$(env HOME="${steam_home}" "${steamcmd_exec}" +login anonymous +app_info_update 1 +app_info_print "${STEAM_APP_ID}" +quit 2>/dev/null || true)"
  remote_id="$(
    printf '%s\n' "${raw_vdf}" | awk -v target_br="${branch}" '
      $0 ~ /^[[:space:]]*"branches"[[:space:]]*$/ { in_branches = 1; branch_depth = 0; next }
      in_branches {
        if ($0 ~ /\{/) { branch_depth++ }
        if (branch_depth == 1 && $0 ~ /^[[:space:]]*"[^"]+"[[:space:]]*$/) {
          cur_br = $0
          gsub(/^[[:space:]]*"|"[[:space:]]*$/, "", cur_br)
        }
        if (branch_depth == 2 && cur_br == target_br && $1 == "\"buildid\"") {
          val = $2
          gsub(/^"|"$/, "", val)
          print val
          exit
        }
        if ($0 ~ /\}/) {
          branch_depth--
          if (branch_depth <= 0) { in_branches = 0 }
        }
      }
    '
  )"
  if [[ "${remote_id}" =~ ^[0-9]+$ ]]; then
    printf '%s|steamcmd\n' "${remote_id}"
    return 0
  fi
  return 1
}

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

workshop_installed_timeupdated() {
  local target_id="$1"
  [[ -r "${WORKSHOP_ACF_PATH}" ]] || { echo 0; return 0; }
  local val=""
  val="$(
    awk -v tid="\"${target_id}\"" '
      $0 ~ /^[[:space:]]*"WorkshopItemsInstalled"[[:space:]]*$/ { in_sec = 1; depth = 0; next }
      in_sec {
        if ($0 ~ /\{/) { depth++ }
        if (depth == 1 && $1 == tid) { in_item = 1; next }
        if (in_item && depth == 2 && $1 == "\"timeupdated\"") {
          v = $2
          gsub(/^"|"$/, "", v)
          print v
          exit
        }
        if ($0 ~ /\}/) {
          if (depth == 2 && in_item) { in_item = 0 }
          depth--
          if (depth <= 0) { in_sec = 0 }
        }
      }
    ' "${WORKSHOP_ACF_PATH}" 2>/dev/null || true
  )"
  if [[ "${val}" =~ ^[0-9]+$ ]]; then
    echo "${val}"
  else
    echo 0
  fi
}

collect_installed_mods_json() {
  local load_order_json='[]'
  local raw_lo="" raw_fe=""
  if [[ -r "${MOD_LOAD_ORDER_FILE}" ]] && raw_lo="$(read_json_utf8 "${MOD_LOAD_ORDER_FILE}")"; then
    load_order_json="$(printf '%s' "${raw_lo}" | jq -c '[(.modLoadOrder // [])[] | if type == "object" then (.name // empty) else tostring end]' 2>/dev/null || echo '[]')"
  fi
  local forced_ids_json='[]'
  if [[ -r "${FORCE_ENABLED_MODS_FILE}" ]] && raw_fe="$(read_json_utf8 "${FORCE_ENABLED_MODS_FILE}")"; then
    forced_ids_json="$(printf '%s' "${raw_fe}" | jq -c '[(.forcedEnabledMods // [])[] | (.steamId // 0)]' 2>/dev/null || echo '[]')"
  fi

  local entries='[]'
  if [[ -d "${MODS_DIR}" ]]; then
    local mod_dir dir_name info_json sid title active game_ver mod_ver pak_count time_upd src_type
    for mod_dir in "${MODS_DIR}"/*; do
      [[ -d "${mod_dir}" ]] || continue
      dir_name="$(basename "${mod_dir}")"
      [[ -r "${mod_dir}/modinfo.json" ]] || continue
      info_json="$(read_json_utf8 "${mod_dir}/modinfo.json" 2>/dev/null || true)"
      [[ -n "${info_json}" ]] || continue
      printf '%s' "${info_json}" | jq -e 'type == "object"' >/dev/null 2>&1 || continue

      sid="$(printf '%s' "${info_json}" | jq -r '(.steamId // 0) | tostring')"
      title="$(printf '%s' "${info_json}" | jq -r '.title // .folderName // ""')"
      active="$(printf '%s' "${info_json}" | jq -r 'if .active == false then "false" else "true" end')"
      game_ver="$(printf '%s' "${info_json}" | jq -r '(.gameVersion // 0) | tostring')"
      mod_ver="$(printf '%s' "${info_json}" | jq -r 'if (.version | type) == "object" then "\(.version.Main // 0).\(.version.Major // 0).\(.version.Minor // 0).\(.version.Micro // 0)" else "" end')"
      pak_count="$(find "${mod_dir}" -maxdepth 2 -type f -name '*.pak' 2>/dev/null | wc -l | tr -d ' ')"

      if [[ "${sid}" =~ ^[1-9][0-9]*$ ]]; then
        src_type="workshop"
        time_upd="$(workshop_installed_timeupdated "${sid}")"
      else
        sid="0"
        src_type="local"
        time_upd="0"
      fi

      entries="$(jq -nc \
        --argjson arr "${entries}" \
        --argjson lo "${load_order_json}" \
        --argjson fids "${forced_ids_json}" \
        --arg folder "${dir_name}" \
        --arg title "${title}" \
        --arg source "${src_type}" \
        --arg sid "${sid}" \
        --argjson active "${active}" \
        --arg game_ver "${game_ver}" \
        --arg mod_ver "${mod_ver}" \
        --argjson paks "${pak_count}" \
        --argjson time_upd "${time_upd}" \
        '
          ($lo | index($folder)) as $idx |
          ($sid | tonumber) as $sid_num |
          $arr + [{
            priority: (if $idx == null then 999999 else ($idx + 1) end),
            in_load_order: ($idx != null),
            folder_name: $folder,
            title: $title,
            source: $source,
            steam_id: (if $sid_num > 0 then $sid else null end),
            active: $active,
            force_enabled: ($sid_num > 0 and (($fids | index($sid_num)) != null)),
            game_version: ($game_ver | tonumber? // 0),
            mod_version: $mod_ver,
            pak_files: $paks,
            installed_time_updated: $time_upd
          }]
        '
      )"
    done
  fi

  printf '%s' "${entries}" | jq 'sort_by(.priority, .folder_name) | map(if .priority == 999999 then .priority = null else . end)'
}

query_workshop_updates_json() {
  local installed_json=""
  installed_json="$(collect_installed_mods_json)"

  declare -A seen_ids=()
  local -a check_ids=()
  declare -A id_folder=()
  declare -A id_title=()
  declare -A id_installed_ts=()

  while IFS=$'\t' read -r sid folder title ts; do
    [[ "${sid}" =~ ^[1-9][0-9]*$ ]] || continue
    if [[ -z "${seen_ids[${sid}]+x}" ]]; then
      seen_ids["${sid}"]=1
      check_ids+=("${sid}")
      id_folder["${sid}"]="${folder}"
      id_title["${sid}"]="${title}"
      id_installed_ts["${sid}"]="${ts:-0}"
    fi
  done < <(printf '%s' "${installed_json}" | jq -r '.[] | select(.steam_id != null) | [.steam_id, .folder_name, .title, (.installed_time_updated | tostring)] | @tsv')

  if [[ -n "${WORKSHOP_MODS:-}" ]]; then
    while IFS= read -r raw_id; do
      local wid="${raw_id//$'\r'/}"
      wid="${wid#"${wid%%[![:space:]]*}"}"
      wid="${wid%"${wid##*[![:space:]]}"}"
      [[ "${wid}" =~ ^[1-9][0-9]*$ ]] || continue
      if [[ -z "${seen_ids[${wid}]+x}" ]]; then
        seen_ids["${wid}"]=1
        check_ids+=("${wid}")
        id_folder["${wid}"]=""
        id_title["${wid}"]=""
        id_installed_ts["${wid}"]="$(workshop_installed_timeupdated "${wid}")"
      fi
    done < <(printf '%s\n' "${WORKSHOP_MODS}" | tr ',; \t' '\n')
  fi

  if (( ${#check_ids[@]} == 0 )); then
    jq -n --arg app "${STEAM_WORKSHOP_APP_ID}" '{workshop_app_id: $app, updates_available: 0, mods: []}'
    return 0
  fi

  local -a curl_args=(
    -fsSL
    --connect-timeout 5
    --max-time 15
    -X POST
    --data-urlencode "itemcount=${#check_ids[@]}"
  )
  local idx=0 wid
  for wid in "${check_ids[@]}"; do
    curl_args+=(--data-urlencode "publishedfileids[${idx}]=${wid}")
    idx=$(( idx + 1 ))
  done

  local api_json=""
  api_json="$(curl "${curl_args[@]}" "${BELLWRIGHT_WORKSHOP_API_URL}")" || return 1

  local results='[]'
  local updates_count=0
  for wid in "${check_ids[@]}"; do
    local item_json=""
    item_json="$(printf '%s' "${api_json}" | jq -c --arg id "${wid}" '(.response.publishedfiledetails // []) | map(select((.publishedfileid | tostring) == $id)) | .[0] // {}')"
    local res_code remote_ts remote_title file_size inst_ts update_avail found_bool
    res_code="$(printf '%s' "${item_json}" | jq -r '.result // 0')"
    remote_ts="$(printf '%s' "${item_json}" | jq -r '.time_updated // 0')"
    remote_title="$(printf '%s' "${item_json}" | jq -r '.title // ""')"
    file_size="$(printf '%s' "${item_json}" | jq -r '(.file_size // 0) | tonumber? // 0')"
    inst_ts="${id_installed_ts[${wid}]:-0}"
    [[ -n "${remote_title}" ]] || remote_title="${id_title[${wid}]}"

    found_bool=false
    if (( res_code == 1 )); then
      found_bool=true
    fi

    update_avail=false
    if (( res_code == 1 && remote_ts > 0 && (inst_ts == 0 || remote_ts > inst_ts) )); then
      update_avail=true
      updates_count=$(( updates_count + 1 ))
    fi

    results="$(jq -nc \
      --argjson arr "${results}" \
      --arg sid "${wid}" \
      --arg folder "${id_folder[${wid}]}" \
      --arg title "${remote_title}" \
      --argjson found "${found_bool}" \
      --argjson inst "${inst_ts}" \
      --argjson rem "${remote_ts}" \
      --argjson sz "${file_size}" \
      --argjson avail "${update_avail}" \
      '$arr + [{
        steam_id: $sid,
        folder_name: (if $folder == "" then null else $folder end),
        title: $title,
        found: $found,
        installed_time_updated: $inst,
        remote_time_updated: $rem,
        file_size: $sz,
        update_available: $avail
      }]'
    )"
  done

  jq -n \
    --arg app "${STEAM_WORKSHOP_APP_ID}" \
    --argjson cnt "${updates_count}" \
    --argjson mods "${results}" \
    '{workshop_app_id: $app, updates_available: $cnt, mods: $mods}'
}

create_snapshot() {
  local label="${1:-manual}"
  label="$(printf '%s' "${label}" | tr -cd 'A-Za-z0-9._-' | head -c 32)"
  [[ -n "${label}" ]] || label="manual"

  if [[ ! -d "${SAVE_DIR}" ]] || ! grep -q . < <(find "${SAVE_DIR}" -maxdepth 1 -type f -name '*.sav*' 2>/dev/null); then
    echo "ERROR: No save files found in ${SAVE_DIR}" >&2
    exit 1
  fi

  mkdir -p "${BACKUP_DIR}"
  local ts out tmp
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  out="${BACKUP_DIR}/savepoint-${ts}-${label}.tar.gz"
  tmp="${BACKUP_DIR}/.savepoint-${ts}-${label}.tar.gz.tmp"

  local -a paths=("Saved/SaveGames")
  if [[ -d "${USER_DIR}/Saved/Config" ]]; then
    paths+=("Saved/Config")
  fi

  tar -C "${USER_DIR}" --exclude='Saved/Config/CrashReportClient' -czf "${tmp}" "${paths[@]}"
  gzip -t "${tmp}"
  chmod 0600 "${tmp}"
  mv -f "${tmp}" "${out}"
  printf '%s\n' "${out}"
}

cmd="${1:-help}"
shift || true

case "${cmd}" in
  help|-h|--help)
    usage
    ;;

  status)
    mist_rpc "status" null | jq '.result'
    ;;

  save)
    mist_rpc "saveworld" null | jq '.result'
    ;;

  broadcast)
    (( $# >= 1 )) || { echo "Usage: bellwright-ctl broadcast <message...>" >&2; exit 2; }
    msg="$*"
    mist_rpc "broadcast" "$(jq -nc --arg m "${msg}" '{message: $m}')" | jq '.result'
    ;;

  countdown)
    (( $# >= 1 )) || { echo "Usage: bellwright-ctl countdown <seconds> [reason...]" >&2; exit 2; }
    sec="$1"; shift
    [[ "${sec}" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: seconds must be a positive integer, got '${sec}'" >&2; exit 2; }
    reason="${*:-Server maintenance}"
    mist_rpc "countdown" "$(jq -nc --argjson s "${sec}" --arg r "${reason}" '{seconds: $s, reason: $r}')" | jq '.result'
    ;;

  cancel-countdown)
    mist_rpc "countdown_cancel" null | jq '.result'
    ;;

  settings)
    if [[ "${1:-}" == "--json" ]]; then
      mist_rpc "settings_get" null | jq '.result.settings'
    else
      mist_rpc "settings_get" null | jq -r '
        .result.settings[] |
        if .kind == "enum" then
          "\(.name) = \(.value)  (default: \(.default), options: \(.options | join(",")))"
        elif .kind == "number" then
          "\(.name) = \(.value)  (default: \(.default), range: \(.min)..\(.max))"
        else
          "\(.name) = \(.value)  (default: \(.default), bool)"
        end
      '
    fi
    ;;

  set)
    (( $# >= 1 )) || { echo "Usage: bellwright-ctl set <key>=<value> [<key>=<value> ...]" >&2; exit 2; }
    settings_obj="{}"
    for pair in "$@"; do
      [[ "${pair}" == *=* ]] || { echo "ERROR: Expected key=value, got '${pair}'" >&2; exit 2; }
      k="${pair%%=*}"
      v="${pair#*=}"
      [[ -n "${k}" ]] || { echo "ERROR: Empty key in '${pair}'" >&2; exit 2; }
      if [[ "${v}" == "true" || "${v}" == "false" ]]; then
        settings_obj="$(jq -nc --argjson obj "${settings_obj}" --arg k "${k}" --argjson v "${v}" '$obj + {($k): $v}')"
      elif [[ "${v}" =~ ^-?[0-9]+(\.[0-9]+)?$ ]]; then
        settings_obj="$(jq -nc --argjson obj "${settings_obj}" --arg k "${k}" --argjson v "${v}" '$obj + {($k): $v}')"
      else
        settings_obj="$(jq -nc --argjson obj "${settings_obj}" --arg k "${k}" --arg v "${v}" '$obj + {($k): $v}')"
      fi
    done
    mist_rpc "settings_set" "${settings_obj}" | jq '.result'
    ;;

  rename)
    (( $# >= 1 )) || { echo "Usage: bellwright-ctl rename <new_server_name...>" >&2; exit 2; }
    name="$*"
    if [[ "${name}" == *\"* ]]; then
      echo "ERROR: Server name must not contain double quotes." >&2
      exit 2
    fi
    mist_rpc "set_server_name" "$(jq -nc --arg n "${name}" '{name: $n}')" | jq '.result'
    ;;

  cheats)
    mode="${1:-status}"
    case "${mode,,}" in
      status)
        mist_rpc "exec" '{"command":"mist.Cheats.AllowOnDedicatedServer"}' | jq '.result'
        ;;
      on|1|true)
        mist_rpc "exec" '{"command":"mist.Cheats.AllowOnDedicatedServer 1"}' | jq '.result'
        echo "[bellwright-ctl] WARNING: Server-side cheats are ENABLED for all connected players. Run 'bellwright-ctl cheats off' immediately after finishing admin adjustments." >&2
        ;;
      off|0|false)
        mist_rpc "exec" '{"command":"mist.Cheats.AllowOnDedicatedServer 0"}' | jq '.result'
        ;;
      *)
        echo "Usage: bellwright-ctl cheats [status|on|off]" >&2
        exit 2
        ;;
    esac
    ;;

  exec)
    (( $# >= 1 )) || { echo "Usage: bellwright-ctl exec <ue5_command...>" >&2; exit 2; }
    ue_cmd="$*"
    mist_rpc "exec" "$(jq -nc --arg c "${ue_cmd}" '{command: $c}')" | jq '.result'
    ;;

  raw)
    (( $# >= 1 && $# <= 2 )) || { echo "Usage: bellwright-ctl raw <mist_cmd> [json_args]" >&2; exit 2; }
    raw_cmd="$1"
    raw_args="${2:-null}"
    if [[ "${raw_args}" != "null" ]]; then
      if ! raw_args="$(printf '%s' "${raw_args}" | jq -c 'if type == "object" then . else error("not_object") end' 2>/dev/null)"; then
        echo "ERROR: json_args must be a valid JSON object (e.g. '{\"key\":\"value\"}') or omitted." >&2
        exit 2
      fi
    fi
    mist_rpc "${raw_cmd}" "${raw_args}" | jq '.result'
    ;;

  snapshot)
    label="${1:-manual}"
    if server_is_running; then
      echo "[bellwright-ctl] Flushing live world save..."
      mist_rpc "saveworld" null >/dev/null
    fi
    snap="$(create_snapshot "${label}")"
    echo "[bellwright-ctl] Created savepoint: $(basename "${snap}") ($(du -h "${snap}" | awk '{print $1}'))"
    ;;

  update-check)
    json_mode=0
    if [[ "${1:-}" == "--json" ]]; then
      json_mode=1
    elif (( $# > 0 )); then
      echo "Usage: bellwright-ctl update-check [--json]" >&2
      exit 2
    fi
    [[ -f "${MANIFEST_PATH}" ]] || { echo "ERROR: Steam manifest not found at ${MANIFEST_PATH}" >&2; exit 1; }
    branch="$(resolve_active_branch)"
    installed_buildid="$(manifest_get_field buildid)"
    [[ "${installed_buildid}" =~ ^[0-9]+$ ]] || { echo "ERROR: Could not read installed buildid from ${MANIFEST_PATH}" >&2; exit 1; }
    remote_info="$(query_remote_buildid "${branch}")" || { echo "ERROR: Failed to query remote Steam buildid for App ID ${STEAM_APP_ID} (branch '${branch}')" >&2; exit 1; }
    remote_buildid="${remote_info%%|*}"
    remote_source="${remote_info#*|}"
    update_available=false
    if [[ "${installed_buildid}" != "${remote_buildid}" ]]; then
      update_available=true
    fi
    if (( json_mode == 1 )); then
      jq -n \
        --arg app_id "${STEAM_APP_ID}" \
        --arg branch "${branch}" \
        --arg installed "${installed_buildid}" \
        --arg remote "${remote_buildid}" \
        --arg source "${remote_source}" \
        --argjson avail "${update_available}" \
        '{
          app_id: $app_id,
          branch: $branch,
          installed_buildid: $installed,
          remote_buildid: $remote,
          update_available: $avail,
          source: $source
        }'
    elif [[ "${update_available}" == "true" ]]; then
      echo "Update available on branch '${branch}': installed=${installed_buildid} -> remote=${remote_buildid} (source: ${remote_source})."
    else
      echo "Up to date on branch '${branch}' (buildid ${installed_buildid}, source: ${remote_source})."
    fi
    ;;

  update)
    if_empty=0
    warn_sec=""
    while (( $# > 0 )); do
      case "$1" in
        --if-empty)
          if_empty=1
          shift
          ;;
        --warn)
          (( $# >= 2 )) || { echo "Usage: bellwright-ctl update [--if-empty] [--warn <seconds>]" >&2; exit 2; }
          warn_sec="$2"
          [[ "${warn_sec}" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: --warn seconds must be a positive integer, got '${warn_sec}'" >&2; exit 2; }
          shift 2
          ;;
        *)
          echo "Usage: bellwright-ctl update [--if-empty] [--warn <seconds>]" >&2
          exit 2
          ;;
      esac
    done

    case "${PULL_UPDATES:-1}" in
      0|false|FALSE|False|no|NO|No|off|OFF|Off)
        echo "ERROR: PULL_UPDATES=${PULL_UPDATES} is disabled; restarting would not install the update. Set PULL_UPDATES=1 first." >&2
        exit 1
        ;;
    esac

    [[ -f "${MANIFEST_PATH}" ]] || { echo "ERROR: Steam manifest not found at ${MANIFEST_PATH}" >&2; exit 1; }
    branch="$(resolve_active_branch)"
    installed_buildid="$(manifest_get_field buildid)"
    [[ "${installed_buildid}" =~ ^[0-9]+$ ]] || { echo "ERROR: Could not read installed buildid from ${MANIFEST_PATH}" >&2; exit 1; }
    remote_info="$(query_remote_buildid "${branch}")" || { echo "ERROR: Failed to query remote Steam buildid for App ID ${STEAM_APP_ID} (branch '${branch}')" >&2; exit 1; }
    remote_buildid="${remote_info%%|*}"

    server_update=0
    if [[ "${installed_buildid}" != "${remote_buildid}" ]]; then
      server_update=1
    fi

    mod_updates=0
    if ws_check_json="$(query_workshop_updates_json 2>/dev/null)"; then
      mod_updates="$(printf '%s' "${ws_check_json}" | jq -r '.updates_available // 0')"
    fi

    if (( server_update == 0 && mod_updates == 0 )); then
      echo "[bellwright-ctl] Up to date on branch '${branch}' (buildid ${installed_buildid}; 0 Workshop mod updates); no restart needed."
      exit 0
    fi

    update_summary=""
    if (( server_update == 1 && mod_updates > 0 )); then
      update_summary="server ${installed_buildid} -> ${remote_buildid} + ${mod_updates} Workshop mod update(s)"
    elif (( server_update == 1 )); then
      update_summary="server ${installed_buildid} -> ${remote_buildid}"
    else
      update_summary="${mod_updates} Workshop mod update(s)"
    fi

    status_json="$(mist_rpc "status" null)"
    players="$(printf '%s' "${status_json}" | jq -r '.result.players // 0')"
    if (( if_empty == 1 && players > 0 )); then
      echo "[bellwright-ctl] Update available (${update_summary}), but ${players} player(s) online and --if-empty set; deferring update."
      exit 0
    fi

    if (( players == 0 )); then
      ctl_send_webhook "update" "Bellwright Update Triggered" "Applying update on branch '${branch}' (${update_summary}; 0 players online)." "warn"
      echo "[bellwright-ctl] Update available on branch '${branch}' (${update_summary}); 0 players online — triggering graceful Mist shutdown for auto-update..."
      mist_rpc "shutdown" null | jq '.result'
      exit 0
    fi

    if [[ -z "${warn_sec}" ]]; then
      warn_sec=300
    fi

    reason="Updating Bellwright server (${update_summary})"
    ctl_send_webhook "update" "Bellwright Update Triggered" "Broadcasting ${warn_sec}s countdown on branch '${branch}' (${update_summary}; ${players} player(s) online)." "warn"
    echo "[bellwright-ctl] Update available on branch '${branch}' (${update_summary}); broadcasting ${warn_sec}s countdown to ${players} player(s)..."
    mist_rpc "countdown" "$(jq -nc --argjson s "${warn_sec}" --arg r "${reason}" '{seconds: $s, reason: $r}')" | jq '.result'
    sleep "${warn_sec}"
    if server_is_running; then
      echo "[bellwright-ctl] Countdown elapsed; triggering graceful Mist shutdown for auto-update..."
      mist_rpc "shutdown" null | jq '.result'
    fi
    ;;

  reboot)
    if_empty=0
    warn_sec=""
    while (( $# > 0 )); do
      case "$1" in
        --if-empty)
          if_empty=1
          shift
          ;;
        --warn)
          (( $# >= 2 )) || { echo "Usage: bellwright-ctl reboot [--if-empty] [--warn <seconds>]" >&2; exit 2; }
          warn_sec="$2"
          [[ "${warn_sec}" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: --warn seconds must be a positive integer, got '${warn_sec}'" >&2; exit 2; }
          shift 2
          ;;
        *)
          echo "Usage: bellwright-ctl reboot [--if-empty] [--warn <seconds>]" >&2
          exit 2
          ;;
      esac
    done

    status_json="$(mist_rpc "status" null)"
    players="$(printf '%s' "${status_json}" | jq -r '.result.players // 0')"
    if (( if_empty == 1 && players > 0 )); then
      echo "[bellwright-ctl] ${players} player(s) online and --if-empty set; deferring maintenance reboot."
      exit 0
    fi

    if (( players == 0 )); then
      ctl_send_webhook "update" "Bellwright Maintenance Reboot" "Triggering scheduled maintenance reboot (0 players online)." "warn"
      echo "[bellwright-ctl] 0 players online — triggering graceful Mist shutdown for maintenance reboot..."
      mist_rpc "shutdown" null | jq '.result'
      exit 0
    fi

    if [[ -z "${warn_sec}" ]]; then
      warn_sec=300
    fi

    reason="Scheduled server maintenance reboot"
    ctl_send_webhook "update" "Bellwright Maintenance Reboot" "Broadcasting ${warn_sec}s maintenance reboot countdown (${players} player(s) online)." "warn"
    echo "[bellwright-ctl] Broadcasting ${warn_sec}s maintenance reboot countdown to ${players} player(s)..."
    mist_rpc "countdown" "$(jq -nc --argjson s "${warn_sec}" --arg r "${reason}" '{seconds: $s, reason: $r}')" | jq '.result'
    sleep "${warn_sec}"
    if server_is_running; then
      echo "[bellwright-ctl] Countdown elapsed; triggering graceful Mist shutdown for maintenance reboot..."
      mist_rpc "shutdown" null | jq '.result'
    fi
    ;;

  metrics)
    branch="$(resolve_active_branch)"
    installed_buildid="$(manifest_get_field buildid)"
    [[ -n "${installed_buildid}" ]] || installed_buildid="unknown"

    up=0
    world_ready=0
    players=0
    max_players=0
    tick_ms=0
    memory_mb=0
    heartbeat_ms=0
    uptime_s=0
    game_ver="0"

    if [[ -r "${SECRET_FILE}" ]] && status_json="$(mist_rpc "status" null 2>/dev/null)"; then
      up=1
      world_ready="$(printf '%s' "${status_json}" | jq -r 'if .result.world_ready == true then 1 else 0 end')"
      players="$(printf '%s' "${status_json}" | jq -r '.result.players // 0')"
      max_players="$(printf '%s' "${status_json}" | jq -r '.result.max_players // 0')"
      tick_ms="$(printf '%s' "${status_json}" | jq -r '.result.avg_tick_ms // 0')"
      memory_mb="$(printf '%s' "${status_json}" | jq -r '.result.memory_mb // 0')"
      heartbeat_ms="$(printf '%s' "${status_json}" | jq -r '.result.heartbeat_age_ms // 0')"
      uptime_s="$(printf '%s' "${status_json}" | jq -r '.result.uptime_s // 0')"
      game_ver="$(printf '%s' "${status_json}" | jq -r '(.result.game_version // 0) | tostring')"
    fi

    cat <<EOF
# HELP bellwright_build_info Installed Bellwright dedicated server build metadata.
# TYPE bellwright_build_info gauge
bellwright_build_info{app_id="${STEAM_APP_ID}",branch="${branch}",buildid="${installed_buildid}",game_version="${game_ver}"} 1
# HELP bellwright_up Whether the Bellwright Mist admin socket is reachable (1 = up, 0 = down).
# TYPE bellwright_up gauge
bellwright_up ${up}
# HELP bellwright_world_ready Whether the Bellwright world is loaded and ready for players.
# TYPE bellwright_world_ready gauge
bellwright_world_ready ${world_ready}
# HELP bellwright_players_online Number of currently connected players.
# TYPE bellwright_players_online gauge
bellwright_players_online ${players}
# HELP bellwright_players_max Configured maximum concurrent players.
# TYPE bellwright_players_max gauge
bellwright_players_max ${max_players}
# HELP bellwright_tick_duration_ms Average server game-thread tick duration in milliseconds.
# TYPE bellwright_tick_duration_ms gauge
bellwright_tick_duration_ms ${tick_ms}
# HELP bellwright_memory_megabytes Server process memory usage in megabytes.
# TYPE bellwright_memory_megabytes gauge
bellwright_memory_megabytes ${memory_mb}
# HELP bellwright_heartbeat_age_ms Milliseconds elapsed since last UE5 GameThread heartbeat.
# TYPE bellwright_heartbeat_age_ms gauge
bellwright_heartbeat_age_ms ${heartbeat_ms}
# HELP bellwright_uptime_seconds Server process uptime in seconds.
# TYPE bellwright_uptime_seconds gauge
bellwright_uptime_seconds ${uptime_s}
EOF
    ;;

  mods)
    subcmd="list"
    json_mode=0
    while (( $# > 0 )); do
      case "$1" in
        list|check|update-check)
          subcmd="$1"
          shift
          ;;
        --json)
          json_mode=1
          shift
          ;;
        *)
          echo "Usage: bellwright-ctl mods [list|check] [--json]" >&2
          exit 2
          ;;
      esac
    done

    case "${subcmd}" in
      list)
        mods_json="$(collect_installed_mods_json)"
        if (( json_mode == 1 )); then
          printf '%s\n' "${mods_json}"
        else
          count="$(printf '%s' "${mods_json}" | jq 'length')"
          if (( count == 0 )); then
            echo "No mods installed in ${MODS_DIR}."
          else
            printf '%s' "${mods_json}" | jq -r '
              .[] |
              "#\(.priority // "-")  \(.folder_name)  [\(if .source == "workshop" then "workshop:" + .steam_id else "local" end)]  active=\(.active)  gameVer=\(.game_version)  paks=\(.pak_files)  \"\(.title)\""
            '
          fi
        fi
        ;;
      check|update-check)
        ws_json="$(query_workshop_updates_json)" || { echo "ERROR: Failed to query Steam Workshop API (${BELLWRIGHT_WORKSHOP_API_URL})" >&2; exit 1; }
        if (( json_mode == 1 )); then
          printf '%s\n' "${ws_json}"
        else
          total="$(printf '%s' "${ws_json}" | jq '.mods | length')"
          avail="$(printf '%s' "${ws_json}" | jq '.updates_available')"
          if (( total == 0 )); then
            echo "No Steam Workshop mods installed or configured in WORKSHOP_MODS."
          else
            printf '%s' "${ws_json}" | jq -r '
              .mods[] |
              if .found | not then
                "workshop:\(.steam_id)  NOT FOUND on Steam Workshop"
              elif .update_available then
                "workshop:\(.steam_id)  UPDATE AVAILABLE  (installed=\(.installed_time_updated) -> remote=\(.remote_time_updated))  \"\(.title)\""
              else
                "workshop:\(.steam_id)  up to date  (time_updated=\(.remote_time_updated))  \"\(.title)\""
              end
            '
            echo "Summary: ${avail}/${total} Workshop mod update(s) available."
          fi
        fi
        ;;
    esac
    ;;

  backups)
    echo "=== Rolling SaveGames (${SAVE_DIR}) ==="
    if [[ -d "${SAVE_DIR}" ]]; then
      # shellcheck disable=SC2012
      ls -lh --time-style=long-iso "${SAVE_DIR}" | tail -n +2 || true
    else
      echo "(none)"
    fi
    echo "=== Savepoint Archives (${BACKUP_DIR}) ==="
    if [[ -d "${BACKUP_DIR}" ]] && grep -q . < <(find "${BACKUP_DIR}" -maxdepth 1 -type f -name '*.tar.gz' 2>/dev/null); then
      ls -lht --time-style=long-iso "${BACKUP_DIR}"/*.tar.gz
    else
      echo "(none)"
    fi
    ;;

  restore)
    target=""
    with_config=0
    while (( $# > 0 )); do
      case "$1" in
        --with-config)
          with_config=1
          shift
          ;;
        -*)
          echo "Usage: bellwright-ctl restore [savepoint.tar.gz | backup0] [--with-config]" >&2
          exit 2
          ;;
        *)
          if [[ -z "${target}" ]]; then
            target="$1"
            shift
          else
            echo "Usage: bellwright-ctl restore [savepoint.tar.gz | backup0] [--with-config]" >&2
            exit 2
          fi
          ;;
      esac
    done

    if server_is_running; then
      echo "ERROR: Bellwright server is currently running. Stop it first ('docker compose stop') so its shutdown save does not overwrite the restored world, then run:" >&2
      echo "  docker compose run --rm --no-deps --entrypoint bellwright-ctl bellwright restore ${target:-<target>}" >&2
      exit 1
    fi

    if [[ -z "${target}" ]]; then
      if [[ ! -t 0 || ! -t 1 ]]; then
        echo "Usage: bellwright-ctl restore <savepoint.tar.gz | backup0> [--with-config]" >&2
        exit 2
      fi
      candidates=()
      if [[ -d "${BACKUP_DIR}" ]]; then
        while IFS= read -r snap_path; do
          [[ -n "${snap_path}" ]] && candidates+=("${snap_path}")
        done < <(find "${BACKUP_DIR}" -maxdepth 1 -type f -name '*.tar.gz' -printf '%T@ %p\n' 2>/dev/null | sort -rn | awk '{print $2}')
      fi
      if [[ -d "${SAVE_DIR}" ]]; then
        while IFS= read -r slot_path; do
          [[ -n "${slot_path}" ]] && candidates+=("$(basename "${slot_path}")")
        done < <(find "${SAVE_DIR}" -maxdepth 1 -type f -name "${SAVE_FILE}_auto.sav_backup*" 2>/dev/null | LC_ALL=C sort)
      fi
      if (( ${#candidates[@]} == 0 )); then
        echo "ERROR: No savepoint archives or rolling backup slots found." >&2
        exit 1
      fi
      echo "Available restore points:"
      for i in "${!candidates[@]}"; do
        cand="${candidates[$i]}"
        if [[ -f "${cand}" ]]; then
          cand_size="$(du -h "${cand}" | awk '{print $1}')"
          printf '  [%d] %s  (%s)\n' "$(( i + 1 ))" "$(basename "${cand}")" "${cand_size}"
        else
          cand_size="$(du -h "${SAVE_DIR}/${cand}" | awk '{print $1}')"
          printf '  [%d] %s  (%s, rolling slot)\n' "$(( i + 1 ))" "${cand}" "${cand_size}"
        fi
      done
      printf 'Select restore point [1-%d] (or q to cancel): ' "${#candidates[@]}"
      IFS= read -r choice || exit 0
      if [[ -z "${choice}" || "${choice,,}" == "q" ]]; then
        echo "[bellwright-ctl] Restore cancelled."
        exit 0
      fi
      if ! [[ "${choice}" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#candidates[@]} )); then
        echo "ERROR: Invalid selection '${choice}'." >&2
        exit 2
      fi
      target="${candidates[$(( choice - 1 ))]}"
      printf "Restore '%s'? Current saves will be backed up to pre-restore first [y/N]: " "$(basename "${target}")"
      IFS= read -r confirm || exit 0
      if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
        echo "[bellwright-ctl] Restore cancelled."
        exit 0
      fi
    fi

    # Safety snapshot of current saves before modifying anything
    if [[ -d "${SAVE_DIR}" ]] && grep -q . < <(find "${SAVE_DIR}" -maxdepth 1 -type f -name '*.sav*' 2>/dev/null); then
      safety="$(create_snapshot "pre-restore")"
      echo "[bellwright-ctl] Safety backup of current saves stored at: $(basename "${safety}")"
    fi

    if [[ "${target}" =~ ^backup[0-9]+$ || "${target}" == "${SAVE_FILE}_auto.sav_backup"* ]]; then
      local_slot="${target}"
      [[ "${local_slot}" == "${SAVE_FILE}_auto.sav_"* ]] || local_slot="${SAVE_FILE}_auto.sav_${local_slot}"
      src="${SAVE_DIR}/${local_slot}"
      [[ -f "${src}" ]] || { echo "ERROR: Rolling save backup not found: ${src}" >&2; exit 1; }
      src_size="$(stat -c '%s' "${src}" 2>/dev/null || echo 0)"
      src_hdr="$(od -An -tx1 -N4 "${src}" 2>/dev/null | tr -d ' \n' || true)"
      if (( src_size < 64 )) || [[ "${src_hdr}" == "00000000" ]]; then
        echo "ERROR: Rolling save backup ${src} is empty or zero-filled; refusing to overwrite ${SAVE_FILE}_auto.sav." >&2
        exit 1
      fi
      cp -f "${src}" "${SAVE_DIR}/${SAVE_FILE}_auto.sav"
      chmod 0600 "${SAVE_DIR}/${SAVE_FILE}_auto.sav"
      echo "[bellwright-ctl] PASS: Restored ${local_slot} -> ${SAVE_FILE}_auto.sav"
    else
      archive="${target}"
      if [[ ! -f "${archive}" && -f "${BACKUP_DIR}/${target}" ]]; then
        archive="${BACKUP_DIR}/${target}"
      fi
      [[ -f "${archive}" ]] || { echo "ERROR: Savepoint archive not found: ${target}" >&2; exit 1; }
      gzip -t "${archive}"

      # Reject unsafe archive paths (absolute paths or '..' traversal)
      while IFS= read -r entry; do
        if [[ "${entry}" == /* || "${entry}" == *".."* ]]; then
          echo "ERROR: Unsafe archive member path rejected: ${entry}" >&2
          exit 1
        fi
      done < <(tar -tzf "${archive}")

      mkdir -p "${SAVE_DIR}"
      rm -f "${SAVE_DIR}"/*.sav "${SAVE_DIR}"/*.sav_backup* 2>/dev/null || true
      if (( with_config == 1 )); then
        tar -C "${USER_DIR}" -xzf "${archive}"
      else
        tar -C "${USER_DIR}" -xzf "${archive}" Saved/SaveGames
      fi
      echo "[bellwright-ctl] PASS: Restored savepoint $(basename "${archive}") into ${USER_DIR}"
    fi
    ;;

  *)
    echo "ERROR: Unknown command '${cmd}'" >&2
    usage >&2
    exit 2
    ;;
esac
