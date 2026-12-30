#!/usr/bin/env bash
set -euo pipefail

# Clean uninstaller for armada-arm64-opt
if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: Run with sudo." >&2
    exit 1
fi

echo "==> Stopping and removing armada-arm64-opt services and configs..."
systemctl disable --now armada-arm64-isolator.service 2>/dev/null || true

rm -rf \
    /etc/armada-opt \
    /usr/libexec/armada-opt \
    /usr/bin/armada-opt-status \
    /etc/systemd/system/armada-arm64-isolator.service \
    /etc/systemd/system/user@.service.d/10-armada-opt-cpuset.conf \
    /etc/systemd/system/system.slice.d/10-armada-opt-little.conf \
    /etc/systemd/user/pipewire.service.d/10-armada-opt-little.conf \
    /etc/systemd/user/pipewire-pulse.service.d/10-armada-opt-little.conf \
    /etc/systemd/user/wireplumber.service.d/10-armada-opt-little.conf \
    /etc/environment.d/90-armada-opt-turnip.conf \
    /usr/lib64/libVkLayer_armada_gs_opt.so \
    /usr/share/vulkan/implicit_layer.d/VkLayer_armada_gs_opt.json \
    /etc/gamescope/scripts/90-armada-gs-lcd.lua \
    /etc/modprobe.d/90-armada-opt-bt.conf \
    /etc/udev/rules.d/61-armada-opt-bt-hidraw.rules \
    /etc/systemd/system/bluetooth.service.d/90-armada-opt-lowlat.conf \
    /etc/systemd/system/inputplumber.service.d/90-armada-opt-lowlat.conf \
    /etc/sysctl.d/99-armada-opt-vm-net.conf \
    /etc/tmpfiles.d/90-armada-opt-mm.conf \
    /etc/systemd/zram-generator.conf.d/99-armada-opt-zram.conf \
    /etc/udev/rules.d/60-armada-opt-storage.rules \
    /etc/systemd/system/user-.slice.d/90-armada-opt-tasks.conf \
    /etc/systemd/user/gamescope-session-plus@.service.d/90-armada-opt-tasks.conf \
    /etc/pipewire/pipewire.conf.d/99-armada-opt-hires.conf \
    /etc/wireplumber/wireplumber.conf.d/60-armada-opt-bluez-hq.conf \
    /etc/udev/rules.d/60-armada-opt-media.rules

if [ -f /etc/gamescope-session-plus/sessions.d/steam ] && grep -q 'gamescope-opt-wrapper' /etc/gamescope-session-plus/sessions.d/steam; then
    rm -f /etc/gamescope-session-plus/sessions.d/steam
fi

systemctl daemon-reload 2>/dev/null || true
udevadm control --reload-rules 2>/dev/null || true
echo "==> Removed cleanly. Reboot to restore stock defaults."
