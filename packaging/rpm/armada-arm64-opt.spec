%global preset %{?_preset:%{_preset}}%{!?_preset:generic-arm64}

Name:           armada-arm64-opt
Version:        1.0.0
Release:        1%{?dist}
Summary:        Universal ARM64 big.LITTLE gaming hardware optimizations
License:        MIT
URL:            https://github.com/Tsifrokayf/armada-arm64-opt
ExclusiveArch:  aarch64

BuildRequires:  gcc
BuildRequires:  make
BuildRequires:  python3
Requires:       python3
Requires:       systemd

%description
Modular hardware optimization kit for ARM64 Linux / Armada OS tablets and
handhelds: big.LITTLE CPU isolator with dynamic Prime steering, Turnip/Adreno
SMMU fixes, Gamescope rotated-composite 32x4 Vulkan layer, FEX Multiblock,
Bluetooth gamepad low-latency, PipeWire Hi-Res audio, ZRAM/MGLRU, and UFS/NVMe
queue tuning.

Build with a specific SoC preset via:
  rpmbuild -bb --define "_preset sm8250-adreno650" armada-arm64-opt.spec

%prep
# Expects source directory checked out at %{_sourcedir}/armada-arm64-opt or current tree

%build
make -C modules/03-gamescope-rotated-vk-layer clean all

%install
./install.sh --preset %{preset} --destdir %{buildroot}
install -Dm755 scripts/probe-hardware.sh %{buildroot}%{_bindir}/armada-opt-probe

%post
%systemd_post armada-arm64-isolator.service
udevadm control --reload-rules 2>/dev/null || true

%preun
%systemd_preun armada-arm64-isolator.service

%postun
%systemd_postun_with_restart armada-arm64-isolator.service

%files
%license LICENSE
%doc README.md README_EN.md PORTING_GUIDE_RU.md PORTING_GUIDE_EN.md
%config(noreplace) /etc/armada-opt/device.env
%{_bindir}/armada-opt-status
%{_bindir}/armada-opt-probe
/usr/libexec/armada-opt/
/etc/systemd/system/armada-arm64-isolator.service
/etc/systemd/system/user@.service.d/10-armada-opt-cpuset.conf
/etc/systemd/system/user-.slice.d/90-armada-opt-tasks.conf
/etc/systemd/user/gamescope-session-plus@.service.d/90-armada-opt-tasks.conf
/etc/environment.d/90-armada-opt-turnip.conf
/etc/armada/game-tweaks.json
/etc/modprobe.d/90-armada-opt-bt.conf
/etc/bluetooth/main.conf
/etc/bluetooth/input.conf
/etc/udev/rules.d/61-armada-opt-bt-hidraw.rules
/etc/udev/rules.d/60-armada-opt-storage.rules
/etc/udev/rules.d/60-armada-opt-media.rules
/etc/systemd/system/bluetooth.service.d/90-armada-opt-lowlat.conf
/etc/systemd/system/inputplumber.service.d/90-armada-opt-lowlat.conf
/etc/sysctl.d/99-armada-opt-vm-net.conf
/etc/tmpfiles.d/90-armada-opt-mm.conf
/etc/systemd/zram-generator.conf.d/99-armada-opt-zram.conf
/etc/pipewire/pipewire.conf.d/99-armada-opt-hires.conf
/etc/wireplumber/wireplumber.conf.d/60-armada-opt-bluez-hq.conf
%ghost /etc/systemd/system/system.slice.d/10-armada-opt-little.conf
%ghost /etc/systemd/user/pipewire.service.d/10-armada-opt-little.conf
%ghost /etc/systemd/user/pipewire-pulse.service.d/10-armada-opt-little.conf
%ghost /etc/systemd/user/wireplumber.service.d/10-armada-opt-little.conf
%ghost /usr/lib64/libVkLayer_armada_gs_opt.so
%ghost /usr/share/vulkan/implicit_layer.d/VkLayer_armada_gs_opt.json
%ghost /usr/libexec/armada-opt/gamescope-opt-wrapper
%ghost /etc/gamescope-session-plus/sessions.d/steam
%ghost /etc/gamescope/scripts/90-armada-gs-lcd.lua
