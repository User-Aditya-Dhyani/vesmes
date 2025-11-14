#!/usr/bin/env bash
set -euo pipefail

# run-mesh-tui.sh
# Robust runtime launcher for mesh-tui + BlueZ closure.
# - private DBus socket under XDG_STATE_HOME/mesh
# - interactive takeover UI (Style B) when system bluetoothd owns HCI
# - logs takeover failures
#
# This script is intended to be copied into the closure at $out/bin/run-mesh-tui
# and executed from there. It derives the closure root at runtime.

log() {
  local msg="$1"
  echo "$(date -u +"%Y-%m-%dT%H:%M:%SZ") $msg" >> "$LOG"
}

die() {
  echo "$*" >&2
  log "FATAL: $*"
  exit 1
}

SELF="$(readlink -f "$0")"
CLOSURE_ROOT="$(dirname "$SELF")/.."

# runtime directories
XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share/mesh-tui}"
XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state/mesh-tui}"
mkdir -p "$XDG_DATA_HOME" "$XDG_STATE_HOME"

LOGDIR="$XDG_STATE_HOME"
LOG="$LOGDIR/run.log"
touch "$LOG"

# Closure-provided paths
BLUEZ_BIN="$CLOSURE_ROOT/bin"
BLUEZ_LIB="$CLOSURE_ROOT/lib"
PKG_DBUS_BIN="$CLOSURE_ROOT/bin"   # dbus binaries come from closure (pkgs.dbus)
MESHD_BIN="$CLOSURE_ROOT/bin/meshd"
MESH_CFGCLIENT_BIN="$CLOSURE_ROOT/bin/mesh-cfgclient"
MESH_TUI_BIN="$CLOSURE_ROOT/bin/mesh-tui"

# Set hermetic runtime environment (closure first, then host PATH)
export LD_LIBRARY_PATH="$BLUEZ_LIB:${CLOSURE_ROOT}/lib64:${LD_LIBRARY_PATH:-}"
export PATH="$CLOSURE_ROOT/bin:$PATH"
export XDG_DATA_HOME XDG_STATE_HOME

log "=== run-mesh-tui starting (closure=${CLOSURE_ROOT}) ==="

# helper functions
has_sudo() { command -v sudo >/dev/null 2>&1; }

# -------------- DBus: private socket handling ----------------
PRIVATE_DBUS_DIR="$XDG_STATE_HOME/dbus"
PRIVATE_DBUS_SOCKET="$PRIVATE_DBUS_DIR/dbus.sock"
mkdir -p "$PRIVATE_DBUS_DIR"

start_private_dbus() {
  if [ -S "$PRIVATE_DBUS_SOCKET" ]; then
    log "private dbus socket already present: $PRIVATE_DBUS_SOCKET"
    return 0
  fi

  # Prefer a minimal conf if present in closure
  DBUS_CONF="${CLOSURE_ROOT}/share/mesh-tui/dbus-minimal.conf"
  if [ -f "$DBUS_CONF" ]; then
    (
      cd "$PRIVATE_DBUS_DIR"
      # start dbus-daemon for local (session-like) use
      dbus-daemon --config-file="$DBUS_CONF" --fork --print-address || {
        log "private dbus-daemon start failed using config: $DBUS_CONF"
        return 1
      }
    )
  else
    # fallback: start a session bus listening on the socket
    dbus-daemon --session --print-address --fork --address="unix:path=$PRIVATE_DBUS_SOCKET" >/dev/null 2>&1 || {
      log "private dbus-daemon fallback start failed"
      return 1
    }
  fi

  sleep 0.2
  if [ -S "$PRIVATE_DBUS_SOCKET" ]; then
    log "private dbus socket created at $PRIVATE_DBUS_SOCKET"
  else
    log "private dbus socket NOT present after start ($PRIVATE_DBUS_SOCKET)"
    return 1
  fi
}

# set both session and system env vars to point to our private socket so BlueZ components launched by us use it
export DBUS_SESSION_BUS_ADDRESS="unix:path=$PRIVATE_DBUS_SOCKET"
export DBUS_SYSTEM_BUS_ADDRESS="unix:path=$PRIVATE_DBUS_SOCKET"

# -------------- mesh-cfgclient availability check ----------------
if [ ! -x "$MESH_CFGCLIENT_BIN" ]; then
  die "mesh-cfgclient missing from closure ($MESH_CFGCLIENT_BIN). Build the BlueZ closure properly."
fi

# A heuristic test that requires HCI access:
caps_check_hciconfig() {
  # try a harmless mesh-cfgclient command; success implies HCI access
  if "$MESH_CFGCLIENT_BIN" show >/dev/null 2>&1; then
    return 0
  fi
  return 1
}

# -------------- bluetoothd ownership detection ----------------
bluetoothd_owns_hci() {
  # check if any process (bluetoothd) holds access to HCI (heuristic)
  # check if bluetoothd is running and if mesh-cfgclient cannot access HCI
  if pgrep -x bluetoothd >/dev/null 2>&1; then
    if ! caps_check_hciconfig; then
      return 0
    fi
  fi
  return 1
}

# Adapter takeover helpers (interactive style B)
show_takeover_menu() {
  cat <<'MENU' >&2

The system Bluetooth daemon (bluetoothd) appears to currently own the HCI adapter.
mesh-tui provably needs exclusive HCI access (for provisioning / low-level operations).

Choose an action:
  1) Ask bluetoothd to relinquish the adapter (via system DBus - power off adapter)
  2) Stop bluetoothd using sudo (systemctl or pkill)
  3) Cancel (do not proceed)

Enter choice (1, 2 or 3):
MENU
}

attempt_release_via_dbus() {
  log "Attempting Release via DBus (Power off adapter) on system bus"
  # Use dbus-send on system bus to set org.bluez.Adapter1 Powered=false
  if command -v dbus-send >/usr/bin/env >/dev/null 2>&1; then
    if dbus-send --system --print-reply --dest=org.bluez /org/bluez/hci0 org.freedesktop.DBus.Properties.Set string:"org.bluez.Adapter1" string:"Powered" variant:boolean:false >/dev/null 2>&1; then
      log "DBus request to power off adapter returned success"
      return 0
    else
      log "DBus request to power off adapter FAILED"
      return 1
    fi
  else
    # try busctl if available (system bus)
    if command -v busctl >/dev/null 2>&1; then
      # busctl call to set property (busctl syntax is more involved); try Set via busctl
      if busctl --system set-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered b 0 >/dev/null 2>&1; then
        log "busctl set-property Powered=false succeeded"
        return 0
      else
        log "busctl set-property Powered=false failed"
        return 1
      fi
    fi
  fi

  log "No suitable DBus tool found (dbus-send or busctl) or request failed"
  return 1
}

attempt_stop_bluetoothd() {
  log "Attempting to stop bluetoothd via systemctl or pkill (sudo required)"
  if has_sudo && command -v systemctl >/dev/null 2>&1; then
    if sudo systemctl stop bluetooth.service >/dev/null 2>&1; then
      log "sudo systemctl stop bluetooth.service succeeded"
      return 0
    else
      log "sudo systemctl stop bluetooth.service failed"
    fi
  fi

  if has_sudo; then
    if sudo pkill -f bluetoothd >/dev/null 2>&1; then
      log "sudo pkill bluetoothd succeeded"
      return 0
    else
      log "sudo pkill bluetoothd failed (maybe not running under that name)"
    fi
  fi

  # try non-root pkill (may fail)
  if pkill -f bluetoothd >/dev/null 2>&1; then
    log "pkill bluetoothd (no sudo) succeeded"
    return 0
  fi

  log "failed to stop bluetoothd"
  return 1
}

# If we detect ownership problem, ask the user (Style B)
if bluetoothd_owns_hci; then
  log "Detected bluetoothd owning HCI (pre-launch). Presenting takeover menu to user."
  show_takeover_menu
  read -r CHOICE
  case "$CHOICE" in
    1)
      if attempt_release_via_dbus; then
        echo "Requested bluetoothd to power-off adapter. Waiting briefly..."
        sleep 0.6
      else
        echo "DBus request to power-off adapter failed (see log)."
        log "User chose DBus release; attempt failed."
      fi
      ;;
    2)
      echo "Stopping bluetoothd with sudo (you will be prompted)..."
      if attempt_stop_bluetoothd; then
        echo "bluetoothd stopped (or signalled)."
        sleep 0.6
      else
        echo "Failed to stop bluetoothd (see log)."
        log "User chose stop bluetoothd; attempt failed."
      fi
      ;;
    *)
      echo "Cancelled. You can re-run when ready."
      log "User cancelled takeover."
      exit 1
      ;;
  esac
fi

# Start private DBus for our closure and ensure meshd uses it
if ! start_private_dbus; then
  log "Private DBus start failed. Will try to continue but behavior may be unreliable."
fi

# Launch meshd if not running (on the private bus)
is_meshd_running() {
  # check our private socket for well-known name; busctl against private socket not trivial;
  # instead check for meshd process launched from closure (simple heuristic)
  pgrep -f "meshd" >/dev/null 2>&1 && return 0
  return 1
}

if ! is_meshd_running; then
  log "meshd not running: attempting to launch closure meshd bound to private DBus"
  MESHD_STATE_DIR="$XDG_STATE_HOME/mesh"
  mkdir -p "$MESHD_STATE_DIR"

  if [ -x "$MESHD_BIN" ]; then
    # Provide DBUS_SYSTEM_BUS_ADDRESS so meshd binds to the private socket
    DBUS_SYSTEM_BUS_ADDRESS="unix:path=$PRIVATE_DBUS_SOCKET" \
      DBUS_SESSION_BUS_ADDRESS="unix:path=$PRIVATE_DBUS_SOCKET" \
      "$MESHD_BIN" --state-dir "$MESHD_STATE_DIR" >/dev/null 2>&1 &

    MESHD_PID=$!
    sleep 0.4
    if ps -p $MESHD_PID >/dev/null 2>&1; then
      log "Started meshd (pid=$MESHD_PID)"
    else
      log "Failed to start meshd (maybe binary incompatible); pid $MESHD_PID not running"
    fi
  else
    log "meshd binary not executable at $MESHD_BIN"
  fi
else
  log "meshd already running"
fi

# After attempting takeover and starting meshd, test if mesh-cfgclient can access HCI
if ! caps_check_hciconfig; then
  log "mesh-cfgclient still cannot access HCI after attempts"
  echo "Warning: mesh-cfgclient cannot access HCI. Check logs at $LOG"
  # try setcap if sudo present (but warn about store restrictions)
  if has_sudo; then
    echo "Attempting to set minimal capabilities using sudo (may fail on some filesystems)..."
    log "Attempting sudo setcap on closure binaries"
    if sudo setcap 'cap_net_raw,cap_net_admin+eip' "$CLOSURE_ROOT/bin/mesh-cfgclient" >/dev/null 2>&1; then
      log "setcap succeeded for mesh-cfgclient"
    else
      log "setcap failed for mesh-cfgclient (may be due to immutable store)."
    fi
    if [ -x "$CLOSURE_ROOT/bin/meshd" ]; then
      if sudo setcap 'cap_net_raw,cap_net_admin+eip' "$CLOSURE_ROOT/bin/meshd" >/dev/null 2>&1; then
        log "setcap succeeded for meshd"
      else
        log "setcap failed for meshd"
      fi
    fi
  else
    log "No sudo available to attempt setcap"
  fi
fi

# Optional firmware hint
if [ -d "$CLOSURE_ROOT/share/firmware" ]; then
  echo "Closure includes firmware. If kernel requires it, you may run:"
  echo "  sudo $CLOSURE_ROOT/bin/install-firmware $CLOSURE_ROOT"
  log "Firmware present in closure; user may install with install-firmware."
fi

# Ensure jq is available (download to user state dir if necessary)
if ! command -v jq >/dev/null 2>&1; then
  echo "jq is not available on host. Attempting to download a portable jq to $XDG_STATE_HOME/bin"
  mkdir -p "$XDG_STATE_HOME/bin"
  if [ -x "$CLOSURE_ROOT/bin/tool-fetcher" ]; then
    "$CLOSURE_ROOT/bin/tool-fetcher" "https://github.com/stedolan/jq/releases/download/jq-1.6/jq-linux64" "$XDG_STATE_HOME/bin/jq" || true
    chmod +x "$XDG_STATE_HOME/bin/jq" || true
    PATH="$XDG_STATE_HOME/bin:$PATH"
    log "Downloaded jq to $XDG_STATE_HOME/bin/jq"
  else
    log "tool-fetcher not available; cannot fetch jq"
  fi
fi

# Everything prepared. Exec the mesh-tui TUI.
log "Executing mesh-tui: $MESH_TUI_BIN $*"
exec "$MESH_TUI_BIN" "$@"

