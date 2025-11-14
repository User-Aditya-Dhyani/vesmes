#!/usr/bin/env bash
# run-mesh-tui.sh — hermetic launcher with auto-installer, mgmt takeover, 
# org.bluez.mesh owner eviction, private session bus for TUI/cfgclient.

set -euo pipefail

SELF="$(readlink -f "$0")"
CLOSURE_ROOT="$(dirname "$SELF")/.."

###############################################################################
# 0) Paths & runtime initialization
###############################################################################
UIDNUM="$(id -u)"
TIMESTAMP="$(date +%s)"

if [ -w /run ]; then
  RUNTIME_BASE="/run/mesh-tui-${UIDNUM}-${TIMESTAMP}"
else
  RUNTIME_BASE="$HOME/.local/state/mesh-tui-${TIMESTAMP}"
fi

DBUS_DIR="$RUNTIME_BASE/dbus"
LOGDIR="$RUNTIME_BASE/logs"
MESHD_STATE="$RUNTIME_BASE/mesh-state"

mkdir -p "$DBUS_DIR" "$LOGDIR" "$MESHD_STATE"

RUN_LOG="$LOGDIR/run.log"
MESHD_LOG="$LOGDIR/meshd.log"
DBUS_LOG="$LOGDIR/dbus.log"

log() { printf '%s %s\n' "$(date -Is)" "$*" >> "$RUN_LOG"; }
tt() { printf '[mesh-tui] %s\n' "$*" >&2; }

log "=== mesh-tui run start ==="

###############################################################################
# 1) hermetic env
###############################################################################
export PATH="$CLOSURE_ROOT/bin:$PATH"
export LD_LIBRARY_PATH="$CLOSURE_ROOT/lib:$CLOSURE_ROOT/lib64:${LD_LIBRARY_PATH:-}"
export BLUETOOTH_PLUGIN_DIR="$CLOSURE_ROOT/libexec/bluetooth"

MESHD_BIN="$CLOSURE_ROOT/bin/bluetooth-meshd"
CFG_BIN="$CLOSURE_ROOT/bin/mesh-cfgclient"
TUI_BIN="$CLOSURE_ROOT/bin/mesh-tui"
INSTALLER="$CLOSURE_ROOT/bin/mesh-tui-install-system-support"
UNINSTALLER="$CLOSURE_ROOT/bin/mesh-tui-uninstall-system-support"

###############################################################################
# 2) Check system support; run installer automatically if missing
###############################################################################
if [ ! -f /etc/dbus-1/system.d/mesh-tui-bluetooth-meshd.conf ]; then
  tt "Installing system support (dbus policy + AppArmor)…"
  log "missing dbus policy; invoking installer"
  "$INSTALLER" || {
    echo "[mesh-tui] installer failed" >&2
    exit 1
  }
  tt "System support installed."
fi

###############################################################################
# 3) mgmt owners detection + org.bluez.mesh owner eviction
###############################################################################
mgmt_free() {
  if command -v ss >/dev/null 2>&1; then
    sudo ss -xp | grep -qi bluetooth && return 1
  fi
  return 0
}

list_mgmt_owner_pids() {
  sudo ss -xp | grep bluetooth | perl -nle 'while (/pid=(\d+)/g){print $1}' | tr '\n' ' '
}

find_org_bluez_mesh_owner_pid() {
  if command -v busctl >/dev/null 2>&1; then
    unique=$(busctl --system call org.freedesktop.DBus / org.freedesktop.DBus GetNameOwner s org.bluez.mesh \
      2>/dev/null | sed -n 's/.*"\([^"]\+\)".*/\1/p')
    if [ -n "$unique" ]; then
      pid=$(busctl --system call org.freedesktop.DBus / org.freedesktop.DBus GetConnectionUnixProcessID s "$unique" \
        2>/dev/null | tr -cd '0-9')
      [ -n "$pid" ] && echo "$pid" && return 0
    fi
  fi

  # fallback: mgmt owner
  for p in $(list_mgmt_owner_pids); do
    cmd=$(ps -p "$p" -o cmd= || true)
    if echo "$cmd" | grep -E -q 'bluetoothd|bluetooth-meshd|bluez'; then
      echo "$p"
      return 0
    fi
  done
  return 1
}

ensure_org_bluez_mesh_not_owned() {
  log "checking org.bluez.mesh ownership"
  owner=$(find_org_bluez_mesh_owner_pid || true)

  [ -z "$owner" ] && return 0

  if command -v busctl >/dev/null 2>&1; then
    uniq=$(busctl --system call org.freedesktop.DBus / org.freedesktop.DBus GetNameOwner s org.bluez.mesh \
      2>/dev/null | sed -n 's/.*"\([^"]\+\)".*/\1/p')
    if [ -n "$uniq" ]; then
      busctl --system call "$uniq" / org.freedesktop.DBus.Peer Quit >/dev/null 2>&1 || true
      sleep 0.5
      [ -z "$(find_org_bluez_mesh_owner_pid || true)" ] && return 0
    fi
  fi

  sudo kill "$owner" 2>/dev/null || true
  sleep 0.6
  [ -z "$(find_org_bluez_mesh_owner_pid || true)" ] && return 0

  sudo kill -9 "$owner" 2>/dev/null || true
  sleep 0.6
  [ -z "$(find_org_bluez_mesh_owner_pid || true)" ] && return 0

  return 1
}

attempt_takeover_full() {
  log "attempting mgmt takeover"

  if command -v btmgmt >/dev/null 2>&1; then
    btmgmt power off >/dev/null 2>&1 || true
    sleep 0.3
    mgmt_free && return 0
  fi

  if command -v sudo >/dev/null 2>&1; then
    sudo systemctl stop bluetooth.service >/dev/null 2>&1 || true
    sleep 0.3
    mgmt_free && return 0
  fi

  for pid in $(list_mgmt_owner_pids); do
    sudo kill "$pid" 2>/dev/null || true
    sleep 0.3
    mgmt_free && return 0
    sudo kill -9 "$pid" 2>/dev/null || true
    sleep 0.3
    mgmt_free && return 0
  done

  if command -v sudo >/dev/null 2>&1; then
    sudo modprobe -r btusb 2>/dev/null || true
    sleep 0.4
    sudo modprobe btusb 2>/dev/null || true
    sleep 0.6
    mgmt_free && return 0
  fi

  return 1
}

###############################################################################
# 4) private DBus session for TUI/cfgclient
###############################################################################
DBUS_CONF_ORIG="$CLOSURE_ROOT/share/mesh-tui/dbus-minimal.conf"
DBUS_CONF="$DBUS_DIR/dbus.conf"
DBUS_SOCKET="$DBUS_DIR/dbus.sock"

PRIVATE_DBUS=true
if [ ! -f "$DBUS_CONF_ORIG" ]; then
  PRIVATE_DBUS=false
else
  sed "s|@DBUS_SOCKET@|$DBUS_SOCKET|g" "$DBUS_CONF_ORIG" > "$DBUS_CONF"
  dbus-daemon --config-file="$DBUS_CONF" --fork --print-address >"$DBUS_LOG" 2>&1 || PRIVATE_DBUS=false
  sleep 0.2
  [ ! -S "$DBUS_SOCKET" ] && PRIVATE_DBUS=false
fi

if $PRIVATE_DBUS; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$DBUS_SOCKET"
else
  unset DBUS_SESSION_BUS_ADDRESS
fi

###############################################################################
# 5) ensure system bus org.bluez.mesh free
###############################################################################
if ! ensure_org_bluez_mesh_not_owned; then
  tt "Warning: could not evict existing org.bluez.mesh owner"
fi

if ! mgmt_free; then
  tt "Adapter in use; taking over…"
  attempt_takeover_full || log "mgmt takeover failed; continuing anyway"
fi

###############################################################################
# 5.5) Ensure adapter is powered on (required for mesh to function)
###############################################################################
if command -v btmgmt >/dev/null 2>&1; then
  tt "Powering on Bluetooth adapter…"
  sudo btmgmt power on >/dev/null 2>&1 || true
  sudo btmgmt le on    >/dev/null 2>&1 || true
fi

###############################################################################
# 6) start hermetic meshd (user → root fallback)
###############################################################################
log "starting hermetic meshd"

env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_SYSTEM_BUS_ADDRESS \
  "$MESHD_BIN" --storage "$MESHD_STATE" --nodetach >>"$MESHD_LOG" 2>&1 &
MESHD_PID=$!

sleep 0.7
if ! ps -p "$MESHD_PID" >/dev/null 2>&1; then
  log "user meshd failed, escalating"
  sudo sh -c "nohup env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_SYSTEM_BUS_ADDRESS \
    PATH=\"$PATH\" LD_LIBRARY_PATH=\"$LD_LIBRARY_PATH\" \
    \"$MESHD_BIN\" --storage \"$MESHD_STATE\" --nodetach >> \"$MESHD_LOG\" 2>&1 &"
  sleep 0.8
  MESHD_PID="$(pgrep -n -f "$(basename "$MESHD_BIN")" || true)"
fi

[ -z "$MESHD_PID" ] && { echo "meshd failed; see $MESHD_LOG"; exit 1; }

###############################################################################
# 7) wait for D-Bus registration
###############################################################################
for i in {1..15}; do
  grep -q 'Request name failed' "$MESHD_LOG" && {
    tt "meshd failed to claim org.bluez.mesh"
    exit 1
  }
  grep -q 'D-Bus ready' "$MESHD_LOG" && break
  sleep 0.5
done

###############################################################################
# 8) Launch TUI
###############################################################################
tt "Launching TUI…"
exec "$TUI_BIN" "$@"

