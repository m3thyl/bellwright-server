# Contributing

Contributions, bug reports, and pull requests are welcome.

## Guidelines

1. **Keep the image hardened and portable:**
   - Do not add `root` runtime requirements, `gosu`/`sudo`, `privileged: true`, `cap_add`, or `network_mode: host`.
   - Maintain compatibility with `read_only: true`, `cap_drop: [ALL]`, `no-new-privileges:true`, and arbitrary non-root `--user <uid>:<gid>` (such as `1000:1000`, `1025:1025`, and Unraid `99:100`).
   - Do not commit secrets, personal identifiers, local `/home/<user>` paths, internal hostnames, or non-RFC5737 host IPs.
   - Use portable `bash` code fences in Markdown documentation.

2. **Validate locally before opening a PR:**
   ```bash
   # Run offline source, OpSec, Compose, and ShellCheck validations
   ./scripts/validate-source.sh

   # Validate Compose interpolation
   docker compose config -q

   # Build and smoke-test across multiple non-root UIDs
   docker build -t ghcr.io/m3thyl/bellwright-server:dev ./image
   for uid_gid in 1000:1000 1025:1025 99:100; do
     docker run --rm --read-only --cap-drop ALL \
       --security-opt no-new-privileges:true \
       --tmpfs /tmp:rw,noexec,nosuid,nodev,size=256m \
       --user "${uid_gid}" -e DEBUG=exit \
       ghcr.io/m3thyl/bellwright-server:dev
   done
   ```

3. **CI checks:** All pull requests must pass [ci.yml](.github/workflows/ci.yml) (`validate-source.sh --require-shellcheck`, multi-UID hardened smoke tests, and Trivy vulnerability scan).
