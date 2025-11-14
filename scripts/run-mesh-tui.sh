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

# Hermetic env (closure-first)
export PATH="$CLOSURE_ROOT/bin:$PATH"
export LD_LIBRARY_PATH="$CLOSURE_ROOT/lib:$CLOSURE_ROOT/lib64:${LD_LIBRARY_PATH:-}"
export BLUETOOTH_PLUGIN_DIR="$CLOSURE_ROOT/libexec/bluetooth"

MESHD_BIN="$CLOSURE_ROOT/bin/bluetooth-meshd"
CFG_BIN="$CLOSURE_ROOT/bin/mesh-cfgclient"
TUI_BIN="$CLOSURE_ROOT/bin/mesh-tui"

MESHD_PID_USER=""
MESHD_PID_ROOT=""

cleanup() {
  log "cleanup: invoked"
  if [ -n "$MESHD_PID_USER" ] && ps -p "$MESHD_PID_USER" >/dev/null 2>&1; then
    log "cleanup: killing user meshd pid $MESHD_PID_USER"
    kill "$MESHD_PID_USER" || true
  fi
  if [ -n "$MESHD_PID_ROOT" ] && ps -p "$MESHD_PID_ROOT" >/dev/null 2>&1; then
    log "cleanup: killing root meshd pid $MESHD_PID_ROOT (via sudo)"
    sudo kill "$MESHD_PID_ROOT" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

###############################################################################
# Private session DBus for UI & cfgclient
###############################################################################
DBUS_SOCKET="$DBUS_DIR/dbus.sock"
DBUS_CONF_ORIG="$CLOSURE_ROOT/share/mesh-tui/dbus-minimal.conf"
DBUS_CONF="$DBUS_DIR/dbus.conf"

[ -f "$DBUS_CONF_ORIG" ] || { echo "Missing dbus-minimal.conf: $DBUS_CONF_ORIG" >&2; exit 1; }
sed "s|@DBUS_SOCKET@|$DBUS_SOCKET|" "$DBUS_CONF_ORIG" > "$DBUS_CONF"

# Private session: TUI & cfgclient
export DBUS_SESSION_BUS_ADDRESS="unix:path=$DBUS_SOCKET"

# IMPORTANT: do NOT override DBUS_SYSTEM_BUS_ADDRESS; meshd must attach to the real system bus
unset DBUS_SYSTEM_BUS_ADDRESS

dbus-daemon --config-file="$DBUS_CONF" --fork
sleep 0.2
if [ ! -S "$DBUS_SOCKET" ]; then
  log "ERROR: Private DBus socket not created at $DBUS_SOCKET"
  echo "DBus failed; check $LOGFILE"
  exit 1
fi
log "Private DBus started at $DBUS_SOCKET"

###############################################################################
# Helpers for mgmt / org.bluez.mesh ownership detection
###############################################################################
mgmt_free() {
  if sudo ss -xp | grep -q bluetooth; then return 1; fi
  return 0
}

list_mgmt_owner_pids() {
  sudo ss -xp | grep bluetooth || true
  sudo ss -xp | grep bluetooth | perl -nle 'while (/pid=(\d+)/g) { print $1 }' | tr '\n' ' '
}

# busctl-based discovery of org.bluez.mesh owner pid (preferred)
find_org_bluez_mesh_owner_pid() {
  if command -v busctl >/dev/null 2>&1; then
    owner=$(busctl --system call org.freedesktop.DBus / org.freedesktop.DBus GetNameOwner s org.bluez.mesh 2>/dev/null || true)
    unique=$(echo "$owner" | tr -d '\n' | sed -n 's/.*"\([^"]\+\)".*/\1/p' || true)
    if [ -n "$unique" ]; then
      pid_out=$(busctl --system call org.freedesktop.DBus / org.freedesktop.DBus GetConnectionUnixProcessID s "$unique" 2>/dev/null || true)
      pid=$(echo "$pid_out" | tr -cd '0-9' || true)
      [ -n "$pid" ] && { echo "$pid"; return 0; }
    fi
  fi
  # fallback: pick mgmt owner whose command looks like BlueZ/mesh
  owners=$(list_mgmt_owner_pids)
  for p in $owners; do
    cmd=$(ps -p "$p" -o cmd= 2>/dev/null || true)
    if echo "$cmd" | grep -E -q 'bluetooth-meshd|bluetoothd|bluez'; then
      echo "$p"; return 0
    fi
  done
  for p in $owners; do echo "$p"; return 0; done
  return 1
}

###############################################################################
# Policy B: polite shutdown of org.bluez.mesh owner, escalate if needed
###############################################################################
ensure_org_bluez_mesh_not_owned() {
  log "ensure: checking org.bluez.mesh ownership"
  owner_pid=$(find_org_bluez_mesh_owner_pid || true)
  if [ -z "$owner_pid" ]; then
    log "ensure: no owner found"
    return 0
  fi

  log "ensure: owner pid=$owner_pid detected; attempting polite Quit via busctl (if available)"
  if command -v busctl >/dev/null 2>&1; then
    owner_unique=$(busctl --system call org.freedesktop.DBus / org.freedesktop.DBus GetNameOwner s org.bluez.mesh 2>/dev/null || true)
    owner_unique=$(echo "$owner_unique" | tr -d '\n' | sed -n 's/.*"\([^"]\+\)".*/\1/p' || true)
    if [ -n "$owner_unique" ]; then
      log "ensure: calling $owner_unique / org.freedesktop.DBus.Peer.Quit"
      if busctl --system call "$owner_unique" / org.freedesktop.DBus.Peer Quit >/dev/null 2>&1; then
        sleep 0.4
        new_pid=$(find_org_bluez_mesh_owner_pid || true)
        [ -z "$new_pid" ] && { log "ensure: polite Quit succeeded"; return 0; }
        log "ensure: owner still present after polite Quit (pid=$new_pid)"
      else
        log "ensure: busctl Quit call failed or not implemented"
      fi
    fi
  fi

  # SIGTERM (polite)
  if kill -0 "$owner_pid" >/dev/null 2>&1; then
    log "ensure: SIGTERM pid $owner_pid"
    if [ "$(id -u)" -eq 0 ]; then
      kill "$owner_pid" >/dev/null 2>&1 || true
    elif command -v sudo >/dev/null 2>&1; then
      sudo kill "$owner_pid" >/dev/null 2>&1 || true
    else
      kill "$owner_pid" >/dev/null 2>&1 || true
    fi
    sleep 0.6
    new_pid=$(find_org_bluez_mesh_owner_pid || true)
    [ -z "$new_pid" ] && { log "ensure: SIGTERM succeeded"; return 0; }
    log "ensure: pid $owner_pid still present after SIGTERM"
  else
    log "ensure: owner pid $owner_pid not present upon re-check"
    return 0
  fi

  # SIGKILL (escalate)
  log "ensure: escalating to SIGKILL pid $owner_pid"
  if command -v sudo >/dev/null 2>&1; then
    sudo kill -9 "$owner_pid" >/dev/null 2>&1 || true
  else
    kill -9 "$owner_pid" >/dev/null 2>&1 || true
  fi
  sleep 0.6
  new_pid=$(find_org_bluez_mesh_owner_pid || true)
  if [ -z "$new_pid" ]; then
    log "ensure: SIGKILL removed owner"
    return 0
  fi

  log "ensure: owner still present after SIGKILL (pid=$new_pid); giving up"
  return 1
}

###############################################################################
# Conservative mgmt takeover (HCI owner) - same staged escalation as before
###############################################################################
attempt_takeover_full() {
  log "takeover: beginning"

  if command -v btmgmt >/dev/null 2>&1; then
    log "takeover: try non-root btmgmt power off"
    if btmgmt power off >/dev/null 2>&1; then sleep 0.2; mgmt_free && { log "takeover: freed (btmgmt non-root)"; return 0; } fi
  fi

  if command -v dbus-send >/dev/null 2>&1; then
    log "takeover: try dbus-send (system bus) to power off"
    dbus-send --system --print-reply --dest=org.bluez /org/bluez/hci0 \
      org.freedesktop.DBus.Properties.Set string:"org.bluez.Adapter1" string:"Powered" variant:boolean:false >/dev/null 2>&1 || true
    sleep 0.3
    mgmt_free && { log "takeover: freed (dbus-send)"; return 0; }
  fi

  if command -v sudo >/dev/null 2>&1 && command -v btmgmt >/dev/null 2>&1; then
    log "takeover: try sudo btmgmt power off"
    if sudo btmgmt power off >/dev/null 2>&1; then sleep 0.3; mgmt_free && { log "takeover: freed (sudo btmgmt)"; return 0; } fi
  fi

  if command -v systemctl >/dev/null 2>&1 && command -v sudo >/dev/null 2>&1; then
    log "takeover: try sudo systemctl stop bluetooth.service"
    sudo systemctl stop bluetooth.service >/dev/null 2>&1 || true
    sleep 0.4
    mgmt_free && { log "takeover: freed (systemctl stop)"; return 0; }
  fi

  log "takeover: inspect ss -xp for mgmt owners"
  owners=$(list_mgmt_owner_pids)
  if [ -n "$owners" ]; then
    log "takeover: mgmt owners: $owners"
    for pid in $owners; do
      if [ -n "${MESHD_PID_ROOT:-}" ] && [ "$pid" = "$MESHD_PID_ROOT" ]; then log "takeover: skipping root meshd $pid"; continue; fi
      if [ -n "${MESHD_PID_USER:-}" ] && [ "$pid" = "$MESHD_PID_USER" ]; then log "takeover: skipping user meshd $pid"; continue; fi

      cmd=$(ps -p "$pid" -o pid,uid,cmd --no-headers 2>/dev/null | sed -n '1p' || true)
      log "takeover: owner pid $pid -> $cmd (trying SIGTERM)"
      if kill -0 "$pid" >/dev/null 2>&1; then
        if command -v sudo >/dev/null 2>&1; then sudo kill "$pid" >/dev/null 2>&1 || true; else kill "$pid" >/dev/null 2>&1 || true; fi
      fi
      sleep 0.3
      mgmt_free && { log "takeover: freed after SIGTERM of $pid"; return 0; }
      if kill -0 "$pid" >/dev/null 2>&1; then
        log "takeover: escalating to SIGKILL $pid"
        if command -v sudo >/dev/null 2>&1; then sudo kill -9 "$pid" >/dev/null 2>&1 || true; else kill -9 "$pid" >/dev/null 2>&1 || true; fi
      fi
      sleep 0.3
      mgmt_free && { log "takeover: freed after SIGKILL of $pid"; return 0; }
    done
  fi

  if command -v sudo >/dev/null 2>&1; then
    log "takeover: final attempt - btusb reload (disruptive)"
    sudo modprobe -r btusb >/dev/null 2>&1 || true; sleep 0.4; sudo modprobe btusb >/dev/null 2>&1 || true; sleep 0.6
    mgmt_free && { log "takeover: freed after btusb reload"; return 0; }
  fi

  log "takeover: failed"
  return 1
}

###############################################################################
# Prepare meshd log + state; ensure no existing org.bluez.mesh owner
###############################################################################
MESHD_LOG="$LOGDIR/meshd.log"
: > "$MESHD_LOG"
mkdir -p "$RUNTIME_DIR/mesh-state"

if ! ensure_org_bluez_mesh_not_owned; then
  echo "Warning: could not remove existing org.bluez.mesh owner; meshd may fail to register."
  log "ensure: could not remove org.bluez.mesh owner"
fi

# attempt takeover of mgmt/HCI if needed
if ! mgmt_free; then
  echo "Adapter appears in use; attempting takeover (polite escalation)."
  log "Adapter in-use: attempting takeover"
  attempt_takeover_full || log "takeover: final state: failed (continuing)"
fi

# ensure meshd exists
[ -x "$MESHD_BIN" ] || { echo "bluetooth-meshd missing at $MESHD_BIN" >&2; exit 1; }

###############################################################################
# Start bluetooth-meshd (user then sudo root). IMPORTANT: ensure meshd sees real system bus
###############################################################################
start_meshd_user() {
  log "Starting bluetooth-meshd (user) attached to system bus"
  # run with DBUS vars removed so it inherits the real system bus
  env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_SYSTEM_BUS_ADDRESS "$MESHD_BIN" --storage "$RUNTIME_DIR/mesh-state" --nodetach >> "$MESHD_LOG" 2>&1 &
  MESHD_PID_USER=$!
  sleep 0.6
}

start_meshd_root() {
  log "Starting bluetooth-meshd (root via sudo, detached) attached to system bus"
  if ! command -v sudo >/dev/null 2>&1; then log "sudo missing"; return 2; fi
  if ! sudo -v 2>/dev/null; then
    echo "sudo required to start bluetooth-meshd; please enter your password if prompted."
    if ! sudo -v; then echo "sudo auth failed"; return 3; fi
  fi

  pre_pids=$(pgrep -u root -f "$(basename "$MESHD_BIN")" || true)

  # Build env but ensure DBUS vars are removed
  ESC_PATH=$(printf '%q' "$PATH")
  ESC_LD=$(printf '%q' "$LD_LIBRARY_PATH")

  sudo sh -c "nohup env -u DBUS_SESSION_BUS_ADDRESS -u DBUS_SYSTEM_BUS_ADDRESS PATH=$ESC_PATH LD_LIBRARY_PATH=$ESC_LD \
    \"$MESHD_BIN\" --storage \"$RUNTIME_DIR/mesh-state\" --nodetach >> \"$MESHD_LOG\" 2>&1 &" || {
      log "sudo failed to invoke meshd"
      return 1
  }

  sleep 0.8
  post_pids=$(pgrep -u root -f "$(basename "$MESHD_BIN")" || true)
  new_pid=""
  for pid in $post_pids; do
    if ! echo "$pre_pids" | grep -q -w "$pid"; then new_pid="$pid"; break; fi
  done
  [ -z "$new_pid" ] && [ -n "$post_pids" ] && new_pid=$(echo "$post_pids" | tr ' ' '\n' | sort -n | tail -n 1)
  MESHD_PID_ROOT="$new_pid"
  [ -n "$MESHD_PID_ROOT" ] && { log "bluetooth-meshd started via sudo (pid=$MESHD_PID_ROOT)"; return 0; }
  log "no root meshd pid observed immediately after sudo start"; return 1
}

# start user meshd
start_meshd_user

if [ -z "${MESHD_PID_USER:-}" ] || ! ps -p "$MESHD_PID_USER" >/dev/null 2>&1; then
  log "user meshd not running; escalate to root meshd"
  command -v sudo >/dev/null 2>&1 && start_meshd_root || echo "User meshd couldn't start and sudo isn't available"
else
  sleep 0.6
  if grep -q -E "Controller hci .* not in use|Controller .* not in use" "$MESHD_LOG"; then
    log "user meshd did not acquire controller; killing and escalating"
    ps -p "$MESHD_PID_USER" >/dev/null 2>&1 && kill "$MESHD_PID_USER" || true
    sleep 0.2
    start_meshd_root || true
  fi
fi

if [ -z "${MESHD_PID_ROOT:-}" ] && ([ -z "${MESHD_PID_USER:-}" ] || ! ps -p "$MESHD_PID_USER" >/dev/null 2>&1); then
  echo "Failed to start bluetooth-meshd (user/root). See logs: $MESHD_LOG"
  tail -n 120 "$MESHD_LOG" || true
  exit 1
fi

log "bluetooth-meshd running (user pid=${MESHD_PID_USER:-}, root pid=${MESHD_PID_ROOT:-})"

# small wait for registration
sleep 0.6

# quick mesh-cfgclient test on the private session bus (safe)
if ! DBUS_SESSION_BUS_ADDRESS="unix:path=$DBUS_SOCKET" "$CFG_BIN" help >/dev/null 2>&1; then
  log "mesh-cfgclient didn't respond on private session bus; meshd may not be ready"
fi

log "Launching TUI with private session bus at $DBUS_SOCKET"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$DBUS_SOCKET"
exec "$TUI_BIN" "$@"

