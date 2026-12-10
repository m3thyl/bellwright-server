#!/usr/bin/env bash
# Initialize host-side bind-mount directories and secret permissions for Bellwright Dedicated Server.
# Defaults to BELLWRIGHT_UID=1000 / BELLWRIGHT_GID=1000 (or reads values from .env if present).
# Run via sudo when applying ownership for a UID:GID different from your current user (e.g. 1025:1025 or Unraid 99:100).
set -Eeuo pipefail
export LC_ALL=C
umask 077

read_env_key() {
  local env_file="$1" key="$2"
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

main() {
  local stack_dir="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
  local env_file="${stack_dir}/.env"
  local uid="${BELLWRIGHT_UID:-$(read_env_key "${env_file}" BELLWRIGHT_UID)}"
  local gid="${BELLWRIGHT_GID:-$(read_env_key "${env_file}" BELLWRIGHT_GID)}"
  uid="${uid:-1000}"
  gid="${gid:-1000}"

  if ! [[ "${uid}" =~ ^[1-9][0-9]*$ && "${gid}" =~ ^[1-9][0-9]*$ ]]; then
    echo "ERROR: BELLWRIGHT_UID (${uid}) and BELLWRIGHT_GID (${gid}) must be positive integers." >&2
    exit 1
  fi

  local cur_uid cur_gid
  cur_uid="$(id -u)"
  cur_gid="$(id -g)"

  if (( cur_uid != 0 )) && (( cur_uid != uid || cur_gid != gid )); then
    echo "ERROR: Target ownership ${uid}:${gid} differs from current ${cur_uid}:${cur_gid}; re-run with sudo." >&2
    exit 1
  fi

  if (( cur_uid == 0 )); then
    local operator_uid="${SUDO_UID:-$(stat -c '%u' "${stack_dir}")}"
    install -d -o "${uid}" -g "${gid}" -m 0750 \
      "${stack_dir}/game_files" \
      "${stack_dir}/server_data" \
      "${stack_dir}/server_data/servers" \
      "${stack_dir}/server_data/servers/default"
    install -d -o "${operator_uid}" -g "${gid}" -m 0750 "${stack_dir}/secrets"
    chown "${operator_uid}:${gid}" "${stack_dir}/secrets"
    chmod 0750 "${stack_dir}/secrets"
  else
    install -d -m 0750 \
      "${stack_dir}/game_files" \
      "${stack_dir}/server_data" \
      "${stack_dir}/server_data/servers" \
      "${stack_dir}/server_data/servers/default" \
      "${stack_dir}/secrets"
  fi

  if [[ -f "${stack_dir}/secrets/server_password" ]]; then
    (( cur_uid == 0 )) && chown "${uid}:${gid}" "${stack_dir}/secrets/server_password"
    chmod 0600 "${stack_dir}/secrets/server_password"
  else
    touch "${stack_dir}/secrets/server_password"
    (( cur_uid == 0 )) && chown "${uid}:${gid}" "${stack_dir}/secrets/server_password"
    chmod 0600 "${stack_dir}/secrets/server_password"
    echo "NOTE: Created empty ${stack_dir}/secrets/server_password (mode 0600); populate it before 'docker compose up -d' (or set SERVER_PASSWORD / REQUIRE_SERVER_PASSWORD=0 in .env)."
  fi

  echo "PASS: Host directories initialized under ${stack_dir} (owner=${uid}:${gid})."
}

main "$@"
