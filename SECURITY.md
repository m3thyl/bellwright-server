# Security Policy

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Report vulnerabilities privately through GitHub Security Advisories:
- [Open a Private Vulnerability Report](https://github.com/m3thyl/bellwright-server/security/advisories/new)

Include the affected image tag or commit SHA, reproduction steps, and any relevant sanitized logs.

## Container Security Model

- **Non-Root & Arbitrary `--user` Support:** Runs as non-root (`1000:1000` by default) and supports any arbitrary runtime `--user <uid>:<gid>` (e.g., `1025:1025`, Unraid `99:100`) without requiring `root`, `sudo`, or `gosu`.
- **Immutable Root Filesystem:** Designed for `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, and a `noexec,nosuid,nodev` `/tmp` `tmpfs`.
- **Build-Time Hardening:** Base image pinned by `@sha256` digest on Debian 13 (`trixie`); all SUID/SGID bits and Linux file capabilities are stripped at build time; weekly automated rebuilds pull Debian security updates.
- **Fail-Closed Password & Loopback Admin Socket:** `REQUIRE_SERVER_PASSWORD=1` refuses to boot without a configured join password (`SERVER_PASSWORD_FILE` recommended; `SERVER_PASSWORD` fallback redacted everywhere). The Mist admin socket (`27900/tcp`) binds strictly to container loopback `127.0.0.1` with an ephemeral 256-bit secret in `0600` `/tmp/mist_admin_secret` (never logged or published).
- **Optional Host Isolation:** See [contrib/nftables/bellwright-egress-guard.sh](contrib/nftables/bellwright-egress-guard.sh) for optional host-level `nftables` lateral-movement and WAN-egress allowlisting.
