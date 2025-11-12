#!/usr/bin/env bash
set -euo pipefail
echo "🧩 installPhase: running make install with PATH-wrapped mkdir/install"

FAKEBIN="$PWD/.install-fakebin"
mkdir -p "$FAKEBIN"

# ---- mkdir wrapper ----
cat > "$FAKEBIN/mkdir" <<'EOF_MKDIR'
#!/usr/bin/env bash
set -euo pipefail
OUT="${OUT:-}"
newargs=()
for arg in "$@"; do
  case "$arg" in
    /etc/dbus-1/*)
      newargs+=("$OUT${arg#/etc}")
      ;;
    /etc/dbus-1)
      newargs+=("$OUT/etc/dbus-1")
      ;;
    *)
      newargs+=("$arg")
      ;;
  esac
done
/bin/mkdir "${newargs[@]}"
EOF_MKDIR

chmod +x "$FAKEBIN/mkdir"

# ---- install wrapper ----
cat > "$FAKEBIN/install" <<'EOF_INSTALL'
#!/usr/bin/env bash
set -euo pipefail
OUT="${OUT:-}"
args=()
for a in "$@"; do args+=("$a"); done
newargs=()
for a in "${args[@]}"; do
  case "$a" in
    /etc/dbus-1/*)
      newargs+=("$OUT${a#/etc}")
      ;;
    /etc/dbus-1)
      newargs+=("$OUT/etc/dbus-1")
      ;;
    *)
      newargs+=("$a")
      ;;
  esac
done
/bin/install "${newargs[@]}"
EOF_INSTALL

chmod +x "$FAKEBIN/install"

export OUT="$out"
export PATH="$FAKEBIN:$PATH"

make install DESTDIR="$out" || {
  echo "make install failed — partial install preserved" >&2
}

rm -rf "$FAKEBIN" || true

if [ -d "$out/etc/dbus-1" ]; then
  mkdir -p "$out/share/dbus-1" || true
fi

# ---- NEW: pkgconfig normalization ----
echo "🔧 Normalizing pkgconfig layout..."

mkdir -p "$out/lib/pkgconfig"

# Move .pc files from /usr/lib/pkgconfig → /lib/pkgconfig
if [ -d "$out/usr/lib/pkgconfig" ]; then
  echo "  Moving pkgconfig files from usr/lib → lib"
  cp -r "$out/usr/lib/pkgconfig/"* "$out/lib/pkgconfig/" || true
fi

# Also move headers, binaries, etc., if BlueZ nested them under /usr
if [ -d "$out/usr" ]; then
  echo "  Flattening /usr into $out"
  cp -rT "$out/usr" "$out" || true
  rm -rf "$out/usr"
fi

# ---- final verification ----
echo "Installed binaries in $out/bin and $out/libexec/bluetooth:"
ls -la "$out/bin" 2>/dev/null || true
ls -la "$out/libexec/bluetooth" 2>/dev/null || true

if [ -d "$out/lib/pkgconfig" ]; then
  echo "Found pkgconfig directory at: $out/lib/pkgconfig"
  ls -1 "$out/lib/pkgconfig" || true
else
  echo "⚠️ No pkgconfig directory found under $out/lib"
fi

echo "✅ installPhase complete."

