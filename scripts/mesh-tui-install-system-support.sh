#!/usr/bin/env bash
set -euo pipefail

DBUS_POLICY="/etc/dbus-1/system.d/mesh-tui-bluetooth-meshd.conf"
APPARMOR_LOCAL="/etc/apparmor.d/local/usr.lib.bluez.mesh"
BACKUP_DIR="/etc/mesh-tui-backup-$(date +%s)"

sudo mkdir -p "$BACKUP_DIR"

echo "[installer] Installing system support…"

###############################################################################
# 1) DBus policy
###############################################################################
if [ -f "$DBUS_POLICY" ]; then
  sudo cp -a "$DBUS_POLICY" "$BACKUP_DIR/"
fi

sudo tee "$DBUS_POLICY" >/dev/null <<'EOF'
<!DOCTYPE busconfig PUBLIC
 "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="root">
    <allow own="org.bluez.mesh"/>
  </policy>
  <policy context="default">
    <allow own="org.bluez.mesh"/>
  </policy>
</busconfig>
EOF

###############################################################################
# 2) AppArmor local override
###############################################################################
sudo mkdir -p "$(dirname "$APPARMOR_LOCAL")"

if [ -f "$APPARMOR_LOCAL" ]; then
  sudo cp -a "$APPARMOR_LOCAL" "$BACKUP_DIR/"
fi

LINE="/nix/store/*/bluetooth-meshd ixr,"
sudo grep -qxF "$LINE" "$APPARMOR_LOCAL" 2>/dev/null || echo "$LINE" | sudo tee -a "$APPARMOR_LOCAL"

LINE2="/nix/store/*/mesh-tui-runtime/bin/bluetooth-meshd ixr,"
sudo grep -qxF "$LINE2" "$APPARMOR_LOCAL" 2>/dev/null || echo "$LINE2" | sudo tee -a "$APPARMOR_LOCAL"

###############################################################################
# 3) Reload services
###############################################################################
sudo systemctl restart dbus || true
if command -v apparmor_parser >/dev/null 2>&1; then
  sudo systemctl restart apparmor || true
fi

echo "[installer] Done. Backup at $BACKUP_DIR"

