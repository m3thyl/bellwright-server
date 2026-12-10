#!/usr/bin/env bash
# ==============================================================================
# Optional Host-Level Pre-DNAT Ingress & Bridge Egress Guard (nftables)
# ==============================================================================
# Enforces three defense-in-depth invariants for the dedicated Bellwright Docker
# bridge (default: br-bellwright):
#   1. Pre-DNAT ingress guard (priority -150): drops invalid/IPv6/unauthorized
#      non-LAN private sources targeting Bellwright UDP ports before Docker DNAT,
#      allows @allowed_lan_ipv4, supports optional WAN IP allowlisting
#      (BELLWRIGHT_ALLOWED_WAN_IPV4), and rate-limits new WAN UDP flows per IP.
#   2. Cross-bridge & lateral-movement isolation: blocks non-DNAT cross-bridge
#      forwarding into br-bellwright, drops container-initiated traffic to host
#      services (input) and all private/LAN/CGNAT/ULA/IPv6 networks (forward),
#      while permitting established/related return traffic for authorized clients.
#   3. Scoped public WAN allowlist: permits only required SteamCMD, Steam
#      Dedicated Server / SDR, and Epic Online Services (EOS) outbound ports
#      (TCP {80, 443, 27015-27050}, UDP {443, 3478, 4380, 27000-27200}); drops
#      direct DNS (53/853), SMTP, SSH, and all other outbound WAN ports.
#
# Optional root-owned override file (mode 0600 root:root):
#   /etc/default/bellwright-egress-guard
# Example overrides:
#   BELLWRIGHT_ALLOWED_LAN_IPV4="192.168.0.0/16"
#   BELLWRIGHT_ALLOWED_WAN_IPV4="198.51.100.25/32, 203.0.113.0/24"  # or "none" for LAN-only
#
# Pair with contrib/systemd/bellwright-egress-guard.service for boot persistence.
set -Eeuo pipefail
export LC_ALL=C
umask 077

OVERRIDE_FILE="/etc/default/bellwright-egress-guard"
if [[ -f "${OVERRIDE_FILE}" && ! -L "${OVERRIDE_FILE}" ]]; then
  owner_mode="$(stat -c '%u:%g:%a' "${OVERRIDE_FILE}")"
  IFS=':' read -r f_uid f_gid f_mode <<< "${owner_mode}"
  if [[ "${f_uid}" != "0" || "${f_gid}" != "0" ]]; then
    echo "ERROR: ${OVERRIDE_FILE} must be owned by root:root (found ${f_uid}:${f_gid})" >&2
    exit 1
  fi
  if (( (8#${f_mode} & 0022) != 0 )); then
    echo "ERROR: ${OVERRIDE_FILE} must not be group/world writable (mode ${f_mode})" >&2
    exit 1
  fi
  # shellcheck disable=SC1090
  source "${OVERRIDE_FILE}"
fi

TABLE="bellwright_egress_guard"
BRIDGE_NAME="${BELLWRIGHT_BRIDGE_NAME:-br-bellwright}"
GAME_PORT="${GAME_PORT:-7850}"
QUERY_PORT="${QUERY_PORT:-27165}"
PING_PORT="${PING_PORT:-27265}"
BELLWRIGHT_ALLOWED_LAN_IPV4="${BELLWRIGHT_ALLOWED_LAN_IPV4:-192.168.0.0/16, 10.0.0.0/8, 172.16.0.0/12}"
BELLWRIGHT_ALLOWED_WAN_IPV4="${BELLWRIGHT_ALLOWED_WAN_IPV4:-}"

if ! [[ "${BRIDGE_NAME}" =~ ^[a-zA-Z0-9_-]{1,15}$ ]]; then
  echo "ERROR: Invalid BELLWRIGHT_BRIDGE_NAME '${BRIDGE_NAME}' (must be 1-15 chars [a-zA-Z0-9_-])" >&2
  exit 1
fi

validate_port() {
  local name="$1" val="$2"
  if ! [[ "${val}" =~ ^[1-9][0-9]{0,4}$ ]] || (( val > 65535 )); then
    echo "ERROR: Invalid ${name} '${val}'" >&2
    exit 1
  fi
}

validate_port "GAME_PORT" "${GAME_PORT}"
validate_port "QUERY_PORT" "${QUERY_PORT}"
validate_port "PING_PORT" "${PING_PORT}"

format_ipv4_elements() {
  local raw="$1"
  local label="$2"
  local -a cleaned=()
  local item
  IFS=',' read -ra items <<< "${raw}"
  for item in "${items[@]}"; do
    item="${item#"${item%%[![:space:]]*}"}"
    item="${item%"${item##*[![:space:]]}"}"
    [[ -n "${item}" ]] || continue
    if ! [[ "${item}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/([0-9]|[12][0-9]|3[0-2]))?$ ]]; then
      echo "ERROR: Invalid IPv4/CIDR entry '${item}' in ${label}" >&2
      exit 1
    fi
    cleaned+=("${item}")
  done
  if (( ${#cleaned[@]} == 0 )); then
    echo "ERROR: ${label} must contain at least one valid IPv4/CIDR entry" >&2
    exit 1
  fi
  local IFS=', '
  printf '%s' "${cleaned[*]}"
}

ALLOWED_LAN_ELEMENTS="$(format_ipv4_elements "${BELLWRIGHT_ALLOWED_LAN_IPV4}" "BELLWRIGHT_ALLOWED_LAN_IPV4")"

WAN_SET_BLOCK=""
WAN_RULE_BLOCK=""
WAN_MODE="ratelimit"
if [[ -n "${BELLWRIGHT_ALLOWED_WAN_IPV4}" ]]; then
  if [[ "${BELLWRIGHT_ALLOWED_WAN_IPV4,,}" == "none" ]]; then
    WAN_RULE_BLOCK="    counter drop"
    WAN_MODE="lan-only"
  else
    ALLOWED_WAN_ELEMENTS="$(format_ipv4_elements "${BELLWRIGHT_ALLOWED_WAN_IPV4}" "BELLWRIGHT_ALLOWED_WAN_IPV4")"
    WAN_SET_BLOCK=$(cat <<EOF
  set allowed_wan_ipv4 {
    type ipv4_addr
    flags interval
    auto-merge
    elements = { ${ALLOWED_WAN_ELEMENTS} }
  }
EOF
)
    WAN_RULE_BLOCK="    ip saddr != @allowed_wan_ipv4 counter drop"
    WAN_MODE="wan-allowlist+ratelimit"
  fi
fi

command -v nft >/dev/null 2>&1 || { echo "ERROR: nft binary not found" >&2; exit 1; }

rules="$(mktemp)"
trap 'rm -f "$rules"' EXIT

if nft list table inet "${TABLE}" >/dev/null 2>&1; then
  printf 'delete table inet %s\n' "${TABLE}" > "${rules}"
fi

cat >> "${rules}" <<NFT
table inet ${TABLE} {
  set private_ipv4 {
    type ipv4_addr
    flags interval
    elements = {
      0.0.0.0/8,
      10.0.0.0/8,
      100.64.0.0/10,
      127.0.0.0/8,
      169.254.0.0/16,
      172.16.0.0/12,
      192.0.0.0/24,
      192.168.0.0/16,
      198.18.0.0/15,
      224.0.0.0/4,
      240.0.0.0/4
    }
  }

  set allowed_lan_ipv4 {
    type ipv4_addr
    flags interval
    auto-merge
    elements = { ${ALLOWED_LAN_ELEMENTS} }
  }

${WAN_SET_BLOCK}

  set wan_udp_ratelimit {
    type ipv4_addr
    size 65535
    flags dynamic,timeout
    timeout 1m
  }

  chain prerouting {
    type filter hook prerouting priority -150; policy accept;
    iifname "lo" accept
    iifname "${BRIDGE_NAME}" accept
    fib daddr type local udp dport { ${GAME_PORT}, ${QUERY_PORT}, ${PING_PORT} } jump ingress_guard
  }

  chain ingress_guard {
    ct state invalid counter drop
    ct state established,related accept
    meta nfproto ipv6 counter drop
    ip saddr @allowed_lan_ipv4 accept
    ip saddr @private_ipv4 counter drop
${WAN_RULE_BLOCK}
    ct state new update @wan_udp_ratelimit { ip saddr limit rate 120/minute burst 240 packets } accept
    counter drop
  }

  chain input {
    type filter hook input priority -10; policy accept;
    iifname "${BRIDGE_NAME}" ct state established,related accept
    iifname "${BRIDGE_NAME}" counter drop
  }

  chain forward {
    type filter hook forward priority -10; policy accept;
    iifname "${BRIDGE_NAME}" oifname "${BRIDGE_NAME}" accept
    iifname "${BRIDGE_NAME}" ct state established,related accept
    oifname "${BRIDGE_NAME}" ct state established,related accept
    oifname "${BRIDGE_NAME}" ct status dnat udp dport { ${GAME_PORT}, ${QUERY_PORT}, ${PING_PORT} } accept
    oifname "${BRIDGE_NAME}" counter drop
    iifname "${BRIDGE_NAME}" ip daddr @private_ipv4 counter drop
    iifname "${BRIDGE_NAME}" meta nfproto ipv6 counter drop
    iifname "${BRIDGE_NAME}" tcp dport { 80, 443, 27015-27050 } accept
    iifname "${BRIDGE_NAME}" udp dport { 443, 3478, 4380, 27000-27200 } accept
    iifname "${BRIDGE_NAME}" counter drop
  }
}
NFT

nft -c -f "${rules}"
nft -f "${rules}"
echo "PASS: ${TABLE} active (bridge=${BRIDGE_NAME}, ports=udp/{${GAME_PORT},${QUERY_PORT},${PING_PORT}}, wan-ingress=${WAN_MODE}, wan-allow=tcp/{80,443,27015-27050}+udp/{443,3478,4380,27000-27200}, host/LAN/L2/IPv6 isolated)"
