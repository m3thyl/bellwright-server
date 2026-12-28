#!/usr/bin/env bash
# Offline source, security, OpSec, Compose/Dockerfile, ShellCheck, and link validator
# for bellwright-server. Uses strictly generic structural rules (zero hardcoded personal data).
set -Eeuo pipefail
export LC_ALL=C

REQUIRE_SHELLCHECK=0
while (( $# > 0 )); do
  case "$1" in
    --require-shellcheck)
      REQUIRE_SHELLCHECK=1
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--require-shellcheck]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option '$1'" >&2
      exit 2
      ;;
  esac
done

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

REQUIRED_FILES=(
  .gitignore
  .dockerignore
  LICENSE
  README.md
  SECURITY.md
  CONTRIBUTING.md
  compose.yaml
  .env.example
  secrets/server_password.example
  image/Dockerfile
  image/entrypoint.sh
  image/healthcheck.sh
  image/bellwright-ctl.sh
  scripts/ctl.sh
  scripts/init-host-dirs.sh
  scripts/bellwright-status.sh
  scripts/validate-source.sh
  contrib/nftables/bellwright-egress-guard.sh
  contrib/backups/backup-bellwright.sh
  contrib/backups/verify-backup.sh
  contrib/systemd/bellwright-server.service
  contrib/systemd/bellwright-egress-guard.service
  contrib/systemd/bellwright-backup.service
  contrib/systemd/bellwright-backup.timer
  contrib/systemd/bellwright-auto-update.service
  contrib/systemd/bellwright-auto-update.timer
  contrib/unraid/bellwright-server.xml
  docs/ADMIN-GUIDE.md
  .github/dependabot.yml
  .github/ISSUE_TEMPLATE/bug_report.yml
  .github/ISSUE_TEMPLATE/feature_request.yml
  .github/ISSUE_TEMPLATE/config.yml
  .github/workflows/ci.yml
  .github/workflows/publish.yml
)

for f in "${REQUIRED_FILES[@]}"; do
  [[ -s "$f" ]] || { echo "ERROR: missing or empty required file: $f" >&2; exit 1; }
done
for keep in game_files/.gitkeep server_data/.gitkeep; do
  [[ -f "$keep" ]] || { echo "ERROR: missing required placeholder file: $keep" >&2; exit 1; }
done
echo "PASS: Required repository structure present."

shopt -s nullglob
SHELL_FILES=(
  image/*.sh
  scripts/*.sh
  contrib/nftables/*.sh
  contrib/backups/*.sh
)
for sh_file in "${SHELL_FILES[@]}"; do
  bash -n "$sh_file"
  [[ -x "$sh_file" ]] || { echo "ERROR: script is not executable: $sh_file" >&2; exit 1; }
done
echo "PASS: Shell syntax (bash -n) and executable permissions (${#SHELL_FILES[@]} scripts)."

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -x "${SHELL_FILES[@]}"
  echo "PASS: ShellCheck passed (${#SHELL_FILES[@]} scripts)."
elif (( REQUIRE_SHELLCHECK == 1 )); then
  echo "ERROR: --require-shellcheck set, but shellcheck is not installed." >&2
  exit 1
else
  echo "NOTE: shellcheck not installed locally; skipping local ShellCheck (enforced in CI)."
fi

python3 - <<'PY'
import pathlib
import re
import sys

try:
    import yaml
except ImportError:
    print("ERROR: PyYAML is required for Compose and workflow validation.", file=sys.stderr)
    sys.exit(1)

root = pathlib.Path(".").resolve()
errors = []

# 1. Validate README.md stays concise (<= 24,000 bytes)
readme_bytes = (root / "README.md").read_bytes()
if len(readme_bytes) > 24000:
    errors.append(f"README.md: size {len(readme_bytes)} bytes exceeds 24,000-byte safety budget")

# 2. Validate Dockerfile invariants
dockerfile_text = (root / "image/Dockerfile").read_text(encoding="utf-8")
if "@sha256:" not in dockerfile_text:
    errors.append("image/Dockerfile: base image must be pinned by @sha256 digest")
if "ARG BELLWRIGHT_UID=1000" not in dockerfile_text or "ARG BELLWRIGHT_GID=1000" not in dockerfile_text:
    errors.append("image/Dockerfile: must declare ARG BELLWRIGHT_UID=1000 and ARG BELLWRIGHT_GID=1000")
if 'test "${BELLWRIGHT_UID}" -gt 0' not in dockerfile_text or 'test "${BELLWRIGHT_GID}" -gt 0' not in dockerfile_text:
    errors.append("image/Dockerfile: must reject UID/GID 0 (root) at build time")
if "USER ${BELLWRIGHT_UID}:${BELLWRIGHT_GID}" not in dockerfile_text:
    errors.append("image/Dockerfile: must switch to non-root USER ${BELLWRIGHT_UID}:${BELLWRIGHT_GID}")
if "/usr/sbin/nologin" not in dockerfile_text or "/tmp/bellwright-home" not in dockerfile_text:
    errors.append("image/Dockerfile: must configure nologin bellwright identity with writable /tmp/bellwright-home")
if "ENV HOME=/tmp/bellwright-home" not in dockerfile_text:
    errors.append("image/Dockerfile: must set ENV HOME=/tmp/bellwright-home for arbitrary non-root exec/run invocations")
if "HEALTHCHECK" not in dockerfile_text or "--start-period=300s" not in dockerfile_text:
    errors.append("image/Dockerfile: missing HEALTHCHECK directive with --start-period=300s")
if "rm -rf /var/lib/apt/lists/*" not in dockerfile_text:
    errors.append("image/Dockerfile: must clean /var/lib/apt/lists/*")
if "jq" not in dockerfile_text or "curl" not in dockerfile_text or "/usr/local/bin/bellwright-ctl" not in dockerfile_text:
    errors.append("image/Dockerfile: must install curl, jq, and /usr/local/bin/bellwright-ctl")
if "wine-stable-amd64" not in dockerfile_text:
    errors.append("image/Dockerfile: must install pure 64-bit wine-stable-amd64")
if "chmod a-s" not in dockerfile_text or "setcap -r" not in dockerfile_text:
    errors.append("image/Dockerfile: must strip SUID/SGID bits and Linux file capabilities at build time")
if "org.opencontainers.image.source" not in dockerfile_text or "org.opencontainers.image.licenses" not in dockerfile_text:
    errors.append("image/Dockerfile: missing required org.opencontainers.image.* OCI labels")
if dockerfile_text.find("apt-get install") > dockerfile_text.find("ARG BELLWRIGHT_UID=1000"):
    errors.append("image/Dockerfile: apt-get install layer must precede ARG BELLWRIGHT_UID to preserve build cache")

health_text = (root / "image/healthcheck.sh").read_text(encoding="utf-8")
for snippet in ("MAX_HEARTBEAT_AGE_MS", "heartbeat_age_ms", "world_ready == true"):
    if snippet not in health_text:
        errors.append(f"image/healthcheck.sh: missing GameThread liveness check {snippet!r}")

# 3. Validate entrypoint.sh & bellwright-ctl.sh invariants
entry_text = (root / "image/entrypoint.sh").read_text(encoding="utf-8")
for snippet in (
    "+app_info_update",
    "+app_info_print",
    "WINEFSYNC",
    ".steamcmd",
    "REQUIRE_SERVER_PASSWORD",
    "SERVER_PASSWORD_FILE",
    "SERVER_PASSWORD",
    "-SteamServer=1",
    "-SteamGSProductName=Bellwright",
    "SAVE_SNAPSHOT_RETENTION",
    "-LogCmds=",
    "StateFlags",
    ".last-preboot.sha256",
    "/sys/fs/cgroup/memory.max",
    "STEAM_BRANCH",
    "STEAMCMD_RETRIES",
    "ShowCrashDialog",
    "UE_INI_OVERRIDES",
    "UE_PERF_THREADS",
    "UE_WORKER_THREADS",
    "GAME_SETTINGS",
    "WORKSHOP_MODS",
    "Mods.staging",
    "modloadorder.json",
    "forceenabledmods.json",
    "STRIP_PDB_SYMBOLS",
    "CPU_MHZ",
    "avx2",
    "manifest_is_structurally_valid",
    ".denied",
    "MAX_HEARTBEAT_AGE_MS",
    "DEBUG",
    "prune_crash_dirs",
    "PUBLIC_IPV6",
    "NET_REVISION",
    "EXTRA_SERVER_ARGS",
    "WEBHOOK_URL_FILE",
    "AUTO_UPDATE_INTERVAL_MINUTES",
    "SETUP_ONLY",
    "sav_is_truncated_or_zeroed",
    "/dev/ntsync",
    "PAUSE_WHEN_EMPTY",
    "-NoPauseWhenEmpty",
):
    if snippet not in entry_text:
        errors.append(f"image/entrypoint.sh: missing required operational guard/feature {snippet!r}")
if 'echo "[entrypoint] MIST_ADMIN_SECRET=' in entry_text:
    errors.append("image/entrypoint.sh: must never print MIST_ADMIN_SECRET to stdout")

ctl_text = (root / "image/bellwright-ctl.sh").read_text(encoding="utf-8")
for snippet in (
    "mist.Cheats.AllowOnDedicatedServer",
    "--exclude='Saved/Config/CrashReportClient'",
    "update-check",
    "--if-empty",
    "api.steamcmd.net",
    "GetPublishedFileDetails",
    "mods)",
    "raw)",
    "reboot)",
    "metrics)",
):
    if snippet not in ctl_text:
        errors.append(f"image/bellwright-ctl.sh: missing required admin/hygiene feature {snippet!r}")

# 4. Validate compose.yaml security and portability invariants
compose_text = (root / "compose.yaml").read_text(encoding="utf-8")
compose = yaml.safe_load(compose_text)
if compose.get("name") != "bellwright":
    errors.append(f"compose.yaml: top-level name must be 'bellwright', got {compose.get('name')!r}")

services = compose.get("services", {})
if set(services.keys()) != {"bellwright"}:
    errors.append(f"compose.yaml: services must be ['bellwright'], got {sorted(services.keys())}")

for forbidden in (
    "privileged: true",
    "network_mode: host",
    "docker.sock",
    "MIST_SERVER_PASSWORD",
    "MIST_ADMIN_SECRET",
    "STEAM_BETA_PASSWORD:",
    "BELLWRIGHT_CPUS",
    "0.0.0.0:",
):
    if forbidden in compose_text:
        errors.append(f"compose.yaml: forbidden pattern '{forbidden}' present")

env_example_text = (root / ".env.example").read_text(encoding="utf-8")
for forbidden_env in ("BELLWRIGHT_CPUS", "MIST_SERVER_PASSWORD", "MIST_ADMIN_SECRET"):
    if forbidden_env in env_example_text:
        errors.append(f".env.example: forbidden key '{forbidden_env}' present")
if "WORKSHOP_MODS" not in compose_text or "WORKSHOP_MODS=" not in env_example_text:
    errors.append("compose.yaml / .env.example: must wire and document WORKSHOP_MODS")

svc = services.get("bellwright", {})
if svc.get("image") != "${BELLWRIGHT_IMAGE:-ghcr.io/m3thyl/bellwright-server:latest}":
    errors.append(f"compose.yaml:bellwright: unexpected image {svc.get('image')!r}")
if svc.get("platform") != "linux/amd64":
    errors.append("compose.yaml:bellwright: must pin platform: linux/amd64")
build_cfg = svc.get("build") or {}
if (build_cfg.get("context") or "") != "./image":
    errors.append("compose.yaml:bellwright: build.context must be isolated to './image'")
build_args = build_cfg.get("args") or {}
if build_args.get("BELLWRIGHT_UID") != "${BELLWRIGHT_UID:-1000}" or build_args.get("BELLWRIGHT_GID") != "${BELLWRIGHT_GID:-1000}":
    errors.append("compose.yaml:bellwright: build.args must default BELLWRIGHT_UID and BELLWRIGHT_GID to 1000")
if svc.get("read_only") is not True:
    errors.append("compose.yaml:bellwright: must enforce 'read_only: true'")
if svc.get("cap_drop") != ["ALL"]:
    errors.append("compose.yaml:bellwright: cap_drop must be ['ALL']")
if svc.get("cap_add"):
    errors.append("compose.yaml:bellwright: must not define cap_add")
if "no-new-privileges:true" not in (svc.get("security_opt") or []):
    errors.append("compose.yaml:bellwright: missing security_opt 'no-new-privileges:true'")
if svc.get("init") is not True:
    errors.append("compose.yaml:bellwright: missing 'init: true'")
if svc.get("user") != "${BELLWRIGHT_UID:-1000}:${BELLWRIGHT_GID:-1000}":
    errors.append("compose.yaml:bellwright: user must be '${BELLWRIGHT_UID:-1000}:${BELLWRIGHT_GID:-1000}'")
log_cfg = svc.get("logging") or {}
if log_cfg.get("driver") != "json-file":
    errors.append("compose.yaml:bellwright: logging driver must be 'json-file'")
for fk in ("cpus", "cpu_quota", "cpuset"):
    if fk in svc:
        errors.append(f"compose.yaml:bellwright: forbidden hard CPU quota key '{fk}'")
limits = (((svc.get("deploy") or {}).get("resources") or {}).get("limits") or {})
if isinstance(limits, dict) and "cpus" in limits:
    errors.append("compose.yaml:bellwright: forbidden deploy.resources.limits.cpus")
if not isinstance(limits, dict) or not limits.get("memory"):
    errors.append("compose.yaml:bellwright: missing deploy.resources.limits.memory")
pids = limits.get("pids") if isinstance(limits, dict) else None
if not isinstance(pids, int) or pids <= 0:
    errors.append("compose.yaml:bellwright: missing positive deploy.resources.limits.pids")

ports = svc.get("ports") or []
expected_prefix = "${BELLWRIGHT_BIND_IP:+${BELLWRIGHT_BIND_IP}:}"
if len(ports) != 3 or not all(str(p).startswith(expected_prefix) and str(p).endswith("/udp") for p in ports):
    errors.append(f"compose.yaml:bellwright: ports must bind 3 UDP ports with optional BELLWRIGHT_BIND_IP prefix, got {ports!r}")
if any("27900" in str(p) for p in ports):
    errors.append("compose.yaml:bellwright: MIST_ADMIN_PORT (27900) must never be published")

# 5. Validate contrib hardening & backup invariants + YAML syntax on workflows
for wf_path in (
    root / ".github/workflows/ci.yml",
    root / ".github/workflows/publish.yml",
    root / ".github/dependabot.yml",
):
    yaml.safe_load(wf_path.read_text(encoding="utf-8"))

publish_text = (root / ".github/workflows/publish.yml").read_text(encoding="utf-8")
if "ghcr.io/m3thyl/bellwright-server" not in publish_text:
    errors.append(".github/workflows/publish.yml: must target ghcr.io/m3thyl/bellwright-server")
for wf_file in sorted((root / ".github/workflows").glob("*.yml")):
    wf_rel = wf_file.relative_to(root).as_posix()
    for line_no, line in enumerate(wf_file.read_text(encoding="utf-8").splitlines(), 1):
        m = re.match(r"^\s*(?:-\s*)?uses:\s*([^\s#]+)", line)
        if m and not re.search(r"@[0-9a-f]{40}$", m.group(1)):
            errors.append(f"{wf_rel}:{line_no}: GitHub Action must be pinned by 40-char commit SHA: {m.group(1)}")

backup_text = (root / "contrib/backups/backup-bellwright.sh").read_text(encoding="utf-8")
for snippet in ("--numeric-owner", "BELLWRIGHT_POST_BACKUP_HEALTH_TIMEOUT", "BELLWRIGHT_SKIP_UNCHANGED_BACKUP", "EXIT INT TERM", "offline --force archive"):
    if snippet not in backup_text:
        errors.append(f"contrib/backups/backup-bellwright.sh: missing required safeguard {snippet!r}")

host_ctl_text = (root / "scripts/ctl.sh").read_text(encoding="utf-8")
for snippet in ("update|reboot)", "parked offline"):
    if snippet not in host_ctl_text:
        errors.append(f"scripts/ctl.sh: missing parked-container safeguard {snippet!r}")

guard_text = (root / "contrib/nftables/bellwright-egress-guard.sh").read_text(encoding="utf-8")
for snippet in ("chain prerouting", "ingress_guard", "ct status dnat", 'iifname "${BRIDGE_NAME}" ip daddr @private_ipv4 counter drop'):
    if snippet not in guard_text:
        errors.append(f"contrib/nftables/bellwright-egress-guard.sh: missing required isolation rule {snippet!r}")

# 6. Generic structural OpSec, secret-leak, code-fence, and Markdown link scan
FORBIDDEN_FILES = {".env", "server_password"}
FORBIDDEN_EXTS = {".key", ".pem", ".crt", ".p12", ".pfx", ".age", ".gpg", ".tar", ".gz", ".zst", ".zip", ".log", ".sav", ".pak", ".exe", ".dll", ".pdb"}
ALLOWED_RFC1918_CIDRS = {"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"}

HOME_PATH_RE = re.compile(r"/home/(?!steam\b)[A-Za-z0-9._-]+")
INTERNAL_DOMAIN_RE = re.compile(
    r"\b[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.(?:lan|local|internal|home\.arpa|localdomain|corp|intranet)\b",
    re.IGNORECASE,
)
ADR_ID_RE = re.compile(r"\b[A-Z]{2,10}-ADR-[0-9]{2,5}\b")
RFC1918_RE = re.compile(
    r"(?<![0-9.])(?:10(?:\.[0-9]{1,3}){3}|172\.(?:1[6-9]|2[0-9]|3[01])(?:\.[0-9]{1,3}){2}|192\.168(?:\.[0-9]{1,3}){2})(?:/[0-9]{1,2})?(?![0-9.])"
)
EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
SECRET_PATTERNS = [
    ("PEM private key", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("Age secret key", re.compile(r"\bAGE-SECRET-KEY-1[0-9A-Z]{20,}\b")),
    ("GitHub token", re.compile(r"\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,})\b")),
    ("Docker Hub PAT", re.compile(r"\bdckr_pat_[A-Za-z0-9_-]{20,}\b")),
    ("AWS access key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b")),
    ("Google OAuth access token", re.compile(r"\bya29\.[0-9A-Za-z_-]{20,}\b")),
    ("JWT token", re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b")),
]
MAC_RE = re.compile(r"(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:])")
EXEMPT_MACS = {"00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff", "aa:bb:cc:dd:ee:ff"}
MD_LINK_RE = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
md_files = []

for path in sorted(root.rglob("*")):
    if ".git" in path.parts or "__pycache__" in path.parts or path.is_dir():
        continue
    rel = path.relative_to(root).as_posix()
    if path.name in FORBIDDEN_FILES or path.suffix in FORBIDDEN_EXTS:
        errors.append(f"{rel}: forbidden runtime/secret file in repository tree")
        continue
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        continue

    if rel != "scripts/validate-source.sh":
        for match in HOME_PATH_RE.finditer(text):
            line_no = text.count("\n", 0, match.start()) + 1
            errors.append(f"{rel}:{line_no}: disallowed local /home/<user> path: {match.group(0)}")
        for match in INTERNAL_DOMAIN_RE.finditer(text):
            line_no = text.count("\n", 0, match.start()) + 1
            errors.append(f"{rel}:{line_no}: disallowed internal domain: {match.group(0)}")
        for match in ADR_ID_RE.finditer(text):
            line_no = text.count("\n", 0, match.start()) + 1
            errors.append(f"{rel}:{line_no}: disallowed internal ADR identifier: {match.group(0)}")
        for match in RFC1918_RE.finditer(text):
            ip_val = match.group(0)
            if ip_val not in ALLOWED_RFC1918_CIDRS:
                line_no = text.count("\n", 0, match.start()) + 1
                errors.append(f"{rel}:{line_no}: disallowed specific RFC1918 IP/subnet (use generic CIDR or RFC 5737): {ip_val}")
        for match in EMAIL_RE.finditer(text):
            email_val = match.group(0)
            if not email_val.lower().endswith("@users.noreply.github.com"):
                line_no = text.count("\n", 0, match.start()) + 1
                errors.append(f"{rel}:{line_no}: disallowed email address in tracked file: {email_val}")
        for label, regex in SECRET_PATTERNS:
            for match in regex.finditer(text):
                line_no = text.count("\n", 0, match.start()) + 1
                errors.append(f"{rel}:{line_no}: forbidden {label} detected")
        for match in MAC_RE.finditer(text):
            mac = match.group(0)
            if (int(mac[:2], 16) & 0x02) == 0 and mac.lower() not in EXEMPT_MACS:
                line_no = text.count("\n", 0, match.start()) + 1
                errors.append(f"{rel}:{line_no}: forbidden non-synthetic MAC address detected")

    if path.suffix == ".md":
        md_files.append(path)
        if re.search(r"^```zsh\b", text, flags=re.MULTILINE):
            errors.append(f"{rel}: use portable ```bash code fences instead of ```zsh")

for md in md_files:
    rel = md.relative_to(root).as_posix()
    text = md.read_text(encoding="utf-8")
    stripped = re.sub(r"```.*?```", "", text, flags=re.DOTALL)
    stripped = re.sub(r"`[^`\n]+`", "", stripped)
    for match in MD_LINK_RE.finditer(stripped):
        target = match.group(1).strip()
        if target.startswith("file://"):
            errors.append(f"{rel}: non-portable file:// Markdown link rejected: {target}")
            continue
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        clean_target = target.split("#", 1)[0]
        if not clean_target:
            continue
        resolved = (md.parent / clean_target).resolve()
        try:
            resolved.relative_to(root)
        except ValueError:
            errors.append(f"{rel}: relative link escapes repository root: {target}")
            continue
        if not resolved.exists():
            errors.append(f"{rel}: broken relative Markdown link: {target}")

if errors:
    for err in errors:
        print(f"ERROR: {err}", file=sys.stderr)
    sys.exit(1)

print(f"PASS: Dockerfile, Compose, workflows, OpSec structural rules, and Markdown links verified ({len(md_files)} docs, README.md={len(readme_bytes)} bytes).")
PY

if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  git --no-pager diff --check
  git --no-pager diff --cached --check
  for secret_path in \
    .env \
    secrets/server_password \
    game_files/BellwrightServer.exe \
    server_data/servers/default/Saved/SaveGames/World_auto.sav \
    backups/bellwright_backup_20261208T000000Z.tar.zst.age
  do
    git check-ignore -q -- "$secret_path" || {
      echo "ERROR: secret/runtime path is not gitignored: $secret_path" >&2
      exit 1
    }
    if git ls-files --error-unmatch -- "$secret_path" >/dev/null 2>&1; then
      echo "ERROR: secret/runtime path is tracked by Git: $secret_path" >&2
      exit 1
    fi
  done
  echo "PASS: Git whitespace check and .gitignore secret/runtime coverage."
fi

echo "PASS: All bellwright-server source validations succeeded."
