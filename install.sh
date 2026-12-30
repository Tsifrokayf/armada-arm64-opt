#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# armada-arm64-opt — Universal Modular Installer for ARM64 Linux / Armada OS
#
# Usage:
#   sudo ./install.sh --auto
#   sudo ./install.sh --preset sm8250-adreno650
#   sudo ./install.sh --env ./my-device.env --modules cpu,gpu,fex,bt,mm,audio
#   ./install.sh --auto --dry-run
# ==============================================================================

REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
PRESET=""
ENV_FILE=""
AUTO_PROBE=0
MODULES="all"
DRY_RUN=0
DESTDIR=""

usage() {
    cat <<'EOF'
armada-arm64-opt Universal Hardware Optimization Installer

Usage:
  sudo ./install.sh [options]

Options:
  --auto                     Auto-probe current ARM64 hardware & generate /etc/armada-opt/device.env
  --preset <name>            Use a preset from presets/ (e.g. sm8150-adreno640, sm8250-adreno650,
                             sm8350-sm8450-adreno660-730, sm8550-sm8650-adreno740-750, generic-arm64)
  --env <path>               Use a custom device.env file
  --modules <list>           Comma-separated modules to install (default: all):
                             cpu,gpu,gamescope,fex,bt,mm,audio
  --destdir <dir>            Install into an alternate rootfs directory (e.g. image/container build)
  --dry-run                  Show what would be installed without modifying the system
  -h, --help                 Show this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --auto) AUTO_PROBE=1; shift ;;
        --preset) PRESET="${2:?missing preset}"; shift 2 ;;
        --env) ENV_FILE="${2:?missing env file}"; shift 2 ;;
        --modules) MODULES="${2:?missing modules}"; shift 2 ;;
        --destdir) DESTDIR="${2:?missing destdir}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [ "$DRY_RUN" -eq 0 ] && [ -z "$DESTDIR" ] && [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo (or pass --dry-run / --destdir <rootfs>)." >&2
    exit 1
fi

if [ -n "$PRESET" ]; then
    ENV_FILE="$REPO_ROOT/presets/${PRESET%.env}.env"
    [ -f "$ENV_FILE" ] || { echo "ERROR: preset not found: $ENV_FILE" >&2; ls "$REPO_ROOT/presets/" >&2; exit 1; }
elif [ -z "$ENV_FILE" ]; then
    if [ "$AUTO_PROBE" -eq 1 ]; then
        ENV_FILE="$(mktemp)"
        trap 'rm -f "$ENV_FILE"' EXIT
        "$REPO_ROOT/scripts/probe-hardware.sh" --write "$ENV_FILE"
    else
        echo "ERROR: specify --auto, --preset <name>, or --env <file>." >&2
        usage >&2
        exit 2
    fi
fi

# shellcheck disable=SC1090
source "$ENV_FILE"

has_mod() {
    [ "$MODULES" = "all" ] && return 0
    echo ",$MODULES," | grep -q ",$1,"
}

install_file() {
    local mode="$1" src="$2" dst="${DESTDIR}$3"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] install -m $mode $src -> $dst"
        return 0
    fi
    mkdir -p "$(dirname "$dst")"
    install -m "$mode" "$src" "$dst"
}

render_tpl() {
    local src="$1" dst="$2"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] render $src -> ${DESTDIR}${dst}"
        return 0
    fi
    mkdir -p "$(dirname "${DESTDIR}${dst}")"
    python3 - "$src" "${DESTDIR}${dst}" <<'PY'
import os, sys
from pathlib import Path
src, dst = Path(sys.argv[1]), Path(sys.argv[2])
txt = src.read_text(encoding="utf-8")
tu_ovr = os.environ.get("TU_COHERENT_OVERRIDE", "auto")
libva = os.environ.get("LIBVA_DRIVER", "auto")
repls = {
    "@DEVICE_NAME@": os.environ.get("DEVICE_NAME", "generic-arm64"),
    "@LITTLE_CORES@": os.environ.get("LITTLE_CORES", "0-3"),
    "@TU_COHERENT_LINE@": f"tu_override_uncached_as_cache_coherent={tu_ovr}" if tu_ovr in ("true", "false") else "# tu_override_uncached_as_cache_coherent left at Mesa default",
    "@GAME_TWEAKS_TU_JSON@": f',\n      "tu_override_uncached_as_cache_coherent": "{tu_ovr}"' if tu_ovr in ("true", "false") else "",
    "@LIBVA_LINE@": f"LIBVA_DRIVER_NAME={libva}" if libva not in ("", "auto", "none") else "# LIBVA_DRIVER_NAME left at system default",
    "@ZRAM_SIZE_EXPR@": os.environ.get("ZRAM_SIZE_EXPR", "min(ram, 6144)"),
    "@ZRAM_MAX_MB@": os.environ.get("ZRAM_MAX_MB", "6144"),
    "@PW_QUANTUM@": os.environ.get("PW_QUANTUM", "480"),
    "@PW_MIN_QUANTUM@": os.environ.get("PW_MIN_QUANTUM", "240"),
    "@PW_MAX_QUANTUM@": os.environ.get("PW_MAX_QUANTUM", "1920"),
    "@PW_POW2@": os.environ.get("PW_POW2", "false"),
}
for k, v in repls.items():
    txt = txt.replace(k, v)
dst.write_text(txt, encoding="utf-8")
PY
}

export DEVICE_NAME LITTLE_CORES BIG_CORES PRIME_CORES TU_COHERENT_OVERRIDE LIBVA_DRIVER
export ZRAM_SIZE_EXPR ZRAM_MAX_MB PW_QUANTUM PW_MIN_QUANTUM PW_MAX_QUANTUM PW_POW2

echo "==> Installing armada-arm64-opt (profile=${DEVICE_NAME:-custom}, modules=$MODULES)"

# Base profile + status utility
install_file 644 "$ENV_FILE" "/etc/armada-opt/device.env"
install_file 755 "$REPO_ROOT/scripts/armada-opt-status" "/usr/bin/armada-opt-status"

# ---- Module 01: CPU Isolator & big.LITTLE offload ----
if has_mod cpu; then
    echo "  [+] Module 01: CPU isolator & big.LITTLE offload"
    install_file 755 "$REPO_ROOT/modules/01-cpu-isolator/armada-arm64-isolator" "/usr/libexec/armada-opt/armada-arm64-isolator"
    install_file 644 "$REPO_ROOT/modules/01-cpu-isolator/armada-arm64-isolator.service" "/etc/systemd/system/armada-arm64-isolator.service"
    install_file 644 "$REPO_ROOT/modules/01-cpu-isolator/user-cpuset-delegate.conf" "/etc/systemd/system/user@.service.d/10-armada-opt-cpuset.conf"
    if [ "${LITTLE_CORES:-auto}" != "auto" ] && [ "${LITTLE_CORES:-none}" != "none" ]; then
        render_tpl "$REPO_ROOT/modules/01-cpu-isolator/system.slice-little.conf.in" "/etc/systemd/system/system.slice.d/10-armada-opt-little.conf"
        for unit in pipewire pipewire-pulse wireplumber; do
            render_tpl "$REPO_ROOT/modules/01-cpu-isolator/audio-little.conf.in" "/etc/systemd/user/${unit}.service.d/10-armada-opt-little.conf"
        done
    fi
fi

# ---- Module 02: Adreno / Turnip GPU & Steam Frame VR-layer fix ----
if has_mod gpu; then
    echo "  [+] Module 02: Turnip GPU & Steam ARM64 game tweaks"
    render_tpl "$REPO_ROOT/modules/02-adreno-turnip/90-armada-turnip.conf.in" "/etc/environment.d/90-armada-opt-turnip.conf"
    render_tpl "$REPO_ROOT/modules/02-adreno-turnip/game-tweaks.json.in" "/etc/armada/game-tweaks.json"
fi

# ---- Module 03: Gamescope Rotated Composite 32x4 Vulkan Layer ----
if has_mod gamescope && [ "${ENABLE_GAMESCOPE_VK_LAYER:-0}" = "1" ]; then
    echo "  [+] Module 03: Gamescope rotated-composite 32x4 Vulkan layer"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] make -C $REPO_ROOT/modules/03-gamescope-rotated-vk-layer install DESTDIR=$DESTDIR"
    elif command -v gcc >/dev/null 2>&1 || command -v clang >/dev/null 2>&1; then
        make -C "$REPO_ROOT/modules/03-gamescope-rotated-vk-layer" clean all
        make -C "$REPO_ROOT/modules/03-gamescope-rotated-vk-layer" install DESTDIR="$DESTDIR"
    else
        echo "  [!] gcc/clang not found — skipping Vulkan layer compile (install gcc and run 'make install' in modules/03-gamescope-rotated-vk-layer/)" >&2
    fi
elif has_mod gamescope; then
    echo "  [~] Module 03: Gamescope VK layer skipped (ENABLE_GAMESCOPE_VK_LAYER=${ENABLE_GAMESCOPE_VK_LAYER:-0} in profile)"
fi

# ---- Module 04: FEX-Emu Multiblock JIT ----
if has_mod fex && [ "${ENABLE_FEX_MULTIBLOCK:-1}" = "1" ]; then
    echo "  [+] Module 04: FEX-Emu Multiblock=1"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "[dry-run] enable-multiblock.py ${DESTDIR}/usr/share/fex-emu/Config.json enable"
    else
        python3 "$REPO_ROOT/modules/04-fex-emu/enable-multiblock.py" "${DESTDIR}/usr/share/fex-emu/Config.json" enable
    fi
fi

# ---- Module 05: Bluetooth Gamepad Low-Latency Stack ----
if has_mod bt && [ "${BT_LOWLAT_ENABLE:-1}" = "1" ]; then
    echo "  [+] Module 05: Bluetooth gamepad low-latency (ERTM off, kernel hidp, hidraw, BLE 7.5ms)"
    install_file 644 "$REPO_ROOT/modules/05-bluetooth-lowlat/90-armada-bt.conf" "/etc/modprobe.d/90-armada-opt-bt.conf"
    install_file 644 "$REPO_ROOT/modules/05-bluetooth-lowlat/main.conf" "/etc/bluetooth/main.conf"
    install_file 644 "$REPO_ROOT/modules/05-bluetooth-lowlat/input.conf" "/etc/bluetooth/input.conf"
    install_file 644 "$REPO_ROOT/modules/05-bluetooth-lowlat/61-armada-bt-hidraw.rules" "/etc/udev/rules.d/61-armada-opt-bt-hidraw.rules"
    install_file 644 "$REPO_ROOT/modules/05-bluetooth-lowlat/bt-lowlat-service.conf" "/etc/systemd/system/bluetooth.service.d/90-armada-opt-lowlat.conf"
    install_file 644 "$REPO_ROOT/modules/05-bluetooth-lowlat/bt-lowlat-service.conf" "/etc/systemd/system/inputplumber.service.d/90-armada-opt-lowlat.conf"
fi

# ---- Module 06: Memory, ZRAM, UFS/NVMe Storage & TasksMax ----
if has_mod mm; then
    echo "  [+] Module 06: Memory (THP/MGLRU/ZRAM), UFS/NVMe queue, sysctl BBR & TasksMax=infinity"
    install_file 644 "$REPO_ROOT/modules/06-memory-storage-cgroups/99-armada-vm-net.conf" "/etc/sysctl.d/99-armada-opt-vm-net.conf"
    install_file 644 "$REPO_ROOT/modules/06-memory-storage-cgroups/90-armada-mm.conf" "/etc/tmpfiles.d/90-armada-opt-mm.conf"
    render_tpl "$REPO_ROOT/modules/06-memory-storage-cgroups/99-armada-zram.conf.in" "/etc/systemd/zram-generator.conf.d/99-armada-opt-zram.conf"
    install_file 644 "$REPO_ROOT/modules/06-memory-storage-cgroups/60-armada-storage-iosched.rules" "/etc/udev/rules.d/60-armada-opt-storage.rules"
    install_file 644 "$REPO_ROOT/modules/06-memory-storage-cgroups/90-armada-tasks.conf" "/etc/systemd/system/user-.slice.d/90-armada-opt-tasks.conf"
    install_file 644 "$REPO_ROOT/modules/06-memory-storage-cgroups/90-armada-tasks-service.conf" "/etc/systemd/user/gamescope-session-plus@.service.d/90-armada-opt-tasks.conf"
fi

# ---- Module 07: PipeWire Hi-Res + WirePlumber BT HQ + V4L2 VA-API ----
if has_mod audio; then
    echo "  [+] Module 07: PipeWire quantum + Hi-Res, WirePlumber LDAC HQ & Iris/Venus V4L2 rules"
    render_tpl "$REPO_ROOT/modules/07-audio-video/99-armada-pipewire-hires.conf.in" "/etc/pipewire/pipewire.conf.d/99-armada-opt-hires.conf"
    install_file 644 "$REPO_ROOT/modules/07-audio-video/60-armada-bluez-hq.conf" "/etc/wireplumber/wireplumber.conf.d/60-armada-opt-bluez-hq.conf"
    install_file 644 "$REPO_ROOT/modules/07-audio-video/60-qcom-iris-v4l2.rules" "/etc/udev/rules.d/60-armada-opt-media.rules"
fi

# Reload systemd/udev/sysctl when installing onto a live system
if [ "$DRY_RUN" -eq 0 ] && [ -z "$DESTDIR" ] && command -v systemctl >/dev/null 2>&1; then
    echo "==> Reloading systemd, udev, sysctl & tmpfiles..."
    systemctl daemon-reload
    has_mod cpu && systemctl enable --now armada-arm64-isolator.service || true
    sysctl --system >/dev/null 2>&1 || true
    systemd-tmpfiles --create /etc/tmpfiles.d/90-armada-opt-mm.conf 2>/dev/null || true
    udevadm control --reload-rules && udevadm trigger 2>/dev/null || true
fi

echo ""
echo "==> Done! Reboot once for full effect (ZRAM, BlueZ hidp, Gamescope layer), then run: armada-opt-status"
