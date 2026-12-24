#!/usr/bin/env bash
# RackRef Vhost Agent one-click installer.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent/install.sh | sudo bash -s -- \
#     --token <agent-token> [--bind 0.0.0.0:18443] [--sites-per-cell 10]
set -euo pipefail

DEFAULT_REPO_BASE="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent"
DEFAULT_BINARY_URL="${DEFAULT_REPO_BASE}/rackref-vhost-agent-linux-x86_64"
DEFAULT_SHA256_URL="${DEFAULT_REPO_BASE}/rackref-vhost-agent-linux-x86_64.sha256"

TOKEN="${RACKREF_AGENT_TOKEN:-}"
BIND_ADDR="${RACKREF_AGENT_BIND:-0.0.0.0:18443}"
ROOT_DIR="${RACKREF_AGENT_ROOT:-/var/www}"
ETC_DIR="${RACKREF_AGENT_ETC_ROOT:-/etc/rackref-vhost}"
STATE_FILE="${RACKREF_AGENT_STATE_FILE:-/var/lib/rackref-vhost/state.json}"
SITES_PER_CELL="${RACKREF_AGENT_SITES_PER_CELL:-10}"
PODMAN_IMAGE="${RACKREF_AGENT_PODMAN_IMAGE:-}"
BINARY_URL="$DEFAULT_BINARY_URL"
SHA256_URL="$DEFAULT_SHA256_URL"
SHA256=""
BINARY_PATH="/usr/local/bin/rackref-vhost-agent"
SERVICE_NAME="rackref-vhost-agent"
DRY_RUN="false"
NO_SYSTEMD=0

usage() {
  cat <<'EOF'
RackRef Vhost Agent installer

Required:
  --token TOKEN          Shared secret for RackRef Core <-> Agent auth

Optional:
  --bind ADDR            Listen address (default: 0.0.0.0:18443)
  --root DIR             ISPConfig-style sites root (default: /var/www)
  --etc-dir DIR          Config root directory (default: /etc/rackref-vhost)
  --state-file PATH      Agent state JSON path (default: /var/lib/rackref-vhost/state.json)
  --sites-per-cell N     Max sites per shared Podman cell (default: 10)
  --podman-image IMAGE   Override default Podman runtime image
  --binary-url URL       Override agent binary download URL
  --sha256 HEX           Expected SHA-256 checksum (skips .sha256 fetch)
  --dry-run              Run agent in sandbox dry-run mode
  --no-systemd           Start with nohup instead of systemd
  -h, --help             Show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --token) TOKEN="${2:-}"; shift 2 ;;
    --token=*) TOKEN="${1#*=}"; shift ;;
    --bind) BIND_ADDR="${2:-}"; shift 2 ;;
    --bind=*) BIND_ADDR="${1#*=}"; shift ;;
    --root) ROOT_DIR="${2:-}"; shift 2 ;;
    --root=*) ROOT_DIR="${1#*=}"; shift ;;
    --etc-dir) ETC_DIR="${2:-}"; shift 2 ;;
    --etc-dir=*) ETC_DIR="${1#*=}"; shift ;;
    --state-file) STATE_FILE="${2:-}"; shift 2 ;;
    --state-file=*) STATE_FILE="${1#*=}"; shift ;;
    --sites-per-cell) SITES_PER_CELL="${2:-}"; shift 2 ;;
    --sites-per-cell=*) SITES_PER_CELL="${1#*=}"; shift ;;
    --podman-image) PODMAN_IMAGE="${2:-}"; shift 2 ;;
    --podman-image=*) PODMAN_IMAGE="${1#*=}"; shift ;;
    --binary-url) BINARY_URL="${2:-}"; shift 2 ;;
    --binary-url=*) BINARY_URL="${1#*=}"; shift ;;
    --sha256) SHA256="${2:-}"; shift 2 ;;
    --sha256=*) SHA256="${1#*=}"; shift ;;
    --dry-run) DRY_RUN="true"; shift ;;
    --no-systemd) NO_SYSTEMD=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -z "$TOKEN" ]; then
  echo "Error: --token is required" >&2
  exit 2
fi

case "$SITES_PER_CELL" in
  ''|*[!0-9]*) echo "Error: invalid --sites-per-cell value: $SITES_PER_CELL" >&2; exit 2 ;;
esac
if [ "$SITES_PER_CELL" -lt 1 ] || [ "$SITES_PER_CELL" -gt 200 ]; then
  echo "Error: --sites-per-cell must be between 1 and 200" >&2
  exit 2
fi

ARCH="$(uname -m)"
if [ "$ARCH" != "x86_64" ] && [ "$ARCH" != "amd64" ]; then
  echo "Error: unsupported architecture '$ARCH' (only x86_64 prebuilt binary is published)" >&2
  exit 1
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "Error: curl is required" >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BIN_TMP="${TMP_DIR}/rackref-vhost-agent"
echo "[1/5] Downloading rackref-vhost-agent from ${BINARY_URL} ..."
curl -fsSL --retry 3 --connect-timeout 10 -o "$BIN_TMP" "$BINARY_URL"

if [ -z "$SHA256" ] && [ "$BINARY_URL" = "$DEFAULT_BINARY_URL" ]; then
  SHA256="$(curl -fsSL --retry 3 --connect-timeout 10 "$SHA256_URL" | awk '{print $1}' | tr -d '[:space:]')"
fi

if [ -n "$SHA256" ]; then
  echo "[2/5] Verifying SHA-256 checksum ..."
  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_SHA="$(sha256sum "$BIN_TMP" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    ACTUAL_SHA="$(shasum -a 256 "$BIN_TMP" | awk '{print $1}')"
  else
    echo "Error: sha256sum or shasum is required for checksum verification" >&2
    exit 1
  fi
  if [ "$ACTUAL_SHA" != "$SHA256" ]; then
    echo "Error: SHA-256 mismatch (expected ${SHA256}, got ${ACTUAL_SHA})" >&2
    exit 1
  fi
else
  echo "[2/5] Skipping checksum verification (no --sha256 supplied)"
fi

echo "[3/5] Installing binary and directories ..."
install -d -m 0755 "$(dirname "$BINARY_PATH")" "$ETC_DIR" "$(dirname "$STATE_FILE")" "${ROOT_DIR}/clients"
install -m 0755 "$BIN_TMP" "$BINARY_PATH"

ENV_FILE="${ETC_DIR}/agent.env"
umask 077
cat > "$ENV_FILE" <<EOF
RACKREF_AGENT_BIND=${BIND_ADDR}
RACKREF_AGENT_TOKEN=${TOKEN}
RACKREF_AGENT_ROOT=${ROOT_DIR}
RACKREF_AGENT_ETC_ROOT=${ETC_DIR}
RACKREF_AGENT_STATE_FILE=${STATE_FILE}
RACKREF_AGENT_SITES_PER_CELL=${SITES_PER_CELL}
RACKREF_AGENT_DRY_RUN=${DRY_RUN}
EOF
if [ -n "$PODMAN_IMAGE" ]; then
  echo "RACKREF_AGENT_PODMAN_IMAGE=${PODMAN_IMAGE}" >> "$ENV_FILE"
fi
chmod 0600 "$ENV_FILE"

echo "[4/5] Configuring service ..."
if [ "$NO_SYSTEMD" -eq 0 ] && command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
  cat > "$UNIT_FILE" <<EOF
[Unit]
Description=RackRef Virtual Hosting Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${ENV_FILE}
ExecStart=${BINARY_PATH}
Restart=always
RestartSec=3
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "${SERVICE_NAME}.service"
else
  echo "systemd unavailable or --no-systemd set; starting via nohup ..."
  LOG_FILE="$(dirname "$STATE_FILE")/agent.log"
  PID_FILE="$(dirname "$STATE_FILE")/agent.pid"
  if [ -f "$PID_FILE" ]; then
    OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null; then
      kill "$OLD_PID" 2>/dev/null || true
      sleep 1
    fi
  fi
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
  nohup "$BINARY_PATH" > "$LOG_FILE" 2>&1 &
  echo $! > "$PID_FILE"
fi

PORT="${BIND_ADDR##*:}"
HEALTH_URL="http://127.0.0.1:${PORT}/v1/health"
echo "[5/5] Checking health at ${HEALTH_URL} ..."
for _ in $(seq 1 10); do
  if curl -fsS -m 2 "$HEALTH_URL" >/dev/null 2>&1; then
    echo "OK: rackref-vhost-agent is running on ${BIND_ADDR}"
    exit 0
  fi
  sleep 0.5
done

echo "Warning: service started, but health check at ${HEALTH_URL} did not respond in time." >&2
exit 0
