#!/usr/bin/env bash
# RackRef Vhost Agent one-click installer.
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent/install.sh | sudo bash -s -- \
#     --token <agent-token> [--bind 0.0.0.0:18443] [--grpc-bind 0.0.0.0:18444] [--sites-per-cell 10]
set -euo pipefail

DEFAULT_REPO_BASE="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/vhost-agent"
DEFAULT_BINARY_URL="${DEFAULT_REPO_BASE}/rackref-vhost-agent-linux-x86_64"
DEFAULT_SHA256_URL="${DEFAULT_REPO_BASE}/rackref-vhost-agent-linux-x86_64.sha256"

TOKEN="${RACKREF_AGENT_TOKEN:-}"
BIND_ADDR="${RACKREF_AGENT_BIND:-0.0.0.0:18443}"
GRPC_BIND_ADDR="${RACKREF_AGENT_GRPC_BIND:-}"
ROOT_DIR="${RACKREF_AGENT_ROOT:-}"
ETC_DIR="${RACKREF_AGENT_ETC_ROOT:-}"
STATE_FILE="${RACKREF_AGENT_STATE_FILE:-}"
INSTALL_DIR="${RACKREF_AGENT_INSTALL_DIR:-}"
SITES_PER_CELL="${RACKREF_AGENT_SITES_PER_CELL:-10}"
PODMAN_IMAGE="${RACKREF_AGENT_PODMAN_IMAGE:-}"
BINARY_URL="$DEFAULT_BINARY_URL"
SHA256_URL="$DEFAULT_SHA256_URL"
SHA256=""
BINARY_FILE=""
PREFER_LOCAL=0
SERVICE_NAME="rackref-vhost-agent"
DRY_RUN="false"
NO_SYSTEMD=0
SKIP_PODMAN_INSTALL=0
NO_AUTO_INIT=0
PHP_STORE_DIR="${RACKREF_PHP_STORE_DIR:-}"
RELEASE_BASE_URL="${RACKREF_AGENT_RELEASE_BASE_URL:-$DEFAULT_REPO_BASE}"
NO_AUTO_UPDATE=0
AUTO_UPDATE_INTERVAL="${RACKREF_AGENT_AUTO_UPDATE_INTERVAL:-3600}"
NO_WAF=0
WAF_HTTP_BIND="${RACKREF_VHOST_WAF_HTTP_BIND:-0.0.0.0:80}"
WAF_HTTPS_BIND="${RACKREF_VHOST_WAF_HTTPS_BIND:-0.0.0.0:443}"

usage() {
  cat <<'EOF'
RackRef Vhost Agent installer

Required:
  --token TOKEN          Shared secret for RackRef Core <-> Agent auth

Optional:
  --bind ADDR            HTTP listen address (default: 0.0.0.0:18443)
  --grpc-bind ADDR       gRPC listen address (default: HTTP port + 1, e.g. 0.0.0.0:18444)
  --root DIR             ISPConfig-style sites root (default: /var/www as root)
  --etc-dir DIR          Config root directory (default: /etc/rackref-vhost as root)
  --state-file PATH      Agent state JSON path (default: /var/lib/rackref-vhost/state.json as root)
  --install-dir DIR      Binary install directory (default: /usr/local/bin as root)
  --service-name NAME    systemd service name (default: rackref-vhost-agent)
  --sites-per-cell N     Max sites per shared Podman cell (default: 10)
  --podman-image IMAGE   Override default Podman runtime image
  --binary-url URL       Override agent binary download URL
  --sha256 HEX           Expected SHA-256 checksum (skips .sha256 fetch)
  --binary-file PATH     Local static binary fallback (used if download fails)
  --local-binary         Use --binary-file directly and skip downloading
  --dry-run              Run agent in sandbox dry-run mode
  --no-systemd           Start with nohup instead of systemd
  --skip-podman-install  Skip auto-installing Podman when no container runtime is found
  --no-auto-init         Disable automatic node initialization on startup
  --php-store-dir DIR    Global read-only PHP store directory (default: /opt/php-store as root)
  --release-base-url URL Override self-update release base URL
  --no-auto-update       Disable periodic agent self-update checks
  --auto-update-interval S Self-update check interval in seconds (default: 3600)
  --no-waf               Disable built-in Pingora WAF proxy layer
  --waf-http-bind ADDR   WAF HTTP listen address (default: 0.0.0.0:80)
  --waf-https-bind ADDR  WAF HTTPS listen address (default: 0.0.0.0:443)
  -h, --help             Show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --token) TOKEN="${2:-}"; shift 2 ;;
    --token=*) TOKEN="${1#*=}"; shift ;;
    --bind) BIND_ADDR="${2:-}"; shift 2 ;;
    --bind=*) BIND_ADDR="${1#*=}"; shift ;;
    --grpc-bind) GRPC_BIND_ADDR="${2:-}"; shift 2 ;;
    --grpc-bind=*) GRPC_BIND_ADDR="${1#*=}"; shift ;;
    --root) ROOT_DIR="${2:-}"; shift 2 ;;
    --root=*) ROOT_DIR="${1#*=}"; shift ;;
    --etc-dir) ETC_DIR="${2:-}"; shift 2 ;;
    --etc-dir=*) ETC_DIR="${1#*=}"; shift ;;
    --state-file) STATE_FILE="${2:-}"; shift 2 ;;
    --state-file=*) STATE_FILE="${1#*=}"; shift ;;
    --install-dir) INSTALL_DIR="${2:-}"; shift 2 ;;
    --install-dir=*) INSTALL_DIR="${1#*=}"; shift ;;
    --service-name) SERVICE_NAME="${2:-}"; shift 2 ;;
    --service-name=*) SERVICE_NAME="${1#*=}"; shift ;;
    --sites-per-cell) SITES_PER_CELL="${2:-}"; shift 2 ;;
    --sites-per-cell=*) SITES_PER_CELL="${1#*=}"; shift ;;
    --podman-image) PODMAN_IMAGE="${2:-}"; shift 2 ;;
    --podman-image=*) PODMAN_IMAGE="${1#*=}"; shift ;;
    --binary-url) BINARY_URL="${2:-}"; shift 2 ;;
    --binary-url=*) BINARY_URL="${1#*=}"; shift ;;
    --sha256) SHA256="${2:-}"; shift 2 ;;
    --sha256=*) SHA256="${1#*=}"; shift ;;
    --binary-file) BINARY_FILE="${2:-}"; shift 2 ;;
    --binary-file=*) BINARY_FILE="${1#*=}"; shift ;;
    --local-binary) PREFER_LOCAL=1; shift ;;
    --dry-run) DRY_RUN="true"; shift ;;
    --no-systemd) NO_SYSTEMD=1; shift ;;
    --skip-podman-install) SKIP_PODMAN_INSTALL=1; shift ;;
    --no-auto-init) NO_AUTO_INIT=1; shift ;;
    --php-store-dir) PHP_STORE_DIR="${2:-}"; shift 2 ;;
    --php-store-dir=*) PHP_STORE_DIR="${1#*=}"; shift ;;
    --release-base-url) RELEASE_BASE_URL="${2:-}"; shift 2 ;;
    --release-base-url=*) RELEASE_BASE_URL="${1#*=}"; shift ;;
    --no-auto-update) NO_AUTO_UPDATE=1; shift ;;
    --auto-update-interval) AUTO_UPDATE_INTERVAL="${2:-}"; shift 2 ;;
    --auto-update-interval=*) AUTO_UPDATE_INTERVAL="${1#*=}"; shift ;;
    --no-waf) NO_WAF=1; shift ;;
    --waf-http-bind) WAF_HTTP_BIND="${2:-}"; shift 2 ;;
    --waf-http-bind=*) WAF_HTTP_BIND="${1#*=}"; shift ;;
    --waf-https-bind) WAF_HTTPS_BIND="${2:-}"; shift 2 ;;
    --waf-https-bind=*) WAF_HTTPS_BIND="${1#*=}"; shift ;;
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

case "$SERVICE_NAME" in
  ''|*[!A-Za-z0-9_.@-]*) echo "Error: invalid --service-name value: $SERVICE_NAME" >&2; exit 2 ;;
esac

ARCH="$(uname -m)"
if [ "$ARCH" != "x86_64" ] && [ "$ARCH" != "amd64" ]; then
  echo "Error: unsupported architecture '$ARCH' (only x86_64 prebuilt binary is published)" >&2
  exit 1
fi

IS_ROOT=0
if [ "$(id -u)" = "0" ]; then
  IS_ROOT=1
fi

if [ -z "$INSTALL_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then INSTALL_DIR="/usr/local/bin"; else INSTALL_DIR="$HOME/.local/bin"; fi
fi
if [ -z "$ETC_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then ETC_DIR="/etc/rackref-vhost"; else ETC_DIR="$HOME/.config/rackref-vhost"; fi
fi
if [ -z "$STATE_FILE" ]; then
  if [ "$IS_ROOT" = "1" ]; then STATE_FILE="/var/lib/rackref-vhost/state.json"; else STATE_FILE="$HOME/.local/state/rackref-vhost/state.json"; fi
fi
if [ -z "$ROOT_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then ROOT_DIR="/var/www"; else ROOT_DIR="$HOME/.local/share/rackref-vhost/www"; fi
fi
if [ -z "$PHP_STORE_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then PHP_STORE_DIR="/opt/php-store"; else PHP_STORE_DIR="$HOME/.local/share/rackref-vhost/php-store"; fi
fi

BINARY_PATH="${INSTALL_DIR}/rackref-vhost-agent"
if [ "$SERVICE_NAME" = "rackref-vhost-agent" ]; then
  ENV_FILE="${ETC_DIR}/agent.env"
else
  ENV_FILE="${ETC_DIR}/${SERVICE_NAME}.env"
fi

env_quote() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\\\$}"
  value="${value//\`/\\\`}"
  printf '"%s"' "$value"
}

assert_unit_safe() {
  local unit="$1"
  local expected_bin="$2"
  if [ ! -f "$unit" ]; then
    return 0
  fi
  local exec_line
  exec_line="$(grep -m1 '^ExecStart=' "$unit" 2>/dev/null || true)"
  if [ -n "$exec_line" ] && [[ "$exec_line" != *"$expected_bin"* ]]; then
    echo "Error: Refusing to overwrite existing systemd unit ${unit} belonging to another service (${exec_line}); pass a different --service-name" >&2
    exit 1
  fi
}

pid_matches_agent() {
  local pid="$1"
  local expected="$2"
  local cmdline=""
  if [ -r "/proc/${pid}/cmdline" ]; then
    cmdline="$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true)"
  else
    cmdline="$(ps -p "$pid" -o args= 2>/dev/null || true)"
  fi
  [[ "$cmdline" == *"$expected"* ]]
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 1
  fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

BIN_TMP="${TMP_DIR}/rackref-vhost-agent"
BIN_SRC=""

if [ "$PREFER_LOCAL" -eq 1 ]; then
  if [ -z "$BINARY_FILE" ] || [ ! -r "$BINARY_FILE" ]; then
    echo "Error: --local-binary requires a readable --binary-file" >&2
    exit 1
  fi
  echo "[1/5] Using locally supplied rackref-vhost-agent binary: ${BINARY_FILE}"
  BIN_SRC="$BINARY_FILE"
  echo "[2/5] Verifying SHA-256 checksum ..."
  if [ -n "$SHA256" ]; then
    ACTUAL_SHA="$(sha256_of "$BIN_SRC" || true)"
    EXPECTED_SHA="$(printf '%s' "$SHA256" | tr 'A-F' 'a-f')"
    if [ -z "$ACTUAL_SHA" ]; then
      echo "Error: sha256sum or shasum is required for checksum verification" >&2
      exit 1
    fi
    if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
      echo "Error: SHA-256 mismatch (expected ${EXPECTED_SHA}, got ${ACTUAL_SHA})" >&2
      exit 1
    fi
  else
    echo "Skipping checksum verification (no --sha256 supplied)"
  fi
else
  if ! command -v curl >/dev/null 2>&1; then
    if [ -n "$BINARY_FILE" ] && [ -r "$BINARY_FILE" ]; then
      echo "[1/5] curl unavailable; using fallback binary ${BINARY_FILE}"
      BIN_SRC="$BINARY_FILE"
    else
      echo "Error: curl is required" >&2
      exit 1
    fi
  else
    echo "[1/5] Downloading rackref-vhost-agent from ${BINARY_URL} ..."
    if curl -fsSL --retry 3 --connect-timeout 10 -o "$BIN_TMP" "$BINARY_URL"; then
      if [ -z "$SHA256" ] && [ "$BINARY_URL" = "$DEFAULT_BINARY_URL" ]; then
        SHA256="$(curl -fsSL --retry 3 --connect-timeout 10 "$SHA256_URL" | awk '{print $1}' | tr -d '[:space:]')"
      fi
      if [ -n "$SHA256" ]; then
        echo "[2/5] Verifying SHA-256 checksum ..."
        ACTUAL_SHA="$(sha256_of "$BIN_TMP" || true)"
        EXPECTED_SHA="$(printf '%s' "$SHA256" | tr 'A-F' 'a-f')"
        if [ -z "$ACTUAL_SHA" ]; then
          echo "Error: sha256sum or shasum is required for checksum verification" >&2
          exit 1
        fi
        if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
          echo "Error: SHA-256 mismatch (expected ${EXPECTED_SHA}, got ${ACTUAL_SHA})" >&2
          exit 1
        fi
      else
        echo "[2/5] Skipping checksum verification (no --sha256 supplied)"
      fi
      BIN_SRC="$BIN_TMP"
    elif [ -n "$BINARY_FILE" ] && [ -r "$BINARY_FILE" ]; then
      echo "[1/5] Download failed; using fallback binary ${BINARY_FILE}"
      BIN_SRC="$BINARY_FILE"
      echo "[2/5] Skipping checksum verification for fallback binary"
    else
      echo "Error: failed to download rackref-vhost-agent and no readable --binary-file supplied" >&2
      exit 1
    fi
  fi
fi

echo "[3/5] Installing binary and directories ..."
install -d -m 0755 "$INSTALL_DIR" "$ETC_DIR" "$(dirname "$STATE_FILE")" "${ROOT_DIR}/clients" "$PHP_STORE_DIR"
install -m 0755 "$BIN_SRC" "${BINARY_PATH}.new"
mv -f "${BINARY_PATH}.new" "$BINARY_PATH"

if [ -z "$GRPC_BIND_ADDR" ]; then
  if [[ "$BIND_ADDR" == \[*\]:* ]]; then
    _p="${BIND_ADDR##*:}"
    _h="${BIND_ADDR%]:*}]"
    if [[ "$_p" =~ ^[0-9]+$ ]] && [ "$_p" -lt 65535 ]; then
      GRPC_BIND_ADDR="${_h}:$((_p + 1))"
    else
      GRPC_BIND_ADDR="0.0.0.0:18444"
    fi
  elif [[ "$BIND_ADDR" == *:* ]]; then
    _p="${BIND_ADDR##*:}"
    _h="${BIND_ADDR%:*}"
    if [[ "$_p" =~ ^[0-9]+$ ]] && [ "$_p" -lt 65535 ]; then
      GRPC_BIND_ADDR="${_h}:$((_p + 1))"
    else
      GRPC_BIND_ADDR="0.0.0.0:18444"
    fi
  else
    GRPC_BIND_ADDR="0.0.0.0:18444"
  fi
fi

AUTO_INIT_ENV="true"
AUTO_INSTALL_PODMAN_ENV="true"
if [ "$NO_AUTO_INIT" -eq 1 ]; then
  AUTO_INIT_ENV="false"
fi
if [ "$SKIP_PODMAN_INSTALL" -eq 1 ] || [ "$DRY_RUN" = "true" ]; then
  AUTO_INSTALL_PODMAN_ENV="false"
fi

if [ "$DRY_RUN" != "true" ]; then
  if command -v podman >/dev/null 2>&1; then
    echo "Detected existing Podman ($(podman --version 2>/dev/null || echo ok)) — reusing container environment."
  elif command -v docker >/dev/null 2>&1; then
    echo "Detected existing Docker ($(docker --version 2>/dev/null || echo ok)) — reusing container environment."
  elif [ "$SKIP_PODMAN_INSTALL" -eq 0 ] && [ "$IS_ROOT" = "1" ]; then
    echo "No container runtime found; attempting to auto-install Podman ..."
    if command -v apt-get >/dev/null 2>&1; then
      apt-get update -y && apt-get install -y podman || echo "Warning: Podman auto-install via apt-get failed." >&2
    elif command -v dnf >/dev/null 2>&1; then
      dnf install -y podman || echo "Warning: Podman auto-install via dnf failed." >&2
    elif command -v yum >/dev/null 2>&1; then
      yum install -y podman || echo "Warning: Podman auto-install via yum failed." >&2
    elif command -v zypper >/dev/null 2>&1; then
      zypper --non-interactive install podman || echo "Warning: Podman auto-install via zypper failed." >&2
    elif command -v apk >/dev/null 2>&1; then
      apk add podman || echo "Warning: Podman auto-install via apk failed." >&2
    else
      echo "Warning: unsupported package manager; please install Podman manually." >&2
    fi
  else
    echo "Info: no container runtime detected; skipping Podman auto-install."
  fi
fi

AUTO_UPDATE_ENV="true"
if [ "$NO_AUTO_UPDATE" -eq 1 ] || [ "$DRY_RUN" = "true" ]; then
  AUTO_UPDATE_ENV="false"
fi

umask 077
{
  printf 'RACKREF_AGENT_BIND=%s\n' "$(env_quote "$BIND_ADDR")"
  printf 'RACKREF_AGENT_GRPC_BIND=%s\n' "$(env_quote "$GRPC_BIND_ADDR")"
  printf 'RACKREF_AGENT_TOKEN=%s\n' "$(env_quote "$TOKEN")"
  printf 'RACKREF_AGENT_ROOT=%s\n' "$(env_quote "$ROOT_DIR")"
  printf 'RACKREF_AGENT_ETC_ROOT=%s\n' "$(env_quote "$ETC_DIR")"
  printf 'RACKREF_AGENT_STATE_FILE=%s\n' "$(env_quote "$STATE_FILE")"
  printf 'RACKREF_PHP_STORE_DIR=%s\n' "$(env_quote "$PHP_STORE_DIR")"
  printf 'RACKREF_AGENT_SERVICE_NAME=%s\n' "$(env_quote "$SERVICE_NAME")"
  printf 'RACKREF_AGENT_BINARY_PATH=%s\n' "$(env_quote "$BINARY_PATH")"
  printf 'RACKREF_AGENT_RELEASE_BASE_URL=%s\n' "$(env_quote "$RELEASE_BASE_URL")"
  printf 'RACKREF_AGENT_AUTO_UPDATE=%s\n' "$AUTO_UPDATE_ENV"
  printf 'RACKREF_AGENT_AUTO_UPDATE_INTERVAL=%s\n' "$AUTO_UPDATE_INTERVAL"
  printf 'RACKREF_AGENT_SITES_PER_CELL=%s\n' "$SITES_PER_CELL"
  printf 'RACKREF_AGENT_DRY_RUN=%s\n' "$DRY_RUN"
  printf 'RACKREF_AGENT_AUTO_INIT=%s\n' "$AUTO_INIT_ENV"
  printf 'RACKREF_AGENT_AUTO_INSTALL_PODMAN=%s\n' "$AUTO_INSTALL_PODMAN_ENV"
  if [ "$NO_WAF" -eq 1 ] || [ "$DRY_RUN" = "true" ]; then
    printf 'RACKREF_VHOST_WAF_ENABLED=false\n'
  else
    printf 'RACKREF_VHOST_WAF_ENABLED=true\n'
    printf 'RACKREF_VHOST_WAF_HTTP_BIND=%s\n' "$(env_quote "$WAF_HTTP_BIND")"
    printf 'RACKREF_VHOST_WAF_HTTPS_BIND=%s\n' "$(env_quote "$WAF_HTTPS_BIND")"
  fi
  if [ -n "$PODMAN_IMAGE" ]; then
    printf 'RACKREF_AGENT_PODMAN_IMAGE=%s\n' "$(env_quote "$PODMAN_IMAGE")"
  fi
} > "$ENV_FILE"
chmod 0600 "$ENV_FILE"
umask 022

stop_pid_if_agent() {
  local pid_file="$1"
  if [ ! -f "$pid_file" ]; then
    return 0
  fi
  local old_pid
  old_pid="$(cat "$pid_file" 2>/dev/null || true)"
  if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
    if pid_matches_agent "$old_pid" "rackref-vhost-agent"; then
      echo "Stopping existing rackref-vhost-agent process (pid ${old_pid}) ..."
      kill "$old_pid" 2>/dev/null || true
      sleep 1
    else
      echo "Warning: ignoring stale PID file ${pid_file} (pid ${old_pid} does not belong to rackref-vhost-agent)" >&2
    fi
  fi
}

start_nohup() {
  local state_dir
  state_dir="$(dirname "$STATE_FILE")"
  local log_file="${state_dir}/${SERVICE_NAME}.log"
  local pid_file="${state_dir}/${SERVICE_NAME}.pid"
  stop_pid_if_agent "$pid_file"
  if [ "$SERVICE_NAME" = "rackref-vhost-agent" ] && [ -f "${state_dir}/agent.pid" ]; then
    stop_pid_if_agent "${state_dir}/agent.pid"
  fi
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
  nohup "$BINARY_PATH" >> "$log_file" 2>&1 &
  local new_pid=$!
  echo "$new_pid" > "$pid_file"
  sleep 1
  if kill -0 "$new_pid" 2>/dev/null; then
    echo "Started rackref-vhost-agent in background (pid ${new_pid}, log ${log_file})"
    return 0
  fi
  echo "Error: rackref-vhost-agent failed to start; recent log output:" >&2
  tail -n 40 "$log_file" >&2 || true
  return 1
}

start_systemd_root() {
  local unit_file="/etc/systemd/system/${SERVICE_NAME}.service"
  assert_unit_safe "$unit_file" "rackref-vhost-agent"
  cat > "$unit_file" <<EOF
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
  chmod 0644 "$unit_file"
  systemctl daemon-reload
  systemctl enable "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
  systemctl restart "${SERVICE_NAME}.service"
  sleep 1
  if systemctl is-active --quiet "${SERVICE_NAME}.service"; then
    echo "systemd service ${SERVICE_NAME}.service is active"
    return 0
  fi
  echo "Error: systemd service ${SERVICE_NAME}.service failed to start:" >&2
  journalctl -u "${SERVICE_NAME}.service" -n 40 --no-pager >&2 || true
  return 1
}

start_systemd_user() {
  local unit_dir="$HOME/.config/systemd/user"
  local unit_file="${unit_dir}/${SERVICE_NAME}.service"
  assert_unit_safe "$unit_file" "rackref-vhost-agent"
  mkdir -p "$unit_dir"
  cat > "$unit_file" <<EOF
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
WantedBy=default.target
EOF
  chmod 0644 "$unit_file"
  systemctl --user daemon-reload >/dev/null 2>&1 || return 1
  systemctl --user enable "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
  systemctl --user restart "${SERVICE_NAME}.service" >/dev/null 2>&1 || return 1
  sleep 1
  systemctl --user is-active --quiet "${SERVICE_NAME}.service"
}

echo "[4/5] Configuring service ..."
if [ "$NO_SYSTEMD" -eq 1 ]; then
  echo "--no-systemd set; starting via nohup ..."
  start_nohup
elif [ "$IS_ROOT" = "1" ]; then
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    start_systemd_root
  else
    echo "systemd unavailable; starting via nohup ..."
    start_nohup
  fi
else
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && systemctl --user show-environment >/dev/null 2>&1; then
    if start_systemd_user; then
      echo "systemd user service ${SERVICE_NAME}.service is active"
    else
      echo "systemd user service unavailable; falling back to nohup ..."
      start_nohup
    fi
  else
    echo "systemd user session unavailable; starting via nohup ..."
    start_nohup
  fi
fi

health_url_for_bind() {
  local bind="$1"
  local host port
  if [[ "$bind" == \[*\]:* ]]; then
    port="${bind##*:}"
    host="${bind#\[}"
    host="${host%%\]:*}"
    if [ "$host" = "::" ]; then
      host="::1"
    fi
    printf 'http://[%s]:%s/v1/health' "$host" "$port"
  else
    port="${bind##*:}"
    host="${bind%:*}"
    if [ -z "$host" ] || [ "$host" = "0.0.0.0" ] || [ "$host" = "$bind" ]; then
      host="127.0.0.1"
    fi
    printf 'http://%s:%s/v1/health' "$host" "$port"
  fi
}

HEALTH_URL="$(health_url_for_bind "$BIND_ADDR")"
echo "[5/5] Checking health at ${HEALTH_URL} ..."
if command -v curl >/dev/null 2>&1; then
  for _ in $(seq 1 10); do
    if curl -fsS --noproxy '*' -g -m 2 "$HEALTH_URL" >/dev/null 2>&1; then
      echo "OK: rackref-vhost-agent is running (http=${BIND_ADDR}, grpc=${GRPC_BIND_ADDR}, e2ee=v1)"
      exit 0
    fi
    sleep 0.5
  done
  echo "Warning: service started, but health check at ${HEALTH_URL} did not respond in time." >&2
else
  echo "Warning: curl not installed; skipping health check at ${HEALTH_URL}." >&2
fi
exit 0
