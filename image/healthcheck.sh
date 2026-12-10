#!/usr/bin/env bash
# L7 readiness & liveness probe for Bellwright Dedicated Server via the
# loopback-only Mist admin TCP socket (127.0.0.1:${MIST_ADMIN_PORT}).
set -Eeuo pipefail

PORT="${MIST_ADMIN_PORT:-27900}"
MAX_HEARTBEAT_AGE_MS="${MAX_HEARTBEAT_AGE_MS:-30000}"
[[ "${MAX_HEARTBEAT_AGE_MS}" =~ ^[0-9]+$ ]] || MAX_HEARTBEAT_AGE_MS=30000
SECRET_FILE="/tmp/mist_admin_secret"
LOCK_FILE="/tmp/mist_admin.lock"

[[ -r "${SECRET_FILE}" ]] || exit 1
SECRET="$(tr -d '\r\n' < "${SECRET_FILE}")"
[[ -n "${SECRET}" ]] || exit 1

exec 4>"${LOCK_FILE}" 2>/dev/null || exit 1
trap 'exec 3>&- 3<&- 4>&- 2>/dev/null || true' EXIT
flock -w 8 4 || exit 1

exec 3<>"/dev/tcp/127.0.0.1/${PORT}" 2>/dev/null || exit 1

auth_req="$(jq -nc --arg s "${SECRET}" '{secret: $s}')"
printf '%s\n' "${auth_req}" >&3
IFS= read -r -t 5 -u 3 auth_resp || exit 1
printf '%s' "${auth_resp}" | jq -e '.hello == true' >/dev/null 2>&1 || exit 1

printf '{"id":1,"cmd":"status"}\n' >&3
status_resp=""
deadline=$(( SECONDS + 5 ))
while (( SECONDS < deadline )); do
  rem=$(( deadline - SECONDS ))
  (( rem >= 1 )) || rem=1
  IFS= read -r -t "${rem}" -u 3 line || exit 1
  if printf '%s' "${line}" | jq -e '.id == 1' >/dev/null 2>&1; then
    status_resp="${line}"
    break
  fi
done
[[ -n "${status_resp}" ]] || exit 1
printf '%s' "${status_resp}" | jq -e --argjson max_hb "${MAX_HEARTBEAT_AGE_MS}" '
  .ok == true and
  .result.world_ready == true and
  ((.result.heartbeat_age_ms // 0) | type == "number") and
  ((.result.heartbeat_age_ms // 0) < $max_hb)
' >/dev/null 2>&1 || exit 1
