#!/usr/bin/env bash
# RackRef Container Agent (k3s) one-click installer.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/container-agent/install.sh | sudo bash -s -- \
#     --token <agent-token> [--bind 0.0.0.0:18453] [--grpc-bind 0.0.0.0:18454] [--port-range 20000-32767] [--gc-threshold 70]
set -euo pipefail

DEFAULT_REPO_BASE="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/container-agent"
TOKEN="${RACKREF_CONTAINER_TOKEN:-}"
BIND_ADDR="${RACKREF_CONTAINER_BIND:-0.0.0.0:18453}"
GRPC_BIND_ADDR="${RACKREF_CONTAINER_GRPC_BIND:-0.0.0.0:18454}"
PORT_RANGE="${RACKREF_CONTAINER_PORT_RANGE:-20000-32767}"
GC_THRESHOLD="${RACKREF_CONTAINER_GC_HIGH_PCT:-70}"
GC_LOW_THRESHOLD="${RACKREF_CONTAINER_GC_LOW_PCT:-50}"
RELEASE_BASE_URL="${RACKREF_CONTAINER_RELEASE_BASE_URL:-$DEFAULT_REPO_BASE}"
INSTALL_DIR="/usr/local/bin"
SERVICE_NAME="rackref-container-agent"
DRY_RUN="false"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --token) TOKEN="${2:-}"; shift 2 ;;
    --token=*) TOKEN="${1#*=}"; shift ;;
    --bind) BIND_ADDR="${2:-}"; shift 2 ;;
    --bind=*) BIND_ADDR="${1#*=}"; shift ;;
    --grpc-bind) GRPC_BIND_ADDR="${2:-}"; shift 2 ;;
    --grpc-bind=*) GRPC_BIND_ADDR="${1#*=}"; shift ;;
    --port-range) PORT_RANGE="${2:-}"; shift 2 ;;
    --port-range=*) PORT_RANGE="${1#*=}"; shift ;;
    --gc-threshold) GC_THRESHOLD="${2:-}"; shift 2 ;;
    --gc-threshold=*) GC_THRESHOLD="${1#*=}"; shift ;;
    --release-base-url) RELEASE_BASE_URL="${2:-}"; shift 2 ;;
    --release-base-url=*) RELEASE_BASE_URL="${1#*=}"; shift ;;
    --dry-run) DRY_RUN="true"; shift ;;
    *) shift ;;
  esac
done

if [ -z "$TOKEN" ]; then
  echo "ERROR: --token is required" >&2
  exit 1
fi

PORT_START="${PORT_RANGE%-*}"
PORT_END="${PORT_RANGE#*-}"
if [ "$GC_LOW_THRESHOLD" -ge "$GC_THRESHOLD" ]; then
  GC_LOW_THRESHOLD="$((GC_THRESHOLD - 10))"
fi
if [ "$GC_LOW_THRESHOLD" -lt 20 ]; then
  GC_LOW_THRESHOLD=20
fi

# 1. Enforce docker.1ms.run mirror in k3s registries.yaml
mkdir -p /etc/rancher/k3s /etc/rackref-container /var/lib/rackref-container
cat >/etc/rancher/k3s/registries.yaml <<'EOF'
mirrors:
  docker.io:
    endpoint:
      - "https://docker.1ms.run"
  docker.1ms.run:
    endpoint:
      - "https://docker.1ms.run"
EOF

# 2. Install k3s with aggressive image GC and configured NodePort range
if [ "$DRY_RUN" != "true" ] && ! command -v k3s >/dev/null 2>&1; then
  echo "[rackref-container] Installing k3s..."
  INSTALL_K3S_EXEC="server --service-node-port-range=${PORT_START}-${PORT_END} --kubelet-arg=image-gc-high-threshold=${GC_THRESHOLD} --kubelet-arg=image-gc-low-threshold=${GC_LOW_THRESHOLD}" \
    curl -sfL https://get.k3s.io | sh -
fi

# 3. Download and verify agent binary
BIN_URL="${RELEASE_BASE_URL%/}/rackref-container-agent-linux-x86_64"
SHA_URL="${BIN_URL}.sha256"
TMP_BIN="$(mktemp)"
curl -fsSL "$BIN_URL" -o "$TMP_BIN"
if EXPECTED_SHA="$(curl -fsSL "$SHA_URL" 2>/dev/null | awk '{print $1}')"; then
  if [ -n "$EXPECTED_SHA" ]; then
    GOT_SHA="$(sha256sum "$TMP_BIN" | awk '{print $1}')"
    if [ "$EXPECTED_SHA" != "$GOT_SHA" ]; then
      rm -f "$TMP_BIN"
      echo "ERROR: sha256 mismatch" >&2
      exit 1
    fi
  fi
fi
chmod 755 "$TMP_BIN"
"$TMP_BIN" --version
mv "$TMP_BIN" "${INSTALL_DIR}/rackref-container-agent"

# 4. Write env and systemd unit
cat >/etc/rackref-container/agent.env <<EOF
RACKREF_CONTAINER_TOKEN=${TOKEN}
RACKREF_CONTAINER_BIND=${BIND_ADDR}
RACKREF_CONTAINER_GRPC_BIND=${GRPC_BIND_ADDR}
RACKREF_CONTAINER_PORT_START=${PORT_START}
RACKREF_CONTAINER_PORT_END=${PORT_END}
RACKREF_CONTAINER_GC_HIGH_PCT=${GC_THRESHOLD}
RACKREF_CONTAINER_GC_LOW_PCT=${GC_LOW_THRESHOLD}
RACKREF_CONTAINER_RELEASE_BASE_URL=${RELEASE_BASE_URL}
RACKREF_CONTAINER_DRY_RUN=${DRY_RUN}
EOF
chmod 600 /etc/rackref-container/agent.env

cat >/etc/systemd/system/${SERVICE_NAME}.service <<EOF
[Unit]
Description=RackRef Container Agent (k3s)
After=network-online.target k3s.service
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/etc/rackref-container/agent.env
ExecStart=${INSTALL_DIR}/rackref-container-agent
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}"
echo "[rackref-container] Installed successfully: bind=${BIND_ADDR} grpc=${GRPC_BIND_ADDR} port-range=${PORT_START}-${PORT_END} gc=${GC_THRESHOLD}%"
