#!/usr/bin/env bash
set -euo pipefail

echo "[install-phase] Starting install..."

FAKEBIN="$PWD/.install-fakebin"
mkdir -p "$FAKEBIN"

###############################################################################
# mkdir wrapper
###############################################################################
cat > "$FAKEBIN/mkdir" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
OUT="${OUT:-}"
args=()
for a in "$@"; do
  case "$a" in
    /etc/*)
      args+=("$OUT${a#/etc}")
      ;;
    /var/*)
      args+=("$OUT${a#/var}")
      ;;
    *)
      args+=("$a")
      ;;
  esac
done
/bin/mkdir "${args[@]}"
EOF
chmod +x "$FAKEBIN/mkdir"

###############################################################################
# install wrapper
###############################################################################
cat > "$FAKEBIN/install" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
OUT="${OUT:-}"
args=()
for a in "$@"; do
  case "$a" in
    /etc/*)
      args+=("$OUT${a#/etc}")
      ;;
    /var/*)
      args+=("$OUT${a#/var}")
      ;;
    *)
      args+=("$a")
      ;;
  esac
done
/bin/install "${args[@]}"
EOF
chmod +x "$FAKEBIN/install"

export PATH="$FAKEBIN:$PATH"
export OUT="$out"

###############################################################################
# Execute upstream install into DESTDIR=$out
###############################################################################
make install DESTDIR="$out"

rm -rf "$FAKEBIN"

###############################################################################
# Flatten /usr
###############################################################################
if [ -d "$out/usr" ]; then
  echo "[install-phase] Flattening /usr into $out"
  cp -aT "$out/usr" "$out"
  rm -rf "$out/usr"
fi

###############################################################################
# Ensure dbus dirs exist
###############################################################################
mkdir -p "$out/etc/dbus-1" "$out/share/dbus-1"

###############################################################################
# Normalize pkgconfig dirs
###############################################################################
mkdir -p "$out/lib/pkgconfig"
for d in "$out/lib/pkgconfig" "$out/lib64/pkgconfig"; do
  if [ -d "$d" ]; then
    cp -a "$d/"* "$out/lib/pkgconfig/" 2>/dev/null || true
  fi
done

###############################################################################
# Display installed outputs
###############################################################################
echo "[install-phase] Final bin dir:"
ls -la "$out/bin" || true

echo "[install-phase] Final libexec/bluetooth:"
ls -la "$out/libexec/bluetooth" || true

echo "[install-phase] DONE"

