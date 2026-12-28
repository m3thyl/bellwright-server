#!/usr/bin/env bash
# Cold, crash-consistent, integrity-verified backup for Bellwright Dedicated Server.
# Archives server_data (world saves, config, mods — excluding reproducible game_files,
# Wine prefix, logs, and CrashReportClient GUID dirs) with --numeric-owner, zstd compression,
# optional age encryption, portable .sha256 sidecar, idle-day deduplication, live player
# courtesy warning, and post-restart health verification.
set -Eeuo pipefail
export LC_ALL=C
umask 077

was_running=0
restarted=0
container="bellwright-server"
FORCE_BACKUP=0

usage() {
  cat <<'EOF'
Usage: backup-bellwright.sh [--force]

Takes a crash-consistent cold backup of Bellwright server_data.
Options:
  --force    Take a backup even when Saved/SaveGames is unchanged since the last backup
  -h, --help Show this help message
EOF
}

is_true() {
  case "${1:-}" in
    1|true|TRUE|True|yes|YES|Yes|on|ON|On) return 0 ;;
    *) return 1 ;;
  esac
}

while (( $# > 0 )); do
  case "$1" in
    --force)
      FORCE_BACKUP=1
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

main() {
  local stack_dir
  stack_dir="${BELLWRIGHT_STACK_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
  cd "${stack_dir}" || exit 1

  read_env_key() {
    local key="$1" env_file="${stack_dir}/.env"
    [[ -r "${env_file}" ]] || return 0
    awk -v k="${key}" '
      $0 ~ "^[[:space:]]*" k "=" {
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

  local env_container="${BELLWRIGHT_CONTAINER_NAME:-$(read_env_key BELLWRIGHT_CONTAINER_NAME)}"
  container="${env_container:-bellwright-server}"

  local data_path="${BELLWRIGHT_DATA_PATH:-$(read_env_key BELLWRIGHT_DATA_PATH)}"
  local backup_dir="${BELLWRIGHT_BACKUP_DIR:-$(read_env_key BELLWRIGHT_BACKUP_DIR)}"
  local retention="${BELLWRIGHT_BACKUP_RETENTION:-$(read_env_key BELLWRIGHT_BACKUP_RETENTION)}"
  local health_timeout="${BELLWRIGHT_POST_BACKUP_HEALTH_TIMEOUT:-$(read_env_key BELLWRIGHT_POST_BACKUP_HEALTH_TIMEOUT)}"
  local age_recipient="${BELLWRIGHT_BACKUP_AGE_RECIPIENT-$(read_env_key BELLWRIGHT_BACKUP_AGE_RECIPIENT)}"
  local skip_unchanged="${BELLWRIGHT_SKIP_UNCHANGED_BACKUP:-$(read_env_key BELLWRIGHT_SKIP_UNCHANGED_BACKUP)}"
  local warn_seconds="${BELLWRIGHT_BACKUP_WARN_SECONDS:-$(read_env_key BELLWRIGHT_BACKUP_WARN_SECONDS)}"

  data_path="${data_path:-./server_data}"
  backup_dir="${backup_dir:-/var/backups/bellwright}"
  retention="${retention:-7}"
  health_timeout="${health_timeout:-150}"
  skip_unchanged="${skip_unchanged:-1}"
  warn_seconds="${warn_seconds:-60}"
  [[ "${warn_seconds}" =~ ^[0-9]+$ ]] || warn_seconds=60

  [[ -d "${data_path}" ]] || { echo "ERROR: Missing data path ${data_path}" >&2; exit 1; }
  local data_abs data_parent data_name
  data_abs="$(cd "${data_path}" && pwd)"
  data_parent="$(dirname "${data_abs}")"
  data_name="$(basename "${data_abs}")"

  install -d -m 0750 "${backup_dir}"

  compute_saves_fingerprint() {
    local files_found
    files_found="$(find "${data_abs}" -path '*/Saved/SaveGames/*' -type f 2>/dev/null | head -n 1 || true)"
    [[ -n "${files_found}" ]] || return 0
    (
      cd "${data_abs}" || exit 1
      find . -path '*/Saved/SaveGames/*' -type f -print0 2>/dev/null \
        | LC_ALL=C sort -z \
        | xargs -0 sha256sum 2>/dev/null \
        | sha256sum \
        | awk '{print $1}'
    )
  }

  query_live_players() {
    local raw=""
    raw="$(docker exec "${container}" bellwright-ctl status 2>/dev/null || true)"
    [[ -n "${raw}" ]] || { echo 0; return 0; }
    python3 -c '
import json, sys
try:
    d = json.loads(sys.argv[1])
    print(int(d.get("players", 0)))
except Exception:
    print(0)
' "${raw}" 2>/dev/null || echo 0
  }

  was_running=0
  restarted=0
  if [[ "$(docker inspect --format '{{.State.Running}}' "${container}" 2>/dev/null || true)" == "true" ]]; then
    was_running=1
  elif (( FORCE_BACKUP == 0 )); then
    echo "[$(date -u +%FT%TZ)] Container ${container} is not running (parked offline); skipping cold backup (pass --force for offline archive)."
    exit 0
  else
    echo "[$(date -u +%FT%TZ)] Container ${container} is parked offline; proceeding with offline --force archive."
  fi

  local fp_file="${backup_dir}/.last-cold-backup.sha256"
  local live_players=0
  if (( was_running == 1 )); then
    live_players="$(query_live_players)"
  fi

  if (( FORCE_BACKUP == 0 && live_players == 0 )) && is_true "${skip_unchanged}"; then
    local pre_fp=""
    pre_fp="$(compute_saves_fingerprint)"
    if [[ -n "${pre_fp}" && -r "${fp_file}" ]] \
       && grep -q . < <(find "${backup_dir}" -maxdepth 1 -type f -name 'bellwright_backup_*.tar.zst*' ! -name '*.sha256' 2>/dev/null) \
       && grep -Fxq "${pre_fp}" "${fp_file}"; then
      echo "[$(date -u +%FT%TZ)] World saves unchanged since last cold backup and 0 players online; skipping duplicate backup (pass --force to override)."
      exit 0
    fi
  fi

  if (( live_players > 0 && warn_seconds > 0 )); then
    echo "[$(date -u +%FT%TZ)] ${live_players} player(s) online; broadcasting ${warn_seconds}s backup warning..."
    docker exec "${container}" bellwright-ctl broadcast "Scheduled server backup in ${warn_seconds} seconds - saving world and restarting (~45s)..." >/dev/null 2>&1 || true
    if (( warn_seconds > 15 )); then
      sleep $(( warn_seconds - 10 ))
      docker exec "${container}" bellwright-ctl broadcast "Server stopping for scheduled backup in 10 seconds..." >/dev/null 2>&1 || true
      sleep 10
    else
      sleep "${warn_seconds}"
    fi
  fi

  restart_container() {
    if (( was_running == 1 && restarted == 0 )); then
      echo "[$(date -u +%FT%TZ)] Restarting ${container}..."
      restarted=1
      docker compose up -d bellwright
    fi
  }

  on_exit() {
    local rc=$?
    trap - EXIT INT TERM
    if (( was_running == 1 && restarted == 0 )); then
      echo "[$(date -u +%FT%TZ)] Backup interrupted or failed (rc=${rc}); ensuring ${container} is restarted..." >&2
      restarted=1
      docker compose up -d bellwright || true
    fi
    exit "${rc}"
  }
  trap on_exit EXIT INT TERM

  if (( was_running == 1 )); then
    echo "[$(date -u +%FT%TZ)] Stopping ${container} for crash-consistent cold backup..."
    docker compose stop -t 45 bellwright
  fi

  local archived_fp=""
  archived_fp="$(compute_saves_fingerprint)"

  local ts archive_base tmp_out final_out
  ts="$(date -u +%Y%m%dT%H%M%SZ)"
  if [[ -n "${age_recipient}" ]]; then
    command -v age >/dev/null 2>&1 || { echo "ERROR: age binary required when BELLWRIGHT_BACKUP_AGE_RECIPIENT is set" >&2; exit 1; }
    archive_base="bellwright_backup_${ts}.tar.zst.age"
  else
    archive_base="bellwright_backup_${ts}.tar.zst"
  fi
  tmp_out="${backup_dir}/.${archive_base}.tmp"
  final_out="${backup_dir}/${archive_base}"

  echo "[$(date -u +%FT%TZ)] Archiving ${data_abs} (excluding .wine, Saved/Logs, CrashReportClient, and Backups) with --numeric-owner..."
  if [[ -n "${age_recipient}" ]]; then
    tar --numeric-owner \
      --exclude='.wine' \
      --exclude='*/Saved/Logs/*' \
      --exclude='*/Saved/Config/CrashReportClient/*' \
      --exclude='*/Backups/*' \
      -C "${data_parent}" -cf - "${data_name}" \
      | zstd -T0 -3 -q \
      | age -r "${age_recipient}" -o "${tmp_out}"
  else
    tar --numeric-owner \
      --exclude='.wine' \
      --exclude='*/Saved/Logs/*' \
      --exclude='*/Saved/Config/CrashReportClient/*' \
      --exclude='*/Backups/*' \
      -C "${data_parent}" -cf - "${data_name}" \
      | zstd -T0 -3 -q -o "${tmp_out}"
    zstd -t -q "${tmp_out}"
  fi

  [[ -s "${tmp_out}" ]] || { echo "ERROR: Backup archive ${tmp_out} is empty" >&2; rm -f "${tmp_out}"; exit 1; }
  chmod 0600 "${tmp_out}"
  mv -f "${tmp_out}" "${final_out}"
  (cd "${backup_dir}" && sha256sum "${archive_base}" > "${archive_base}.sha256" && chmod 0600 "${archive_base}.sha256")

  restart_container

  if (( was_running == 1 && health_timeout > 0 )); then
    local elapsed=0 status=""
    while (( elapsed < health_timeout )); do
      status="$(docker inspect --format '{{.State.Health.Status}}' "${container}" 2>/dev/null || echo 'unknown')"
      if [[ "${status}" == "healthy" ]]; then
        echo "[$(date -u +%FT%TZ)] Post-backup health verified (running/healthy)."
        break
      fi
      sleep 5
      elapsed=$((elapsed + 5))
    done
    if [[ "${status}" != "healthy" ]]; then
      echo "ERROR: ${container} did not become healthy within ${health_timeout}s (status=${status})" >&2
      exit 1
    fi
  fi

  # Record both archived and post-boot settled save fingerprints for idle-day deduplication
  local settled_fp=""
  if (( was_running == 1 && live_players == 0 )); then
    sleep 6
  fi
  settled_fp="$(compute_saves_fingerprint)"
  if [[ -n "${archived_fp}" || -n "${settled_fp}" ]]; then
    local fp_tmp="${fp_file}.tmp"
    {
      [[ -n "${archived_fp}" ]] && printf '%s\n' "${archived_fp}"
      [[ -n "${settled_fp}" ]] && printf '%s\n' "${settled_fp}"
    } | sort -u > "${fp_tmp}"
    chmod 0600 "${fp_tmp}"
    mv -f "${fp_tmp}" "${fp_file}"
  fi

  # Prune expired backups beyond retention count
  mapfile -t backups < <(find "${backup_dir}" -maxdepth 1 -type f -name 'bellwright_backup_*.tar.zst*' ! -name '*.sha256' | sort -r)
  if (( ${#backups[@]} > retention )); then
    for old in "${backups[@]:retention}"; do
      echo "[$(date -u +%FT%TZ)] Pruning expired backup: $(basename "${old}")"
      rm -f -- "${old}" "${old}.sha256"
    done
  fi

  echo "[$(date -u +%FT%TZ)] PASS: Cold backup completed and verified: ${final_out}"
}

main "$@"
