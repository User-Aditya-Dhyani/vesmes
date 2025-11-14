#!/usr/bin/env bash
set -euo pipefail

echo "[uninstaller] Removing system support…"

sudo rm -f /etc/dbus-1/system.d/mesh-tui-bluetooth-meshd.conf

if [ -f /etc/apparmor.d/local/usr.lib.bluez.mesh ]; then
  sudo sed -i '/nix\/store.*bluetooth-meshd/d' /etc/apparmor.d/local/usr.lib.bluez.mesh
fi

sudo systemctl restart dbus || true
sudo systemctl restart apparmor || true

echo "[uninstaller] Completed."

