#!/usr/bin/env bash
set -euo pipefail

SELF="$(readlink -f "$0")"
CLOSURE_ROOT="$(dirname "$SELF")/.."

# Runtime directories
XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
RUNTIME_DIR="$XDG_STATE_HOME/mesh-tui"
DBUS_DIR="$RUNTIME_DIR/dbus"
LOGDIR="$RUNTIME_DIR/logs"

mkdir -p "$DBUS_DIR" "$LOGDIR"

LOGFILE="$LOGDIR/run.log"
log() { echo "$(date -Is) $*" >> "$LOGFILE"; }

# Export hermetic env
export PATH="$CLOSURE_ROOT/bin:$PATH"
export LD_LIBRARY_PATH="$CLOSURE_ROOT/lib:$CLOSURE_ROOT/lib64:${LD_LIBRARY_PATH:-}"
export BLUETOOTH_PLUGIN_DIR="$CLOSURE_ROOT/libexec/bluetooth"

MESHD_BIN="$CLOSURE_ROOT/bin/bluetooth-meshd"
CFG_BIN="$CLOSURE_ROOT/bin/mesh-cfgclient"
TUI_BIN="$CLOSURE_ROOT/bin/mesh-tui"

###############################################################################
# 1. Start private DBus
###############################################################################
DBUS_SOCKET="$DBUS_DIR/dbus.sock"
DBUS_CONF_ORIG="$CLOSURE_ROOT/share/mesh-tui/dbus-minimal.conf"
DBUS_CONF="$DBUS_DIR/dbus.conf"

sed "s|@DBUS_SOCKET@|$DBUS_SOCKET|" "$DBUS_CONF_ORIG" > "$DBUS_CONF"

export DBUS_SESSION_BUS_ADDRESS="unix:path=$DBUS_SOCKET"
export DBUS_SYSTEM_BUS_ADDRESS="unix:path=$DBUS_SOCKET"

dbus-daemon --config-file="$DBUS_CONF" --fork
sleep 0.2

if [ ! -S "$DBUS_SOCKET" ]; then
  log "ERROR: DBus socket didn't appear."
  echo "DBus failed; check $LOGFILE"
  exit 1
fi

###############################################################################
# 2. Stop bluetoothd if running (non-destructive)
###############################################################################
if pgrep -x bluetoothd >/dev/null; then
  echo "System bluetoothd detected; attempting to release adapter..."
  if command -v btmgmt >/dev/null 2>&1; then
    btmgmt power off || true
    sleep 0.2
  fi
fi

###############################################################################
# 3. Start bluetooth-meshd
###############################################################################
mkdir -p "$RUNTIME_DIR/mesh-state"

"$MESHD_BIN" --state-dir "$RUNTIME_DIR/mesh-state" \
  >> "$LOGDIR/meshd.log" 2>&1 &

MESHD_PID=$!
sleep 0.4

if ! ps -p $MESHD_PID >/dev/null; then
  echo "meshd failed; see $LOGDIR/meshd.log"
  exit 1
fi

###############################################################################
# 4. Validate mesh-cfgclient
###############################################################################
if ! "$CFG_BIN" --help >/dev/null 2>&1; then
  echo "mesh-cfgclient missing or broken (see $LOGFILE)"
  exit 1
fi

###############################################################################
# 5. Launch TUI
###############################################################################
exec "$TUI_BIN"

