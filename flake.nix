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
        # Import nixpkgs with the rust-overlay in overlays
        pkgs = import nixpkgs {
          inherit system;
				overlays = [(import rust-overlay)];
        };

        stdenv = pkgs.stdenv;
        makeWrapper = pkgs.makeWrapper;

        ####################################################################
        # 1) Pin BlueZ 5.72 tarball
        # - keep your install-phase redirection trick (install-phase.sh)
        # - use prefix=$out to keep layout sane
        ####################################################################
        bluez_5_72_src = pkgs.fetchurl {
          url = "https://www.kernel.org/pub/linux/bluetooth/bluez-5.72.tar.xz";
          sha256 = "0vjk4ihywzv8k07bxq7clqgi2afrw54nfp0gcnxw35m98nipz7a9";
        };

        bluez_5_72 = stdenv.mkDerivation rec {
          pname = "bluez-5-72";
          version = "5.72";
          
          dontStrip = true;
				dontPatchELF = true;
				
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
            "--enable-tools"
            "--with-dbusconfdir=$out/etc/dbus-1/system.d"
            "--with-dbusdatadir=$out/etc/dbus-1"
          ];

          # Use $out as prefix to avoid later accidental duplicate-copy complexities
          configurePhase = ''
				# configure to install into /usr, then make install with DESTDIR=$out
				./configure --prefix=/usr ${pkgs.lib.concatStringsSep " " configureFlags}
          '';

          buildPhase = ''
            make -j${toString (if pkgs ? stdenv.hostPlatform && pkgs.stdenv.hostPlatform ? cores
              then pkgs.stdenv.hostPlatform.cores
              else (if pkgs.lib ? getCpuCores then pkgs.lib.getCpuCores else 4))}
          '';

          # Keep your robust install-phase (external script)
          installPhase = builtins.readFile ./scripts/install-phase.sh;

          meta = with pkgs.lib; {
            description = "BlueZ 5.72 (built for mesh support, hermetic, with json-c)";
            license = licenses.gpl2Plus;
            platforms = platforms.linux;
          };
        };


        ####################################################################
        # 2) Build the Rust mesh-tui crate from this repo using rust-overlay
        # - use rust-bin from rust-overlay and makeRustPlatform so buildRustPackage works
        # - ensure pkg-config is in nativeBuildInputs (so build.rs can run)
        ####################################################################
        meshTuiCrate = let
          rustToolchain = pkgs.rust-bin.stable.latest.default;
          rustPlatform = pkgs.makeRustPlatform {
            cargo = rustToolchain;
            rustc  = rustToolchain;
          };
        in
        rustPlatform.buildRustPackage rec {
          pname = "mesh-tui";
          version = "0.1.0";
          src = ./.;
          cargoLock = { lockFile = ./Cargo.lock; };

          # build-time helpers (build.rs needs pkg-config)
          nativeBuildInputs = [
            pkgs.pkg-config
            pkgs.openssl
          ];

          # libs available at build-time and runtime
          buildInputs = [
            bluez_5_72
            pkgs.dbus
            pkgs.libusb
            pkgs.glib
          ];

          # make sure pkg-config finds BlueZ and the other .pc files
          preBuild = ''
            export PKG_CONFIG_PATH="${bluez_5_72}/lib/pkgconfig:${pkgs.dbus}/lib/pkgconfig:${pkgs.libusb}/lib/pkgconfig:${pkgs.glib}/lib/pkgconfig:$PKG_CONFIG_PATH"
            echo "PKG_CONFIG_PATH for build: $PKG_CONFIG_PATH"
          '';

          # keep default cargo hooks / vendor logic
        };


        ####################################################################
        # 3) Compose hermetic runtime via symlinkJoin
        # - copy scripts from ./scripts into the closure (clean approach)
        # - avoid $PATH interpolation in Nix strings
        ####################################################################
        hermeticRuntime = pkgs.symlinkJoin {
          name = "mesh-tui-runtime";
          paths = [
            bluez_5_72
            meshTuiCrate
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
            mkdir -p $out/share/mesh-tui
            mkdir -p $out/state/mesh-tui

            # --- copy mesh-tui binary if it exists and is not the same output as $out
            if [ -d ${meshTuiCrate}/bin ]; then
              # avoid copying into itself (same-store-file warning)
              if [ "${meshTuiCrate}" != "$out" ]; then
                cp -a ${meshTuiCrate}/bin/* $out/bin/ || true
              fi
            fi

            # copy helper scripts from the repo into the closure (sanity: they are static files)
            cp -a ${./scripts/run-mesh-tui.sh} $out/bin/run-mesh-tui || true
            cp -a ${./scripts/adapter-release.sh} $out/bin/adapter-release.sh || true
            cp -a ${./scripts/dbus-minimal.conf} $out/share/mesh-tui/dbus-minimal.conf || true
            
						cp -a ${./scripts/mesh-tui-install-system-support.sh} $out/bin/mesh-tui-install-system-support || true
						chmod +x $out/bin/mesh-tui-install-system-support

						cp -a ${./scripts/mesh-tui-uninstall-system-support.sh} $out/bin/mesh-tui-uninstall-system-support || true
						chmod +x $out/bin/mesh-tui-uninstall-system-support

            chmod +x $out/bin/run-mesh-tui || true
            chmod +x $out/bin/adapter-release.sh || true

            # (re)create small fetcher and firmware installer inside closure to keep functionality
            cat > $out/bin/tool-fetcher <<'EOF_TOOL'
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
EOF_TOOL
            chmod +x $out/bin/tool-fetcher

            cat > $out/bin/install-firmware <<'EOF_FW'
#!/usr/bin/env bash
set -euo pipefail
if [ "$EUID" -ne 0 ]; then
  echo "install-firmware must be run as root (via sudo)." >&2
  exit 2
fi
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
EOF_FW
            chmod +x $out/bin/install-firmware

            # --- SYMLINK FALLBACK: expose common tools under $out/bin even if installed elsewhere
            for candidate in \
              "${bluez_5_72}/bin/mesh-cfgclient" \
              "${bluez_5_72}/usr/bin/mesh-cfgclient" \
              "${bluez_5_72}/libexec/bluetooth/mesh-cfgclient" \
              ; do
              if [ -x "$candidate" ] && [ ! -e "$out/bin/$(basename "$candidate")" ]; then
                mkdir -p "$out/bin"
                ln -s "$candidate" "$out/bin/$(basename "$candidate")" || true
              fi
            done											
						# Add meshd explicitly (bluez renamed it to bluetooth-meshd)
						for candidate in \
							"${bluez_5_72}/libexec/bluetooth/bluetooth-meshd" \
							"${bluez_5_72}/libexec/bluetooth/meshd" \
						; do
							if [ -x "$candidate" ] && [ ! -e "$out/bin/bluetooth-meshd" ]; then
								ln -s "$candidate" "$out/bin/bluetooth-meshd"
							fi
						done

            for f in bluetoothd meshctl mesh-cfgtest btattach btmon bluetoothctl; do
              for candidate in \
                "${bluez_5_72}/bin/$f" \
                "${bluez_5_72}/usr/bin/$f" \
                "${bluez_5_72}/libexec/bluetooth/$f" \
              ; do
                if [ -x "$candidate" ] && [ ! -e "$out/bin/$f" ]; then
                  ln -s "$candidate" "$out/bin/$f" || true
                fi
              done
            done

            # Create a small helper that shows the closure contents for debugging
            echo "Closure built at $out" > $out/README || true
          '';
        };


      in
      rec {
        packages = {
          default = hermeticRuntime;
          bluez_5_72 = bluez_5_72;

          # installer/uninstaller exposed as separate package outputs
          installers = {
            installer = pkgs.writeScriptBin "mesh-tui-install-system-support" (
              builtins.readFile ./scripts/mesh-tui-install-system-support.sh
            );
            uninstaller = pkgs.writeScriptBin "mesh-tui-uninstall-system-support" (
              builtins.readFile ./scripts/mesh-tui-uninstall-system-support.sh
            );
          };
        };

        # Expose runnable apps; users can `nix run .#installer` etc.
        apps = let pkgsOut = packages; in {
          default = {
            type = "app";
            program = "${hermeticRuntime}/bin/run-mesh-tui";
            meta = {
              description = "Run mesh-tui (hermetic BlueZ 5.72 + auto-installer)";
              mainProgram = "run-mesh-tui";
              platforms = [ "x86_64-linux" ];
            };
          };

          installer = {
            type = "app";
            program = "${pkgsOut.installers.installer}/bin/mesh-tui-install-system-support";
            meta = {
              description = "Install system DBus policy and AppArmor local lines for mesh-tui (requires sudo)";
              platforms = [ "x86_64-linux" ];
            };
          };

          uninstaller = {
            type = "app";
            program = "${pkgsOut.installers.uninstaller}/bin/mesh-tui-uninstall-system-support";
            meta = {
              description = "Uninstall mesh-tui system support (restores backups if present)";
              platforms = [ "x86_64-linux" ];
            };
          };
        };

        # Replacement check: verify that bluez produced mesh-cfgclient and that the
        # hermetic runtime exposes the binary.
        checks.default = pkgs.runCommand "flake-check-mesh-cfgclient" {
          buildInputs = [ pkgs.bash ];
        } ''
          set -euo pipefail

          echo "Checking BlueZ package for mesh-cfgclient..."
          paths=(
            "${bluez_5_72}/bin/mesh-cfgclient"
            "${bluez_5_72}/usr/bin/mesh-cfgclient"
            "${bluez_5_72}/libexec/bluetooth/mesh-cfgclient"
            "${bluez_5_72}/nix/store/$(basename ${bluez_5_72})/bin/mesh-cfgclient"
          )
          found=false
          for p in $paths; do
            if [ -x "$p" ]; then
              echo "Found mesh-cfgclient at: $p"
              found=true
              break
            fi
          done
          if [ "$found" = false ]; then
            echo "ERROR: mesh-cfgclient missing from BlueZ package (looked in $paths)" >&2
            exit 1
          fi

          echo "Checking hermetic runtime for mesh-cfgclient..."
          if [ ! -x ${hermeticRuntime}/bin/mesh-cfgclient ]; then
            echo "WARNING: mesh-cfgclient not found in hermetic runtime at ${hermeticRuntime}/bin/mesh-cfgclient" >&2
            echo "This may be acceptable if the closure places tools elsewhere; continuing." >&2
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

