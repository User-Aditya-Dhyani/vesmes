{
  description = "mesh-tui (BlueZ 5.72) - hermetic Nix app: mesh-cfgclient wrapper + Rust TUI (sudo for minimal elevation)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-24.05";
    flake-utils.url = "github:numtide/flake-utils";
		rust-overlay.url = "github:oxalica/rust-overlay";
  };

  outputs = { self, nixpkgs, flake-utils, rust-overlay, ... }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { 
        inherit system; 
				overlays = [ (import rust-overlay) ];
        };
        stdenv = pkgs.stdenv;
        makeWrapper = pkgs.makeWrapper;


        ####################################################################
        # 1) Pin BlueZ 5.72 tarball
        ####################################################################
        bluez_5_72_src = pkgs.fetchurl {
          url = "https://www.kernel.org/pub/linux/bluetooth/bluez-5.72.tar.xz";
          # SHA256 (nix-prefetch-url)
          sha256 = "0vjk4ihywzv8k07bxq7clqgi2afrw54nfp0gcnxw35m98nipz7a9";
        };

				bluez_5_72 = stdenv.mkDerivation rec {
					pname = "bluez-5-72";
					version = "5.72";
					src = bluez_5_72_src;

					nativeBuildInputs = [
						pkgs.autoconf
						pkgs.automake
						pkgs.libtool
						pkgs.pkg-config
						pkgs.gettext
						pkgs.python3Packages.docutils
						pkgs.python3Packages.pygments
					];

					buildInputs = [
						pkgs.dbus
						pkgs.libusb
						pkgs.glib
						pkgs.udev
						pkgs.json_c
						pkgs.libical
						pkgs.readline
						pkgs.ncurses
						pkgs.ell
					];

					configureFlags = [
						"--localstatedir=/var"
						"--sysconfdir=/etc"
						"--enable-mesh"
						"--enable-sixaxis"
						"--enable-experimental"
						"--enable-library"
						"--with-dbusconfdir=$out/etc/dbus-1/system.d"
						"--with-dbusdatadir=$out/etc/dbus-1"
					];

					configurePhase = ''
						./configure --prefix=/usr ${pkgs.lib.concatStringsSep " " configureFlags}
					'';

					buildPhase = ''
						make -j${toString (if pkgs ? stdenv.hostPlatform && pkgs.stdenv.hostPlatform ? cores
							then pkgs.stdenv.hostPlatform.cores
							else (if pkgs.lib ? getCpuCores
								then pkgs.lib.getCpuCores
								else 4))}
					'';

preInstall = ''
  echo "🔎 preInstall: patching Makefiles for /etc/dbus-1 references"
  find . -type f \( -name 'Makefile' -o -name 'Makefile.in' -o -name 'Makefile.am' \) \
    -print0 | xargs -0 -r sed -i \
    -e "s|/etc/dbus-1/system.d|$out/etc/dbus-1/system.d|g" \
    -e "s|/etc/dbus-1/services|$out/etc/dbus-1/services|g" || true
'';

installPhase = builtins.readFile ./scripts/install-phase.sh;

					meta = with pkgs.lib; {
						description = "BlueZ 5.72 (built for mesh support, hermetic, with json-c)";
						license = licenses.gpl2Plus;
						platforms = platforms.linux;
					};
				};


        ####################################################################
        # 2) Build the Rust mesh-tui crate from this repo
        #    (the repo must contain Cargo.toml and src/)
        ####################################################################
				meshTuiCrate = let
					rustToolchain = pkgs.rust-bin.stable.latest.default;
					rustPlatform = pkgs.makeRustPlatform {
						cargo = rustToolchain;
						rustc = rustToolchain;
					};
				in
				rustPlatform.buildRustPackage rec {
					pname = "mesh-tui";
					version = "0.1.0";
					src = ./.;
					cargoLock = { lockFile = ./Cargo.lock; };

					# tools required for the build scripts / compile-time must be in nativeBuildInputs
					nativeBuildInputs = [
						pkgs.pkg-config   # -> used by libdbus-sys / build.rs
						pkgs.openssl
					];

					# libraries to link to at build/runtime
					buildInputs = [
						bluez_5_72       # ensure the bluez pkgconfig / headers are present in the build environment
						pkgs.dbus
						pkgs.libusb
						pkgs.glib
					];

					# Make sure the Rust build sees the .pc files from BlueZ + dbus/libusb
					preBuild = ''
						export PKG_CONFIG_PATH="${bluez_5_72}/lib/pkgconfig:${pkgs.dbus}/lib/pkgconfig:${pkgs.libusb}/lib/pkgconfig:${pkgs.glib}/lib/pkgconfig:$PKG_CONFIG_PATH"
						echo "PKG_CONFIG_PATH for build: $PKG_CONFIG_PATH"
					'';

					# keep other defaults (vendor / cargo hooks) intact
				};



        ####################################################################
        # 3) Compose hermetic runtime via symlinkJoin (bundle bluez, rust binary, libs)
        ####################################################################
        hermeticRuntime = pkgs.symlinkJoin {
          name = "mesh-tui-runtime";
          paths = [
            bluez_5_72        # contains mesh-cfgclient, meshd, libs
            meshTuiCrate      # compiled mesh-tui binary
            pkgs.dbus
            pkgs.libusb
            pkgs.glib
            pkgs.zlib
            pkgs.openssl
            pkgs.cacert
          ];
          buildInputs = [ makeWrapper pkgs.coreutils ];
          postBuild = ''
            mkdir -p $out/bin

            # Copy mesh-tui binary if present
            if [ -d ${meshTuiCrate}/bin ] && [ "${meshTuiCrate}" != "$out" ]; then
              cp -a ${meshTuiCrate}/bin/* $out/bin/ || true
            fi

            # small fetcher to use on systems lacking curl/wget
            cat > $out/bin/tool-fetcher <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
URL="$1"; DEST="$2"
if command -v curl >/dev/null 2>&1; then
  curl -fsSL --retry 3 "$URL" -o "$DEST"
elif command -v wget >/dev/null 2>&1; then
  wget -qO "$DEST" "$URL"
elif command -v busybox >/dev/null 2>&1 && busybox wget --help >/dev/null 2>&1; then
  busybox wget -qO "$DEST" "$URL"
else
  echo "No fetcher found (curl/wget/busybox). Cannot download $URL" >&2
  exit 2
fi
EOF
            chmod +x $out/bin/tool-fetcher

            # install helper: install-firmware (run with sudo when needed)
            cat > $out/bin/install-firmware <<'INSTALLFW'
#!/usr/bin/env bash
set -euo pipefail
if [ "$EUID" -ne 0 ]; then
  echo "install-firmware must be run as root (via sudo)." >&2
  exit 2
fi
# $1 = closure path (where firmware is bundled)
CLOSURE="$1"
SRC="$CLOSURE/share/firmware"
DST="/lib/firmware"
if [ ! -d "$SRC" ]; then
  echo "No firmware found inside closure ($SRC)" >&2
  exit 1
fi
mkdir -p "$DST"
cp -a "$SRC/"* "$DST/" || true
sync
echo "Firmware copied to $DST"
INSTALLFW
            chmod +x $out/bin/install-firmware

            # makeWrapper: create run-mesh-tui that sets closure environment and includes sudo prompts when needed
            makeWrapper ${meshTuiCrate}/bin/mesh-tui $out/bin/run-mesh-tui \
              --set PATH ${bluez_5_72}/bin:${pkgs.dbus}/bin:${pkgs.libusb}/bin:$PATH \
              --set LD_LIBRARY_PATH ${bluez_5_72}/lib:${pkgs.dbus}/lib:${pkgs.libusb}/lib:$LD_LIBRARY_PATH \
              --set XDG_DATA_HOME \"$HOME/.local/share/mesh-tui\" \
              --set XDG_STATE_HOME \"$HOME/.local/state/mesh-tui\"

            # replace the wrapper with a richer script that does detection & sudo use
            cat > $out/bin/run-mesh-tui <<'RUNEOF'
#!/usr/bin/env bash
set -euo pipefail
SELF="$(readlink -f "$0")"
CLOSURE_ROOT="$(dirname "$SELF")/.."
LOGDIR="''${XDG_STATE_HOME:-$HOME/.local/state}/mesh-tui"
mkdir -p "$LOGDIR"
LOG="$LOGDIR/run.log"
exec 3>>"$LOG"
echo "=== run-mesh-tui starting: $(date -u +"%Y-%m-%dT%H:%M:%SZ") ===" >&3

export LD_LIBRARY_PATH="''${CLOSURE_ROOT}/lib:''${CLOSURE_ROOT}/lib64:''${LD_LIBRARY_PATH:-}"
export PATH="''${CLOSURE_ROOT}/bin:$PATH"
export XDG_DATA_HOME="''${XDG_DATA_HOME:-$HOME/.local/share}/mesh-tui"
export XDG_STATE_HOME="''${XDG_STATE_HOME:-$HOME/.local/state}/mesh-tui"
mkdir -p "$XDG_DATA_HOME" "$XDG_STATE_HOME"

echo "PATH=$PATH" >&3
echo "LD_LIBRARY_PATH=$LD_LIBRARY_PATH" >&3

# helper functions
has_sudo() { command -v sudo >/dev/null 2>&1; }
run_sudo() {
  if has_sudo; then
    sudo "$@"
  else
    echo "ERROR: sudo not found; cannot perform privileged operation." >&3
    echo "Please run this command as root: $*" >&2
    return 2
  fi
}

# check mesh-cfgclient presence
if ! command -v mesh-cfgclient >/dev/null 2>&1; then
  echo "mesh-cfgclient missing from closure PATH. Exiting." >&3
  echo "mesh-cfgclient missing" >&2
  exit 1
fi

# 1) RFKILL check: if bluetooth is hard/soft blocked, attempt to unblock via sudo
if command -v rfkill >/dev/null 2>&1; then
  if rfkill list bluetooth | grep -E \"(Soft|Hard) blocked: yes\" >/dev/null 2>&1; then
    echo "Bluetooth appears blocked (rfkill). Attempting to unblock via sudo..." >&3
    if has_sudo; then
      echo "Running: sudo rfkill unblock bluetooth" >&3
      sudo rfkill unblock bluetooth || echo "rfkill unblock failed" >&3
      sleep 0.3
    else
      echo "No sudo on system. Informing user: please run 'sudo rfkill unblock bluetooth'." >&3
      echo "Bluetooth blocked: run 'sudo rfkill unblock bluetooth'." >&2
    fi
  fi
else
  echo "rfkill not found on host. Skipping rfkill check." >&3
fi

# 2) DBus session: try system bus; if none, try starting dbus-launch session
DBUS_SYSTEM_SOCKET=\"/run/dbus/system_bus_socket\"
if [ ! -S \"$DBUS_SYSTEM_SOCKET\" ]; then
  echo \"System DBus socket not found; trying to start session bus if possible\" >&3
  if command -v dbus-launch >/dev/null 2>&1; then
    eval \"$(dbus-launch --sh-syntax --exit-with-session)\"
    echo \"Started dbus-launch session\" >&3
  else
    echo \"dbus-launch not available; libs may still work via system bus if present\" >&3
  fi
fi

# 3) Check if meshd running, else start closure's meshd in per-user state dir (no privileges)
is_meshd_running() {
  if command -v busctl >/dev/null 2>&1; then
    busctl --user --list-names 2>/dev/null | grep -q org.bluez.mesh && return 0 || true
  fi
  pgrep -f meshd >/dev/null 2>&1 && return 0 || return 1
}

if ! is_meshd_running; then
  echo \"meshd not running; trying to launch closure meshd\" >&3
  MESH_STATE_DIR=\"$XDG_STATE_HOME/mesh\"
  mkdir -p \"$MESH_STATE_DIR\"
  MESHD_BIN=\"$CLOSURE_ROOT/bin/meshd\"
  if [ -x \"$MESHD_BIN\" ]; then
    if \"$MESHD_BIN\" --help 2>&1 | grep -q -- --state-dir; then
      \"$MESHD_BIN\" --state-dir \"$MESH_STATE_DIR\" &
    else
      \"$MESHD_BIN\" &
    fi
    MESHD_PID=$!
    echo \"Started meshd (pid=$MESHD_PID)\" >&3
    sleep 0.4
  else
    echo \"meshd binary not available in closure\" >&3
  fi
else
  echo \"meshd already running\" >&3
fi

# 4) Check capabilities: if mesh-cfgclient or meshd need cap_net_raw/cap_net_admin and cannot open HCI,
#    we will prompt the user and suggest a sudo command. If sudo exists, we offer to run it.
check_caps_needed() {
  # Heuristic: try a harmless command that requires HCI access: mesh-cfgclient show (but not destructive)
  if mesh-cfgclient show >/dev/null 2>&1; then
    return 1 # no caps needed
  else
    return 0 # caps probably needed
  fi
}

if check_caps_needed; then
  echo \"mesh-cfgclient appears unable to access HCI - capabilities may be required.\" >&3
  MSG_CMD=\"sudo setcap 'cap_net_raw,cap_net_admin+eip' ''${CLOSURE_ROOT}/bin/mesh-cfgclient ''${CLOSURE_ROOT}/bin/meshd\"
  if has_sudo; then
    echo \"Attempting to run: $MSG_CMD\" >&3
    echo \"You will be prompted for your password to grant the minimal capabilities.\" >&3
    sudo setcap 'cap_net_raw,cap_net_admin+eip' \"''${CLOSURE_ROOT}/bin/mesh-cfgclient\" || echo \"setcap failed\" >&3
    sudo setcap 'cap_net_raw,cap_net_admin+eip' \"''${CLOSURE_ROOT}/bin/meshd\" || echo \"setcap failed\" >&3
  else
    echo \"No sudo found. Please run as admin: $MSG_CMD\" >&2
  fi
fi

# 5) Optional: if firmware missing, offer to copy firmware using install-firmware with sudo
#    (closure may include firmware under share/firmware)
if [ -d \"''${CLOSURE_ROOT}/share/firmware\" ]; then
  # quick heuristic: check kernel log for firmware request (skipped here); instead offer optional copy
  echo \"Closure includes firmware. If kernel requires it, you may run 'sudo ''${CLOSURE_ROOT}/bin/install-firmware ''${CLOSURE_ROOT}'\" >&3
fi

# 6) ensure jq is available; if not, try to download a portable jq into user state
if ! command -v jq >/dev/null 2>&1; then
  echo \"jq not found; attempting to fetch portable jq\" >&3
  mkdir -p \"$XDG_STATE_HOME/bin\"
  DEST=\"$XDG_STATE_HOME/bin/jq\"
  if [ -x \"$CLOSURE_ROOT/bin/tool-fetcher\" ]; then
    \"$CLOSURE_ROOT/bin/tool-fetcher\" \"https://github.com/stedolan/jq/releases/download/jq-1.6/jq-linux64\" \"$DEST\" || true
    chmod +x \"$DEST\" || true
    PATH=\"$XDG_STATE_HOME/bin:$PATH\"
    echo \"Downloaded jq to $DEST\" >&3
  else
    echo \"No tool-fetcher available; cannot download jq\" >&3
  fi
fi

# finally, exec the mesh-tui binary (interactive TUI)
exec \"''${CLOSURE_ROOT}/bin/mesh-tui\" \"$@\"
RUNEOF
            chmod +x $out/bin/run-mesh-tui

          '';
        };

        ####################################################################
        # 4) apps so users can `nix run github:you/mesh-tui`
        ####################################################################
			in {
				packages.default = hermeticRuntime;
				
				packages.bluez_5_72 = bluez_5_72;

				apps.default = {
					type = "app";
					program = "${hermeticRuntime}/bin/run-mesh-tui";
				};

				checks.default = pkgs.runCommand "flake-check-mesh-cfgclient" {
					buildInputs = [ hermeticRuntime pkgs.bash ];
				} ''
					if [ ! -x ${hermeticRuntime}/bin/mesh-cfgclient ]; then
						echo "ERROR: mesh-cfgclient missing from closure" >&2
						exit 1
					fi
					echo ok > $out
				'';

				devShells.default = pkgs.mkShell {
					buildInputs = [
						pkgs.rust-bin.stable.latest.default
						bluez_5_72
						pkgs.dbus
						pkgs.pkg-config
					];

					shellHook = ''
						# Try to locate the pkgconfig directory for BlueZ
						bluez_pc_path=""
						for d in \
							"${bluez_5_72}/lib/pkgconfig" \
							"${bluez_5_72}/lib64/pkgconfig" \
							"${bluez_5_72}/usr/lib/pkgconfig" \
							"${bluez_5_72}/usr/lib64/pkgconfig" \
							"${bluez_5_72}/share/pkgconfig"
						do
							if [ -d "$d" ]; then
								bluez_pc_path="$d"
								break
							fi
						done


						if [ -n "$bluez_pc_path" ]; then
							export PKG_CONFIG_PATH="$bluez_pc_path:$PKG_CONFIG_PATH"
						fi

						echo "Dev shell loaded: cargo build --release to produce mesh-tui"
						echo "PKG_CONFIG_PATH → $PKG_CONFIG_PATH"
					'';
				};

			});
}

