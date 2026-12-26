#!/usr/bin/env bash
# RackRef Guest Assistant one-click installer (Linux).
# Usage:
#   curl -fsSL <panel>/install/assistant.sh | sudo bash -s -- \
#     --backend <panel-url> --token <assistant-token> --host-id <id>
set -euo pipefail

DEFAULT_BINARY_URL="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/assistant/rackref-assistant-linux-x86_64"
DEFAULT_SHA256="b4577efab1599fa5523576caf1750e107b56da4d98e62a96e47270eab7c21df9"
case "$DEFAULT_BINARY_URL" in
  __DEFAULT_*) DEFAULT_BINARY_URL="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/assistant/rackref-assistant-linux-x86_64" ;;
esac
case "$DEFAULT_SHA256" in
  __DEFAULT_*) DEFAULT_SHA256="" ;;
esac

BACKEND_ARG=""
TOKEN_ARG=""
HOST_ID="${RACKREF_ASSISTANT_HOST_ID:-0}"
BINARY_URL="$DEFAULT_BINARY_URL"
SHA256="$DEFAULT_SHA256"
BINARY_FILE=""
INSTALL_DIR="${RACKREF_ASSISTANT_INSTALL_DIR:-}"
CONFIG_DIR="${RACKREF_ASSISTANT_CONFIG_DIR:-}"
STATE_DIR="${RACKREF_ASSISTANT_STATE_DIR:-}"
SERVICE_NAME="rackref-assistant"
RELEASE_BASE_URL="${RACKREF_ASSISTANT_RELEASE_BASE_URL:-https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/assistant}"
NO_AUTO_UPDATE=0
AUTO_UPDATE_INTERVAL="${RACKREF_ASSISTANT_AUTO_UPDATE_INTERVAL:-3600}"
NO_SYSTEMD=0
PREFER_LOCAL=0
UNINSTALL=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --backend) BACKEND_ARG="${2:-}"; shift 2 ;;
    --backend=*) BACKEND_ARG="${1#*=}"; shift ;;
    --token) TOKEN_ARG="${2:-}"; shift 2 ;;
    --token=*) TOKEN_ARG="${1#*=}"; shift ;;
    --host-id) HOST_ID="${2:-}"; shift 2 ;;
    --host-id=*) HOST_ID="${1#*=}"; shift ;;
    --binary-url) BINARY_URL="${2:-}"; shift 2 ;;
    --binary-url=*) BINARY_URL="${1#*=}"; shift ;;
    --sha256) SHA256="${2:-}"; shift 2 ;;
    --sha256=*) SHA256="${1#*=}"; shift ;;
    --binary-file) BINARY_FILE="${2:-}"; shift 2 ;;
    --binary-file=*) BINARY_FILE="${1#*=}"; shift ;;
    --local-binary) PREFER_LOCAL=1; shift ;;
    --install-dir) INSTALL_DIR="${2:-}"; shift 2 ;;
    --install-dir=*) INSTALL_DIR="${1#*=}"; shift ;;
    --config-dir) CONFIG_DIR="${2:-}"; shift 2 ;;
    --config-dir=*) CONFIG_DIR="${1#*=}"; shift ;;
    --state-dir) STATE_DIR="${2:-}"; shift 2 ;;
    --state-dir=*) STATE_DIR="${1#*=}"; shift ;;
    --service-name) SERVICE_NAME="${2:-}"; shift 2 ;;
    --service-name=*) SERVICE_NAME="${1#*=}"; shift ;;
    --release-base-url) RELEASE_BASE_URL="${2:-}"; shift 2 ;;
    --release-base-url=*) RELEASE_BASE_URL="${1#*=}"; shift ;;
    --no-auto-update) NO_AUTO_UPDATE=1; shift ;;
    --auto-update-interval) AUTO_UPDATE_INTERVAL="${2:-}"; shift 2 ;;
    --auto-update-interval=*) AUTO_UPDATE_INTERVAL="${1#*=}"; shift ;;
    --no-systemd) NO_SYSTEMD=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

IS_ROOT=0
if [ "$(id -u)" = "0" ]; then
  IS_ROOT=1
fi

if [ -z "$INSTALL_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then INSTALL_DIR="/usr/local/bin"; else INSTALL_DIR="$HOME/.local/bin"; fi
fi
if [ -z "$CONFIG_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then CONFIG_DIR="/etc/rackref-assistant"; else CONFIG_DIR="$HOME/.config/rackref-assistant"; fi
fi
if [ -z "$STATE_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then STATE_DIR="/var/lib/rackref-assistant"; else STATE_DIR="$HOME/.local/state/rackref-assistant"; fi
fi

case "$SERVICE_NAME" in
  *[!A-Za-z0-9_.@-]*|'') echo "Invalid --service-name: $SERVICE_NAME" >&2; exit 2 ;;
esac

log() { printf '[rackref-assistant] %s\n' "$*"; }

pid_matches_assistant() {
  local pid="$1"
  local cmdline=""
  if [ -r "/proc/${pid}/cmdline" ]; then
    cmdline="$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true)"
  else
    cmdline="$(ps -p "$pid" -o args= 2>/dev/null || true)"
  fi
  [[ "$cmdline" == *"rackref-assistant"* ]]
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
    echo "Refusing to overwrite unrelated systemd unit ${unit} (${exec_line})" >&2
    return 1
  fi
}

if [ "$UNINSTALL" = "1" ]; then
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    if [ "$IS_ROOT" = "1" ]; then
      systemctl disable --now "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
      rm -f "/etc/systemd/system/${SERVICE_NAME}.service"
      systemctl daemon-reload >/dev/null 2>&1 || true
    else
      systemctl --user disable --now "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
      rm -f "$HOME/.config/systemd/user/${SERVICE_NAME}.service"
      systemctl --user daemon-reload >/dev/null 2>&1 || true
    fi
  fi
  PID_FILE="$STATE_DIR/${SERVICE_NAME}.pid"
  if [ -f "$PID_FILE" ]; then
    OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [ -n "$OLD_PID" ] && kill -0 "$OLD_PID" 2>/dev/null && pid_matches_assistant "$OLD_PID"; then
      kill "$OLD_PID" 2>/dev/null || true
    fi
    rm -f "$PID_FILE"
  fi
  rm -f "$INSTALL_DIR/rackref-assistant" "$CONFIG_DIR/assistant.env"
  log "uninstalled successfully"
  exit 0
fi

OS_NAME="$(uname -s 2>/dev/null || echo unknown)"
if [ "$OS_NAME" != "Linux" ]; then
  echo "RackRef Guest Assistant only supports Linux (detected: $OS_NAME)" >&2
  exit 1
fi

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) ;;
  *) echo "Unsupported architecture: $ARCH (currently x86_64 only)" >&2; exit 1 ;;
esac

BACKEND_URL="${BACKEND_ARG:-${RACKREF_BACKEND_URL:-}}"
TOKEN="${TOKEN_ARG:-${RACKREF_ASSISTANT_TOKEN:-}}"
if [ -z "$BACKEND_URL" ]; then
  echo "Missing --backend" >&2
  exit 2
fi
if [ -z "$TOKEN" ]; then
  echo "Missing --token" >&2
  exit 2
fi

if [ -z "$BINARY_URL" ]; then
  BINARY_URL="${BACKEND_URL%/}/install/assistant-linux-x86_64"
fi

mkdir -p "$INSTALL_DIR" "$CONFIG_DIR" "$STATE_DIR"

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha256 "$1" | awk '{print $NF}'
  else
    return 1
  fi
}

DOWNLOADED="$TMP_DIR/rackref-assistant.download"
BIN_SRC=""

try_download() {
  local url="$1"
  local dest="$2"
  rm -f "$dest"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 10 --max-time 180 "$url" -o "$dest" || true
  elif command -v wget >/dev/null 2>&1; then
    wget -q --timeout=15 --tries=2 -O "$dest" "$url" || true
  fi
  [ -s "$dest" ]
}

verify_download() {
  local file="$1"
  if [ -n "$SHA256" ]; then
    local actual expected
    actual="$(sha256_of "$file" || true)"
    expected="$(printf '%s' "$SHA256" | tr 'A-F' 'a-f')"
    if [ -n "$actual" ] && [ "$actual" = "$expected" ]; then
      log "checksum verified"
      return 0
    fi
    log "checksum mismatch (got ${actual:-unknown}); discarding"
    rm -f "$file"
    return 1
  fi
  return 0
}

if [ "$PREFER_LOCAL" = "1" ] && [ -n "$BINARY_FILE" ] && [ -f "$BINARY_FILE" ]; then
  BIN_SRC="$BINARY_FILE"
  log "using local binary: $BINARY_FILE"
else
  log "downloading assistant binary from $BINARY_URL"
  if try_download "$BINARY_URL" "$DOWNLOADED" && verify_download "$DOWNLOADED"; then
    BIN_SRC="$DOWNLOADED"
  fi
  FALLBACK_URL="${BACKEND_URL%/}/install/assistant-linux-x86_64"
  if [ -z "$BIN_SRC" ] && [ "$BINARY_URL" != "$FALLBACK_URL" ]; then
    log "primary download failed; trying panel fallback $FALLBACK_URL"
    if try_download "$FALLBACK_URL" "$DOWNLOADED" && verify_download "$DOWNLOADED"; then
      BIN_SRC="$DOWNLOADED"
    fi
  fi
fi

if [ -z "$BIN_SRC" ] && [ -n "$BINARY_FILE" ] && [ -f "$BINARY_FILE" ]; then
  BIN_SRC="$BINARY_FILE"
fi

if [ -z "$BIN_SRC" ]; then
  echo "Failed to download rackref-assistant binary from $BINARY_URL" >&2
  exit 1
fi

chmod +x "$BIN_SRC"
VERSION_LINE="$("$BIN_SRC" --version 2>/dev/null | head -n 1 || true)"
if [ -z "$VERSION_LINE" ]; then
  echo "Downloaded binary failed to execute on this host" >&2
  exit 1
fi
log "installing ${VERSION_LINE}"

install -m 0755 "$BIN_SRC" "$INSTALL_DIR/rackref-assistant.new"
mv -f "$INSTALL_DIR/rackref-assistant.new" "$INSTALL_DIR/rackref-assistant"

env_quote() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\\\$}"
  value="${value//\`/\\\`}"
  printf '"%s"' "$value"
}

AUTO_UPDATE_ENV="true"
if [ "$NO_AUTO_UPDATE" = "1" ]; then
  AUTO_UPDATE_ENV="false"
fi

CONFIG_FILE="$CONFIG_DIR/assistant.env"
umask 077
{
  echo "# RackRef Guest Assistant configuration"
  printf 'RACKREF_BACKEND_URL=%s\n' "$(env_quote "$BACKEND_URL")"
  printf 'RACKREF_ASSISTANT_TOKEN=%s\n' "$(env_quote "$TOKEN")"
  printf 'RACKREF_ASSISTANT_HOST_ID=%s\n' "$(env_quote "$HOST_ID")"
  printf 'RACKREF_ASSISTANT_STATE_DIR=%s\n' "$(env_quote "$STATE_DIR")"
  printf 'RACKREF_ASSISTANT_SERVICE_NAME=%s\n' "$(env_quote "$SERVICE_NAME")"
  printf 'RACKREF_ASSISTANT_BINARY_PATH=%s\n' "$(env_quote "$INSTALL_DIR/rackref-assistant")"
  printf 'RACKREF_ASSISTANT_RELEASE_BASE_URL=%s\n' "$(env_quote "$RELEASE_BASE_URL")"
  printf 'RACKREF_ASSISTANT_AUTO_UPDATE=%s\n' "$AUTO_UPDATE_ENV"
  printf 'RACKREF_ASSISTANT_AUTO_UPDATE_INTERVAL=%s\n' "$AUTO_UPDATE_INTERVAL"
  printf 'RACKREF_ASSISTANT_LOG=%s\n' "info"
} > "$CONFIG_FILE"
chmod 600 "$CONFIG_FILE"
umask 022

start_nohup() {
  local log_file="$STATE_DIR/${SERVICE_NAME}.log"
  local pid_file="$STATE_DIR/${SERVICE_NAME}.pid"
  if [ -f "$pid_file" ]; then
    local old_pid
    old_pid="$(cat "$pid_file" 2>/dev/null || true)"
    if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
      if pid_matches_assistant "$old_pid"; then
        kill "$old_pid" 2>/dev/null || true
        sleep 1
      fi
    fi
  fi
  set -a
  # shellcheck disable=SC1090
  . "$CONFIG_FILE"
  set +a
  nohup "$INSTALL_DIR/rackref-assistant" >> "$log_file" 2>&1 &
  local new_pid=$!
  echo "$new_pid" > "$pid_file"
  sleep 1
  if kill -0 "$new_pid" 2>/dev/null; then
    log "started in background (pid $new_pid)"
    return 0
  fi
  tail -n 40 "$log_file" >&2 || true
  return 1
}

start_systemd_root() {
  local unit="/etc/systemd/system/${SERVICE_NAME}.service"
  assert_unit_safe "$unit" "rackref-assistant" || return 1
  cat > "$unit" <<EOF
[Unit]
Description=RackRef Guest Assistant
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${CONFIG_FILE}
ExecStart=${INSTALL_DIR}/rackref-assistant
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
  chmod 0644 "$unit"
  systemctl daemon-reload
  systemctl enable "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
  systemctl restart "${SERVICE_NAME}.service"
  sleep 1
  if systemctl is-active --quiet "${SERVICE_NAME}.service"; then
    log "systemd service ${SERVICE_NAME}.service is active"
    return 0
  fi
  journalctl -u "${SERVICE_NAME}.service" -n 40 --no-pager >&2 || true
  return 1
}

if [ "$NO_SYSTEMD" = "1" ]; then
  start_nohup
elif [ "$IS_ROOT" = "1" ] && command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
  start_systemd_root
else
  log "systemd unavailable or non-root; starting in background"
  start_nohup
fi

log "installation complete"
log "binary: $INSTALL_DIR/rackref-assistant"
log "config: $CONFIG_FILE"
