#!/usr/bin/env bash
# Small helper to attempt to release/power-off adapter via system bus.
# Returns 0 on success, non-zero otherwise.

set -euo pipefail

if command -v dbus-send >/dev/null 2>&1; then
  dbus-send --system --print-reply --dest=org.bluez /org/bluez/hci0 \
    org.freedesktop.DBus.Properties.Set string:"org.bluez.Adapter1" string:"Powered" variant:boolean:false
  exit $?
fi

if command -v busctl >/dev/null 2>&1; then
  busctl --system set-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered b 0
  exit $?
fi

echo "No dbus-send or busctl found to attempt Release" >&2
exit 2

