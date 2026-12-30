#!/usr/bin/env bash
set -euo pipefail

# Build a native Debian / Ubuntu (.deb) package for armada-arm64-opt
# Usage:
#   ./packaging/debian/build-deb.sh [preset-name] [output-dir]
# Example:
#   ./packaging/debian/build-deb.sh sm8250-adreno650 ./dist
#   ./packaging/debian/build-deb.sh generic-arm64 ./dist

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PRESET="${1:-generic-arm64}"
OUT_DIR="${2:-$REPO_ROOT/dist}"
PKG_VER="1.0.0"
PKG_NAME="armada-arm64-opt"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ROOT="$STAGE/${PKG_NAME}_${PKG_VER}_arm64"
mkdir -p "$ROOT/DEBIAN" "$OUT_DIR"

# Install selected preset into staging rootfs
"$REPO_ROOT/install.sh" --preset "$PRESET" --destdir "$ROOT"

# Debian/Ubuntu multiarch library path (/usr/lib/aarch64-linux-gnu)
if [ -d "$ROOT/usr/lib64" ]; then
    mkdir -p "$ROOT/usr/lib/aarch64-linux-gnu"
    mv "$ROOT/usr/lib64/"* "$ROOT/usr/lib/aarch64-linux-gnu/"
    rmdir "$ROOT/usr/lib64"
    if [ -f "$ROOT/usr/share/vulkan/implicit_layer.d/VkLayer_armada_gs_opt.json" ]; then
        sed -i 's|/usr/lib64/|/usr/lib/aarch64-linux-gnu/|g' "$ROOT/usr/share/vulkan/implicit_layer.d/VkLayer_armada_gs_opt.json"
    fi
fi

install -m 755 "$REPO_ROOT/scripts/probe-hardware.sh" "$ROOT/usr/bin/armada-opt-probe"

cat > "$ROOT/DEBIAN/control" <<EOF
Package: ${PKG_NAME}
Version: ${PKG_VER}
Section: utils
Priority: optional
Architecture: arm64
Maintainer: Tsifrokayf <https://github.com/Tsifrokayf/armada-arm64-opt>
Depends: python3, systemd, udev
Recommends: bluez, pipewire, wireplumber, systemd-zram-generator
Description: Universal ARM64 big.LITTLE gaming hardware optimizations (${PRESET})
 Modular hardware optimization kit for ARM64 Linux tablets and handhelds:
 big.LITTLE CPU isolator with dynamic Prime steering, Turnip/Adreno fixes,
 Gamescope rotated-composite 32x4 Vulkan layer, FEX Multiblock, Bluetooth
 gamepad low-latency, PipeWire Hi-Res audio, ZRAM/MGLRU, and UFS/NVMe tuning.
EOF

cat > "$ROOT/DEBIAN/conffiles" <<'EOF'
/etc/armada-opt/device.env
EOF

cat > "$ROOT/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
systemctl daemon-reload 2>/dev/null || true
systemctl enable armada-arm64-isolator.service 2>/dev/null || true
udevadm control --reload-rules 2>/dev/null || true
sysctl --system >/dev/null 2>&1 || true
echo "==> armada-arm64-opt installed! Run 'sudo armada-opt-probe --write /etc/armada-opt/device.env' to auto-tune for your device, then reboot."
EOF

cat > "$ROOT/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
systemctl disable --now armada-arm64-isolator.service 2>/dev/null || true
EOF

chmod 755 "$ROOT/DEBIAN/postinst" "$ROOT/DEBIAN/prerm"
OUT_DEB="$OUT_DIR/${PKG_NAME}_${PKG_VER}-${PRESET}_arm64.deb"
dpkg-deb --build --root-owner-group "$ROOT" "$OUT_DEB"
ls -lh "$OUT_DEB"
