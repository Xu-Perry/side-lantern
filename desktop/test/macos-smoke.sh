#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DESKTOP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

APP_BIN="$DESKTOP_DIR/node_modules/electron/dist/Electron.app/Contents/MacOS/Electron"
PACKAGED=0
ENGINE_DIR=""
TSNET_BIN=""
BASE_PORT=""
OUTPUT_DIR="/tmp/sidelantern-macos-smoke-suite"

usage() {
  cat <<'EOF'
Usage: macos-smoke.sh [options]
  --app <path>         Path to Electron/SideLantern executable
  --packaged           Run against a packaged SideLantern.app (default port 47989)
  --engine-dir <path>  Path to Sunshine.app for dev mode
  --tsnet-bin <path>   Path to side-lantern-tsnet for dev mode
  --base-port <port>   Base GameStream port (default: 47989 packaged, 48989 dev)
  --output-dir <path>  Directory for temporary smoke profiles and logs
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app) APP_BIN="$2"; shift 2 ;;
    --packaged) PACKAGED=1; shift ;;
    --engine-dir) ENGINE_DIR="$2"; shift 2 ;;
    --tsnet-bin) TSNET_BIN="$2"; shift 2 ;;
    --base-port) BASE_PORT="$2"; shift 2 ;;
    --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

[[ -x "$APP_BIN" ]] || { echo "Missing executable: $APP_BIN" >&2; exit 1; }

if [[ -z "$BASE_PORT" ]]; then
  BASE_PORT=$([[ "$PACKAGED" -eq 1 ]] && echo 47989 || echo 48989)
fi

if [[ "$PACKAGED" -eq 0 ]]; then
  [[ -n "$ENGINE_DIR" ]] || { echo "--engine-dir is required in dev mode" >&2; exit 1; }
  [[ -d "$ENGINE_DIR" ]] || { echo "Missing engine directory: $ENGINE_DIR" >&2; exit 1; }
else
  BUNDLE_ROOT="$(cd "$(dirname "$APP_BIN")/../.." && pwd)"
  echo "Verifying codesign and self-contained libraries on $BUNDLE_ROOT..."
  codesign --verify --deep --strict "$BUNDLE_ROOT"
  for bin in \
    "$BUNDLE_ROOT/Contents/Resources/engine/MacOS/Sunshine" \
    "$BUNDLE_ROOT/Contents/Resources/engine/MacOS/side-lantern-tsnet"; do
    [[ -x "$bin" ]] || { echo "Missing bundled binary: $bin" >&2; exit 1; }
    if otool -L "$bin" | tail -n +2 | awk '{print $1}' | grep -Eq '^/(opt/homebrew|usr/local)/'; then
      echo "Packaged binary links non-relocated library: $bin" >&2
      otool -L "$bin" >&2
      exit 1
    fi
  done
fi

MGMT_PORT=$((BASE_PORT + 1))

port_open() {
  python3 - "$MGMT_PORT" <<'PY'
import socket, sys
s = socket.socket()
s.settimeout(0.4)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
    s.close()
    sys.exit(0)
except Exception:
    sys.exit(1)
PY
}

if port_open; then
  echo "Management port $MGMT_PORT is already in use before smoke test." >&2
  exit 1
fi

mkdir -p "$OUTPUT_DIR"

normal_profile="$OUTPUT_DIR/smoke-normal-$$/profile"
credentials_digest() {
  shasum -a 256 "$normal_profile/host/management.secret" \
    "$normal_profile/host/config/sl-management.json" \
    "$normal_profile/host/config/credentials/cacert.pem"
}

for mode in normal relaunch forced; do
  log_dir="$OUTPUT_DIR/smoke-${mode}-$$"
  run_dir="$log_dir/profile"
  if [[ "$mode" == "relaunch" ]]; then
    run_dir="$normal_profile"
  fi
  mkdir -p "$log_dir" "$run_dir"
  stdout_log="$log_dir/desktop-stdout.log"
  stderr_log="$log_dir/desktop-stderr.log"

  args=()
  if [[ "$PACKAGED" -eq 0 ]]; then
    args+=("$DESKTOP_DIR")
  fi
  args+=(--smoke-test)
  if [[ "$mode" == "forced" ]]; then
    args+=(--smoke-hold)
  fi

  (
    export SIDELANTERN_DATA_DIR="$run_dir"
    export SIDELANTERN_TEST_PORT="$BASE_PORT"
    if [[ -n "$ENGINE_DIR" ]]; then
      export SIDELANTERN_ENGINE_DIR="$ENGINE_DIR"
    fi
    if [[ -n "$TSNET_BIN" ]]; then
      export SIDELANTERN_TSNET_BIN="$TSNET_BIN"
    fi
    exec "$APP_BIN" "${args[@]}"
  ) >"$stdout_log" 2>"$stderr_log" &
  app_pid=$!

  cleanup_pid() {
    kill -9 "$app_pid" >/dev/null 2>&1 || true
  }
  trap cleanup_pid EXIT

  ready=0
  for _ in $(seq 1 300); do
    if grep -q "SideLantern smoke passed" "$stdout_log" 2>/dev/null; then
      ready=1
      break
    fi
    if ! kill -0 "$app_pid" 2>/dev/null; then
      break
    fi
    sleep 0.25
  done

  if [[ "$ready" -ne 1 ]]; then
    echo "SideLantern did not become ready ($mode). Logs in $log_dir:" >&2
    cat "$stdout_log" >&2 || true
    cat "$stderr_log" >&2 || true
    exit 1
  fi

  if [[ "$mode" == "forced" ]]; then
    if ! kill -0 "$app_pid" 2>/dev/null || ! port_open; then
      echo "Private host exited prematurely before forced SIGKILL test." >&2
      exit 1
    fi
    kill -9 "$app_pid"
    wait "$app_pid" 2>/dev/null || true
  else
    wait "$app_pid"
    rc=$?
    if [[ "$rc" -ne 0 ]]; then
      echo "SideLantern exited with status $rc in $mode mode." >&2
      exit 1
    fi
  fi
  trap - EXIT

  stopped=0
  for _ in $(seq 1 75); do
    if ! port_open && ! pgrep -f "$run_dir" >/dev/null 2>&1; then
      stopped=1
      break
    fi
    sleep 0.2
  done
  if [[ "$stopped" -ne 1 ]]; then
    echo "Private host did not fully exit ($mode): management port $MGMT_PORT or engine process still active." >&2
    pgrep -fl "$run_dir" >&2 || true
    exit 1
  fi

  engine_log="$run_dir/host/logs/engine-console.log"
  if ! grep -Eq "(Interrupt|Terminate) handler called" "$engine_log" 2>/dev/null; then
    echo "Engine log missing graceful shutdown acknowledgement ($mode): $engine_log" >&2
    cat "$engine_log" >&2 || true
    exit 1
  fi
  mv "$engine_log" "$log_dir/engine-console.log"

  if [[ "$mode" == "normal" ]]; then
    original_credentials="$(credentials_digest)"
  elif [[ "$mode" == "relaunch" && "$(credentials_digest)" != "$original_credentials" ]]; then
    echo "SideLantern changed the management credentials or host certificate on relaunch." >&2
    exit 1
  fi

  echo "macOS smoke passed ($mode): port=$BASE_PORT, log=$log_dir/engine-console.log"
done
