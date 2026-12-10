#!/usr/bin/env bash
# Host-side convenience wrapper for Bellwright Dedicated Server administration.
# Forwards commands to 'bellwright-ctl' inside bellwright-server, short-circuits
# 'logs' / 'host-status', and runs offline 'restore' via 'docker compose run --rm'.
set -Eeuo pipefail
export LC_ALL=C

STACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONTAINER_NAME="${BELLWRIGHT_CONTAINER_NAME:-bellwright-server}"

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

  backups|update-check|mods)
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

  *)
    docker_flags=()
    if [[ -t 0 && -t 1 ]]; then
      docker_flags+=(-it)
    fi
    exec docker exec "${docker_flags[@]}" "${CONTAINER_NAME}" bellwright-ctl "${cmd}" "$@"
    ;;
esac
