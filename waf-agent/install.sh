#!/usr/bin/env bash
# RackRef WAF Agent (Pingora) one-click installer.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/waf-agent/install.sh | sudo bash -s -- \
#     --token <agent-token> [--bind 0.0.0.0:18463] [--grpc-bind 0.0.0.0:18464] [--http-bind 0.0.0.0:80] [--https-bind 0.0.0.0:443]
set -euo pipefail

DEFAULT_REPO_BASE="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/waf-agent"
TOKEN="${RACKREF_WAF_TOKEN:-}"
BIND_ADDR="${RACKREF_WAF_BIND:-0.0.0.0:18463}"
GRPC_BIND_ADDR="${RACKREF_WAF_GRPC_BIND:-0.0.0.0:18464}"
HTTP_BIND="${RACKREF_WAF_HTTP_BIND:-0.0.0.0:80}"
HTTPS_BIND="${RACKREF_WAF_HTTPS_BIND:-0.0.0.0:443}"
PROXY_THREADS="${RACKREF_WAF_PROXY_THREADS:-0}"
RELEASE_BASE_URL="${RACKREF_WAF_RELEASE_BASE_URL:-$DEFAULT_REPO_BASE}"
INSTALL_DIR="/usr/local/bin"
SERVICE_NAME="rackref-waf-agent"
DRY_RUN="false"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --token) TOKEN="${2:-}"; shift 2 ;;
    --token=*) TOKEN="${1#*=}"; shift ;;
    --bind) BIND_ADDR="${2:-}"; shift 2 ;;
    --bind=*) BIND_ADDR="${1#*=}"; shift ;;
    --grpc-bind) GRPC_BIND_ADDR="${2:-}"; shift 2 ;;
    --grpc-bind=*) GRPC_BIND_ADDR="${1#*=}"; shift ;;
    --http-bind) HTTP_BIND="${2:-}"; shift 2 ;;
    --http-bind=*) HTTP_BIND="${1#*=}"; shift ;;
    --https-bind) HTTPS_BIND="${2:-}"; shift 2 ;;
    --https-bind=*) HTTPS_BIND="${1#*=}"; shift ;;
    --threads) PROXY_THREADS="${2:-}"; shift 2 ;;
    --threads=*) PROXY_THREADS="${1#*=}"; shift ;;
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

mkdir -p /etc/rackref-waf /var/lib/rackref-waf

BIN_URL="${RELEASE_BASE_URL%/}/rackref-waf-agent-linux-x86_64"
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
mv "$TMP_BIN" "${INSTALL_DIR}/rackref-waf-agent"

cat >/etc/rackref-waf/agent.env <<EOF
RACKREF_WAF_TOKEN=${TOKEN}
RACKREF_WAF_BIND=${BIND_ADDR}
RACKREF_WAF_GRPC_BIND=${GRPC_BIND_ADDR}
RACKREF_WAF_HTTP_BIND=${HTTP_BIND}
RACKREF_WAF_HTTPS_BIND=${HTTPS_BIND}
RACKREF_WAF_PROXY_THREADS=${PROXY_THREADS}
RACKREF_WAF_STATE_FILE=/var/lib/rackref-waf/state.json
RACKREF_WAF_RELEASE_BASE_URL=${RELEASE_BASE_URL}
RACKREF_WAF_DRY_RUN=${DRY_RUN}
EOF
chmod 600 /etc/rackref-waf/agent.env

cat >/etc/systemd/system/${SERVICE_NAME}.service <<EOF
[Unit]
Description=RackRef WAF Agent (Pingora)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=/etc/rackref-waf/agent.env
ExecStart=${INSTALL_DIR}/rackref-waf-agent
AmbientCapabilities=CAP_NET_BIND_SERVICE
LimitNOFILE=1048576
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now "${SERVICE_NAME}"
echo "[rackref-waf] Installed successfully: bind=${BIND_ADDR} grpc=${GRPC_BIND_ADDR} http=${HTTP_BIND} https=${HTTPS_BIND}"
