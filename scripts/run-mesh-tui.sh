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
# 2. Stop bluetoothd if running (non-destructive, with sudo fallback)
###############################################################################
if pgrep -x bluetoothd >/dev/null; then
  echo "System bluetoothd detected; attempting to release adapter..."
  if command -v btmgmt >/dev/null 2>&1; then
    # Prefer non-root attempt first
    if ! btmgmt power off >/dev/null 2>&1; then
      # If it failed due to permissions, try with sudo if available
      if command -v sudo >/dev/null 2>&1; then
        echo "btmgmt power off failed; attempting with sudo..."
        if sudo btmgmt power off >/dev/null 2>&1; then
          echo "Adapter powered off (sudo btmgmt)."
        else
          echo "sudo btmgmt failed; will try to stop bluetoothd service."
        fi
      else
        echo "btmgmt power off failed and sudo not available."
      fi
    fi
    sleep 0.2
  else
    # If btmgmt isn't present, try dbus shutdown or systemctl
    if command -v dbus-send >/dev/null 2>&1; then
      dbus-send --system --print-reply --dest=org.bluez /org/bluez/hci0 \
        org.freedesktop.DBus.Properties.Set string:"org.bluez.Adapter1" string:"Powered" variant:boolean:false >/dev/null 2>&1 || true
      sleep 0.2
    fi
  fi

  # If bluetoothd still exists, attempt systemctl stop (sudo) or pkill
  if pgrep -x bluetoothd >/dev/null 2>&1; then
    if command -v systemctl >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
      echo "Stopping bluetooth.service with sudo systemctl..."
      sudo systemctl stop bluetooth.service || true
    elif command -v sudo >/dev/null 2>&1; then
      echo "Attempting sudo pkill bluetoothd..."
      sudo pkill -f bluetoothd || true
    else
      echo "Unable to fully stop bluetoothd (no sudo). Continuing; meshd may fail to acquire adapter."
    fi
    sleep 0.2
  fi
fi

###############################################################################
# 3. Start bluetooth-meshd (use correct flag name --storage)
###############################################################################
mkdir -p "$RUNTIME_DIR/mesh-state"

# Prefer --storage (BlueZ bluetooth-meshd expects --storage), and do not detach so we can catch immediate exits.
"$MESHD_BIN" --storage "$RUNTIME_DIR/mesh-state" --nodetach \
  >> "$LOGDIR/meshd.log" 2>&1 &

MESHD_PID=$!
sleep 0.5

if ! ps -p $MESHD_PID >/dev/null; then
  echo "meshd failed to start; see $LOGDIR/meshd.log"
  echo "---- meshd.log (tail) ----"
  tail -n 80 "$LOGDIR/meshd.log" || true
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

