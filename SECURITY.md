# Security Policy

## Reporting a Vulnerability

Please **do not** open a public GitHub issue for security vulnerabilities.

Report vulnerabilities privately through GitHub Security Advisories:
- [Open a Private Vulnerability Report](https://github.com/m3thyl/bellwright-server/security/advisories/new)

Include the affected image tag or commit SHA, reproduction steps, and any relevant sanitized logs.

## Container Security Model

- **Non-Root & Arbitrary `--user` Support:** Runs as non-root (`1000:1000` by default) and supports any arbitrary runtime `--user <uid>:<gid>` (e.g., `1025:1025`, Unraid `99:100`, TrueNAS `568:568`) without requiring `root`, `sudo`, or `gosu`.
- **Immutable Runtime:** Designed for `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, a `noexec,nosuid,nodev` `/tmp` `tmpfs`, and bounded memory and PID limits (`16G` / `512`).
- **Supply-Chain & Build-Time Hardening:**
  - Base image pinned by `@sha256` digest on Debian 13 (`trixie`); pure 64-bit Wine 11.0 (`wine-stable-amd64`) verified against a SHA-256-pinned WineHQ signing key (zero `i386`/`wine32`, zero `Xvfb`).
  - All SUID/SGID bits and Linux file capabilities are stripped at build time.
  - All GitHub Actions are pinned to 40-character commit SHAs; CI runs Trivy vulnerability scanning, and published GHCR images include OCI build provenance and SBOM attestations with weekly security rebuilds.
- **Secret Hygiene & Loopback Admin Boundary:**
  - `REQUIRE_SERVER_PASSWORD=1` fails closed without a configured join password. File-backed `0600` secrets (`SERVER_PASSWORD_FILE`, `STEAM_BETA_PASSWORD_FILE`, `WEBHOOK_URL_FILE`) are recommended; environment fallbacks (`SERVER_PASSWORD`, `WEBHOOK_URL`) are redacted from all logs/diagnostics and `unset` before launching child processes. Passing `-ServerPassword` in `EXTRA_SERVER_ARGS` is rejected.
  - The Mist admin socket (`27900/tcp`) binds strictly to container loopback `127.0.0.1` with an ephemeral 256-bit secret in `0600` `/tmp/mist_admin_secret` (never logged or published).
- **Optional Host Isolation:** See [contrib/nftables/bellwright-egress-guard.sh](contrib/nftables/bellwright-egress-guard.sh) for optional host-level `nftables` ingress rate-limiting, lateral-movement blocking, and WAN-egress allowlisting.
