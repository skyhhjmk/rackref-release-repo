#!/usr/bin/env bash
# RackRef Runner one-click installer.
# Usage:
#   curl -fsSL <panel>/install/runner.sh | sudo bash -s -- \
#     --backend <panel-url> --token <runner-token> --runner-id <id> --name <name>
set -euo pipefail

DEFAULT_BINARY_URL="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner/rackref-runner-linux-x86_64"
DEFAULT_SHA256="2796e51ebc66f7021833433b95d533247560faeb2fd29f1338166e0b0c1d162c"
case "$DEFAULT_BINARY_URL" in
  __DEFAULT_*) DEFAULT_BINARY_URL="https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner/rackref-runner-linux-x86_64" ;;
esac
case "$DEFAULT_SHA256" in
  __DEFAULT_*) DEFAULT_SHA256="" ;;
esac

BACKEND_ARG=""
TOKEN_ARG=""
RUNNER_ID="${RACKREF_RUNNER_ID:-}"
RUNNER_NAME="${RACKREF_RUNNER_NAME:-}"
MAX_SESSIONS_ARG=""
BINARY_URL="$DEFAULT_BINARY_URL"
SHA256="$DEFAULT_SHA256"
BINARY_FILE=""
ENV_FILE=""
INSTALL_DIR="${RACKREF_RUNNER_INSTALL_DIR:-}"
CONFIG_DIR="${RACKREF_RUNNER_CONFIG_DIR:-}"
STATE_DIR="${RACKREF_RUNNER_STATE_DIR:-}"
SERVICE_NAME=""
RELEASE_BASE_URL="${RACKREF_RUNNER_RELEASE_BASE_URL:-https://raw.githubusercontent.com/skyhhjmk/rackref-release-repo/main/runner}"
NO_AUTO_UPDATE=0
AUTO_UPDATE_INTERVAL="${RACKREF_RUNNER_AUTO_UPDATE_INTERVAL:-3600}"
NO_SYSTEMD=0
PREFER_LOCAL=0

usage() {
  cat <<'EOF'
RackRef Runner installer

Required:
  --backend URL         RackRef panel URL (https://panel.example.com)
  --token TOKEN         Runner access token created in the admin console

Optional:
  --runner-id ID        Numeric runner id (used for the service name)
  --name NAME           Human readable runner name
  --max-sessions N      Maximum concurrent remote sessions (default: 20)
  --binary-url URL      Runner binary download URL
  --sha256 HEX          Expected SHA-256 checksum for the downloaded binary
  --binary-file PATH    Local static binary fallback (used if download fails)
  --local-binary        Use --binary-file directly and skip downloading
  --env-file PATH       Existing environment file providing RACKREF_* values
  --install-dir DIR     Binary install directory
  --config-dir DIR      Environment file directory
  --state-dir DIR       Logs and pid files directory
  --service-name NAME   systemd service name (default: rackref-runner-<id>)
  --release-base-url URL Override self-update release base URL
  --no-auto-update      Disable periodic runner self-update checks
  --auto-update-interval S Self-update check interval in seconds (default: 3600)
  --no-systemd          Always start with nohup instead of systemd
  -h, --help            Show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --backend) BACKEND_ARG="${2:-}"; shift 2 ;;
    --backend=*) BACKEND_ARG="${1#*=}"; shift ;;
    --token) TOKEN_ARG="${2:-}"; shift 2 ;;
    --token=*) TOKEN_ARG="${1#*=}"; shift ;;
    --runner-id) RUNNER_ID="${2:-}"; shift 2 ;;
    --runner-id=*) RUNNER_ID="${1#*=}"; shift ;;
    --name) RUNNER_NAME="${2:-}"; shift 2 ;;
    --name=*) RUNNER_NAME="${1#*=}"; shift ;;
    --max-sessions) MAX_SESSIONS_ARG="${2:-}"; shift 2 ;;
    --max-sessions=*) MAX_SESSIONS_ARG="${1#*=}"; shift ;;
    --binary-url) BINARY_URL="${2:-}"; shift 2 ;;
    --binary-url=*) BINARY_URL="${1#*=}"; shift ;;
    --sha256) SHA256="${2:-}"; shift 2 ;;
    --sha256=*) SHA256="${1#*=}"; shift ;;
    --binary-file) BINARY_FILE="${2:-}"; shift 2 ;;
    --binary-file=*) BINARY_FILE="${1#*=}"; shift ;;
    --local-binary) PREFER_LOCAL=1; shift ;;
    --env-file) ENV_FILE="${2:-}"; shift 2 ;;
    --env-file=*) ENV_FILE="${1#*=}"; shift ;;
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
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -n "$ENV_FILE" ]; then
  if [ ! -r "$ENV_FILE" ]; then
    echo "Environment file not readable: $ENV_FILE" >&2
    exit 1
  fi
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
fi

BACKEND_URL="${BACKEND_ARG:-${RACKREF_BACKEND_URL:-}}"
TOKEN="${TOKEN_ARG:-${RACKREF_RUNNER_TOKEN:-}}"
MAX_SESSIONS="${MAX_SESSIONS_ARG:-${RACKREF_RUNNER_MAX_SESSIONS:-20}}"

if [ -z "$BACKEND_URL" ]; then
  echo "Missing --backend (or RACKREF_BACKEND_URL)" >&2
  exit 2
fi
if [ -z "$TOKEN" ]; then
  echo "Missing --token (or RACKREF_RUNNER_TOKEN)" >&2
  exit 2
fi
case "$MAX_SESSIONS" in
  ''|*[!0-9]*) echo "Invalid --max-sessions value: $MAX_SESSIONS" >&2; exit 2 ;;
esac
if [ "$MAX_SESSIONS" -lt 1 ] || [ "$MAX_SESSIONS" -gt 500 ]; then
  echo "--max-sessions must be between 1 and 500" >&2
  exit 2
fi

ARCH="$(uname -m)"
case "$ARCH" in
  x86_64|amd64) ;;
  *) echo "Unsupported architecture: $ARCH (this release provides x86_64 only)" >&2; exit 1 ;;
esac

if [ -z "$RUNNER_ID" ]; then
  RUNNER_ID="$(date +%s)"
fi
case "$RUNNER_ID" in
  *[!0-9]*) echo "Invalid --runner-id value: $RUNNER_ID" >&2; exit 2 ;;
esac
if [ -z "$RUNNER_NAME" ]; then
  RUNNER_NAME="$(hostname 2>/dev/null || echo rackref-runner)"
fi

IS_ROOT=0
if [ "$(id -u)" = "0" ]; then
  IS_ROOT=1
fi

if [ -z "$INSTALL_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then INSTALL_DIR="/usr/local/bin"; else INSTALL_DIR="$HOME/.local/bin"; fi
fi
if [ -z "$CONFIG_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then CONFIG_DIR="/etc/rackref-runner"; else CONFIG_DIR="$HOME/.config/rackref-runner"; fi
fi
if [ -z "$STATE_DIR" ]; then
  if [ "$IS_ROOT" = "1" ]; then STATE_DIR="/var/lib/rackref-runner"; else STATE_DIR="$HOME/.local/state/rackref-runner"; fi
fi
if [ -z "$SERVICE_NAME" ]; then
  SERVICE_NAME="rackref-runner-${RUNNER_ID}"
fi
case "$SERVICE_NAME" in
  *[!A-Za-z0-9_.@-]*) echo "Invalid --service-name value: $SERVICE_NAME" >&2; exit 2 ;;
esac

mkdir -p "$INSTALL_DIR" "$CONFIG_DIR" "$STATE_DIR"

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT

log() { printf '[rackref-runner] %s\n' "$*"; }

env_quote() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\\\$}"
  value="${value//\`/\\\`}"
  printf '"%s"' "$value"
}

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

DOWNLOADED="$TMP_DIR/rackref-runner.download"
BIN_SRC=""

if [ "$PREFER_LOCAL" = "1" ]; then
  log "using locally supplied runner binary"
elif [ -n "$BINARY_URL" ]; then
  log "downloading runner binary from release source..."
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 10 --max-time 180 "$BINARY_URL" -o "$DOWNLOADED" 2>/dev/null || true
  elif command -v wget >/dev/null 2>&1; then
    wget -q --timeout=15 --tries=1 -O "$DOWNLOADED" "$BINARY_URL" 2>/dev/null || true
  else
    log "curl/wget not available; skipping binary download"
  fi

  if [ -s "$DOWNLOADED" ]; then
    if [ -n "$SHA256" ]; then
      ACTUAL_SHA="$(sha256_of "$DOWNLOADED" || true)"
      EXPECTED_SHA="$(printf '%s' "$SHA256" | tr 'A-F' 'a-f')"
      if [ -n "$ACTUAL_SHA" ] && [ "$ACTUAL_SHA" = "$EXPECTED_SHA" ]; then
        BIN_SRC="$DOWNLOADED"
        log "downloaded binary checksum verified"
      else
        log "downloaded binary checksum mismatch (got ${ACTUAL_SHA:-unknown}); discarding download"
        rm -f "$DOWNLOADED"
      fi
    else
      BIN_SRC="$DOWNLOADED"
    fi
  fi
fi

if [ -z "$BIN_SRC" ] && [ -n "$BINARY_FILE" ] && [ -f "$BINARY_FILE" ]; then
  BIN_SRC="$BINARY_FILE"
  log "using fallback runner binary supplied by the install host"
fi

if [ -z "$BIN_SRC" ]; then
  echo "No usable runner binary: download failed and no fallback binary was supplied." >&2
  exit 1
fi

chmod +x "$BIN_SRC"
VERSION_LINE="$("$BIN_SRC" --version 2>/dev/null | head -n 1 || true)"
if [ -z "$VERSION_LINE" ]; then
  echo "The runner binary could not be executed on this server." >&2
  exit 1
fi
log "installing ${VERSION_LINE}"

install -m 0755 "$BIN_SRC" "$INSTALL_DIR/rackref-runner.new"
mv -f "$INSTALL_DIR/rackref-runner.new" "$INSTALL_DIR/rackref-runner"

AUTO_UPDATE_ENV="true"
if [ "$NO_AUTO_UPDATE" = "1" ]; then
  AUTO_UPDATE_ENV="false"
fi

CONFIG_FILE="$CONFIG_DIR/${SERVICE_NAME}.env"
umask 077
{
  echo "# RackRef Runner configuration (generated by installer)"
  printf 'RACKREF_BACKEND_URL=%s\n' "$(env_quote "$BACKEND_URL")"
  printf 'RACKREF_RUNNER_TOKEN=%s\n' "$(env_quote "$TOKEN")"
  printf 'RACKREF_RUNNER_MAX_SESSIONS=%s\n' "$MAX_SESSIONS"
  printf 'RACKREF_RUNNER_SERVICE_NAME=%s\n' "$(env_quote "$SERVICE_NAME")"
  printf 'RACKREF_RUNNER_BINARY_PATH=%s\n' "$(env_quote "$INSTALL_DIR/rackref-runner")"
  printf 'RACKREF_RUNNER_RELEASE_BASE_URL=%s\n' "$(env_quote "$RELEASE_BASE_URL")"
  printf 'RACKREF_RUNNER_AUTO_UPDATE=%s\n' "$AUTO_UPDATE_ENV"
  printf 'RACKREF_RUNNER_AUTO_UPDATE_INTERVAL=%s\n' "$AUTO_UPDATE_INTERVAL"
  printf 'RACKREF_RUNNER_LOG=%s\n' "info"
} > "$CONFIG_FILE"
chmod 600 "$CONFIG_FILE"
umask 022

assert_unit_safe() {
  local unit="$1"
  local expected_bin="$2"
  if [ ! -f "$unit" ]; then
    return 0
  fi
  local exec_line
  exec_line="$(grep -m1 '^ExecStart=' "$unit" 2>/dev/null || true)"
  if [ -n "$exec_line" ] && [[ "$exec_line" != *"$expected_bin"* ]]; then
    echo "Refusing to overwrite existing systemd unit ${unit} belonging to another service (${exec_line}); pass a different --service-name" >&2
    return 1
  fi
}

pid_matches_runner() {
  local pid="$1"
  local cmdline=""
  if [ -r "/proc/${pid}/cmdline" ]; then
    cmdline="$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true)"
  else
    cmdline="$(ps -p "$pid" -o args= 2>/dev/null || true)"
  fi
  [[ "$cmdline" == *"rackref-runner"* ]]
}

start_nohup() {
  local log_file="$STATE_DIR/${SERVICE_NAME}.log"
  local pid_file="$STATE_DIR/${SERVICE_NAME}.pid"
  if [ -f "$pid_file" ]; then
    local old_pid
    old_pid="$(cat "$pid_file" 2>/dev/null || true)"
    if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
      if pid_matches_runner "$old_pid"; then
        log "stopping existing runner process (pid $old_pid)..."
        kill "$old_pid" 2>/dev/null || true
        sleep 1
      else
        log "ignoring stale PID file ${pid_file} (pid $old_pid does not belong to rackref-runner)"
      fi
    fi
  fi
  set -a
  # shellcheck disable=SC1090
  . "$CONFIG_FILE"
  set +a
  nohup "$INSTALL_DIR/rackref-runner" >> "$log_file" 2>&1 &
  local new_pid=$!
  echo "$new_pid" > "$pid_file"
  sleep 1
  if kill -0 "$new_pid" 2>/dev/null; then
    log "runner started in background (pid $new_pid, log $log_file)"
    return 0
  fi
  echo "Runner failed to start; recent log output:" >&2
  tail -n 40 "$log_file" >&2 || true
  return 1
}

start_systemd_root() {
  local unit="/etc/systemd/system/${SERVICE_NAME}.service"
  assert_unit_safe "$unit" "rackref-runner" || return 1
  cat > "$unit" <<EOF
[Unit]
Description=RackRef Runner (${RUNNER_NAME})
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${CONFIG_FILE}
ExecStart=${INSTALL_DIR}/rackref-runner
Restart=always
RestartSec=3
NoNewPrivileges=true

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
  echo "systemd service failed to start:" >&2
  journalctl -u "${SERVICE_NAME}.service" -n 40 --no-pager >&2 || true
  return 1
}

start_systemd_user() {
  local unit_dir="$HOME/.config/systemd/user"
  local unit="${unit_dir}/${SERVICE_NAME}.service"
  assert_unit_safe "$unit" "rackref-runner" || return 1
  mkdir -p "$unit_dir"
  cat > "$unit" <<EOF
[Unit]
Description=RackRef Runner (${RUNNER_NAME})
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=${CONFIG_FILE}
ExecStart=${INSTALL_DIR}/rackref-runner
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF
  chmod 0644 "$unit"
  systemctl --user daemon-reload >/dev/null 2>&1 || return 1
  systemctl --user enable "${SERVICE_NAME}.service" >/dev/null 2>&1 || true
  systemctl --user restart "${SERVICE_NAME}.service" >/dev/null 2>&1 || return 1
  sleep 1
  systemctl --user is-active --quiet "${SERVICE_NAME}.service"
}

if [ "$NO_SYSTEMD" = "1" ]; then
  start_nohup
elif [ "$IS_ROOT" = "1" ]; then
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    start_systemd_root
  else
    log "systemd not available; using background process"
    start_nohup
  fi
else
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ] && systemctl --user show-environment >/dev/null 2>&1; then
    if start_systemd_user; then
      log "systemd user service ${SERVICE_NAME}.service is active"
    else
      log "systemd user service unavailable; falling back to background process"
      start_nohup
    fi
  else
    log "systemd user session not available; using background process"
    start_nohup
  fi
fi

log "installation complete"
log "binary: $INSTALL_DIR/rackref-runner"
log "config: $CONFIG_FILE"
log "backend: $BACKEND_URL"
