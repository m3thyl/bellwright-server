#!/usr/bin/env bash
# Offline integrity & archive-structure verifier for Bellwright cold backups.
# Usage: ./contrib/backups/verify-backup.sh <archive.tar.zst[.age]> [age-identity-file]
set -Eeuo pipefail
export LC_ALL=C

main() {
  local archive="${1:-}"
  local age_key="${2:-}"

  if [[ -z "${archive}" || ! -f "${archive}" ]]; then
    echo "Usage: $0 <bellwright_backup_*.tar.zst[.age]> [age-identity-file]" >&2
    exit 2
  fi

  if [[ -f "${archive}.sha256" ]]; then
    (cd "$(dirname "${archive}")" && sha256sum -c "$(basename "${archive}").sha256")
  else
    echo "WARN: Missing sidecar ${archive}.sha256; skipping checksum verification." >&2
  fi

  if [[ "${archive}" == *.age ]]; then
    [[ -n "${age_key}" && -r "${age_key}" ]] || { echo "ERROR: age identity file required for encrypted archive" >&2; exit 2; }
    age -d -i "${age_key}" "${archive}" | zstd -q -d --stdout | tar -tf - >/dev/null
  else
    zstd -q -d --stdout "${archive}" | tar -tf - >/dev/null
  fi

  echo "PASS: Backup archive verified cleanly: ${archive}"
}

main "$@"
