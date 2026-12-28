#!/usr/bin/env bash
# Host-side convenience wrapper for Bellwright Dedicated Server administration.
# Forwards commands to 'bellwright-ctl' inside bellwright-server, short-circuits
# 'logs' / 'game-log' / 'host-status', and runs offline 'restore' via 'docker compose run --rm'.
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

cd "${STACK_DIR}" || exit 1

cmd="${1:-help}"
shift || true

case "${cmd}" in
  logs)
    if (( $# == 0 )); then
      exec docker compose logs -f --tail=100 bellwright
    else
      exec docker compose logs "$@" bellwright
    fi
    ;;

  game-log|ue-log)
    raw=0
    follow=-1
    lines=100
    while (( $# > 0 )); do
      case "$1" in
        --raw)
          raw=1
          shift
          ;;
        --no-follow)
          follow=0
          shift
          ;;
        -f|--follow)
          follow=1
          shift
          ;;
        -n|--lines)
          (( $# >= 2 )) || { echo "Usage: $0 game-log [--raw] [--no-follow] [-n <lines>]" >&2; exit 2; }
          lines="$2"
          [[ "${lines}" =~ ^[0-9]+$ ]] || { echo "ERROR: -n requires a non-negative integer, got '${lines}'" >&2; exit 2; }
          shift 2
          ;;
        *)
          echo "Usage: $0 game-log [--raw] [--no-follow] [-n <lines>]" >&2
          exit 2
          ;;
      esac
    done

    is_running=0
    if [[ "$(docker inspect --format '{{.State.Running}}' "${CONTAINER_NAME}" 2>/dev/null || true)" == "true" ]]; then
      is_running=1
    fi
    if (( follow == -1 )); then
      if (( is_running == 1 )) && [[ -t 1 ]]; then
        follow=1
      else
        follow=0
      fi
    fi

    # shellcheck disable=SC2016
    log_viewer='
      set -Eeuo pipefail
      lines="$1"; follow="$2"; raw="$3"
      latest="$(find /data/servers/default/Saved/Logs -maxdepth 1 -type f -name "Bellwright-*.log" -printf "%T@ %p\n" 2>/dev/null | sort -rn | head -n 1 | awk "{print \$2}")"
      if [[ -z "${latest}" ]]; then
        echo "ERROR: No Bellwright-*.log files found in /data/servers/default/Saved/Logs." >&2
        exit 1
      fi
      tail_args=(-n "${lines}")
      if (( follow == 1 )); then
        tail_args+=(-f)
      fi
      if (( raw == 1 )); then
        exec tail "${tail_args[@]}" "${latest}"
      else
        tail "${tail_args[@]}" "${latest}" | grep --line-buffered -vF "GetAdaptersAddresses failed - Invalid data." || true
      fi
    '

    if (( is_running == 1 )); then
      docker_flags=()
      if [[ -t 0 && -t 1 ]]; then
        docker_flags+=(-it)
      fi
      exec docker exec "${docker_flags[@]}" "${CONTAINER_NAME}" bash -c "${log_viewer}" _ "${lines}" "${follow}" "${raw}"
    else
      host_latest="$(find "${STACK_DIR}/server_data/servers/default/Saved/Logs" -maxdepth 1 -type f -name 'Bellwright-*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 1 | awk '{print $2}' || true)"
      if [[ -n "${host_latest}" && -r "${host_latest}" ]]; then
        if (( raw == 1 )); then
          exec tail -n "${lines}" "${host_latest}"
        else
          tail -n "${lines}" "${host_latest}" | grep --line-buffered -vF 'GetAdaptersAddresses failed - Invalid data.' || true
          exit 0
        fi
      fi
      exec docker compose run -T --rm --no-deps --entrypoint bash bellwright -c "${log_viewer}" _ "${lines}" "0" "${raw}"
    fi
    ;;

  host-status)
    if (( $# == 0 )); then
      exec "${STACK_DIR}/scripts/bellwright-status.sh" --pretty
    else
      exec "${STACK_DIR}/scripts/bellwright-status.sh" "$@"
    fi
    ;;

  restore)
    if [[ "$(docker inspect --format '{{.State.Running}}' "${CONTAINER_NAME}" 2>/dev/null || true)" == "true" ]]; then
      echo "ERROR: ${CONTAINER_NAME} is currently running. Stop it first ('docker compose stop') before restoring a savepoint." >&2
      exit 1
    fi
    run_flags=(--rm --no-deps --entrypoint bellwright-ctl)
    if [[ ! -t 0 || ! -t 1 ]]; then
      run_flags=(-T "${run_flags[@]}")
    fi
    exec docker compose run "${run_flags[@]}" bellwright restore "$@"
    ;;

  backups|update-check|mods|metrics)
    if [[ "$(docker inspect --format '{{.State.Running}}' "${CONTAINER_NAME}" 2>/dev/null || true)" == "true" ]]; then
      docker_flags=()
      if [[ -t 0 && -t 1 ]]; then
        docker_flags+=(-it)
      fi
      exec docker exec "${docker_flags[@]}" "${CONTAINER_NAME}" bellwright-ctl "${cmd}" "$@"
    else
      run_flags=(--rm --no-deps --entrypoint bellwright-ctl)
      if [[ ! -t 0 || ! -t 1 ]]; then
        run_flags=(-T "${run_flags[@]}")
      fi
      exec docker compose run "${run_flags[@]}" bellwright "${cmd}" "$@"
    fi
    ;;

  update|reboot)
    if [[ "$(docker inspect --format '{{.State.Running}}' "${CONTAINER_NAME}" 2>/dev/null || true)" != "true" ]]; then
      for arg in "$@"; do
        if [[ "${arg}" == "--if-empty" ]]; then
          echo "[$(date -u +%FT%TZ)] Container ${CONTAINER_NAME} is not running (parked offline); skipping '${cmd} --if-empty'."
          exit 0
        fi
      done
      echo "ERROR: ${CONTAINER_NAME} is not running. Start it with 'docker compose up -d' (which updates automatically when PULL_UPDATES=1)." >&2
      exit 1
    fi
    docker_flags=()
    if [[ -t 0 && -t 1 ]]; then
      docker_flags+=(-it)
    fi
    exec docker exec "${docker_flags[@]}" "${CONTAINER_NAME}" bellwright-ctl "${cmd}" "$@"
    ;;

  *)
    docker_flags=()
    if [[ -t 0 && -t 1 ]]; then
      docker_flags+=(-it)
    fi
    exec docker exec "${docker_flags[@]}" "${CONTAINER_NAME}" bellwright-ctl "${cmd}" "$@"
    ;;
esac
