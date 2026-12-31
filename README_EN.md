# `armada-arm64-opt` — Universal ARM64 Hardware Optimization Kit for Armada OS & Linux Gaming

**[English](README_EN.md) | [Русский](README.md)**

A modular, hardware-verified suite of system, graphics, Bluetooth, audio, memory, and kernel optimizations for porting **[Armada OS](https://github.com/armada-os/armada)** / SteamOS-like ARM64 Linux (**Gamescope + Steam Big Picture + FEX-Emu + Proton ARM64 + Mesa Turnip/Panfrost + KDE Plasma**) to **any ARM64 tablet, handheld, or smartphone** (Snapdragon SM8150 / SM8250 / SM8350 / SM8450 / SM8550 / SM8650, Rockchip RK3588, MediaTek Dimensity, Exynos, etc.).

Distilled from live A/B hardware benchmarks on **[Xiaomi Pad 5 (`armada-nabu`)](https://github.com/Tsifrokayf/armada-nabu)**, stripped of device-specific hardcoding, parameterized via `/etc/armada-opt/device.env`, and paired with an automatic hardware probe **`scripts/probe-hardware.sh`**.

> **[Full Engineering Adaptation Guide for Porting to New Devices → PORTING_GUIDE_EN.md](PORTING_GUIDE_EN.md)**

---

## What's Inside (8 Independent Modules)

| Module | What It Optimizes | Measured Real-Hardware Impact | Target Devices |
|---|---|---|---|
| **`01-cpu-isolator`** | Auto-detects CPU tiers (`4+3+1`, `3+4+1`, `2+5+1`, `4+4`), hard-pins games to Big+Prime, dynamically steers hottest thread to Prime core, offloads OS/IRQ/Gamescope/Steam/PipeWire to LITTLE, percentage-scaled CPU/GPU/UFS floors + 15s debounce | Eliminates micro-stutters from FEX/Wine threads landing on slow E-cores and background `steamwebhelper` spikes | **All big.LITTLE ARM64 SoCs** |
| **`02-adreno-turnip`** | Disables `tu_override_uncached_as_cache_coherent=false` on non-coherent SMMU SoCs, disables Steam Frame VR layers (`rpo`/`fdm`), global `game-tweaks.json` | **`+5.4×` FPS** on Adreno 6xx (`4.2 → 22.8 FPS` in *FlatOut UC* 1440×900 Ultra) | **Qualcomm Adreno 6xx** (`false`), Adreno 7xx (`auto`) |
| **`03-gamescope-rotated-vk-layer`** | Zero-dependency C Vulkan layer `libVkLayer_armada_gs_opt.so` (compiles with just `gcc`/`clang`): `32×4` coalescing + SDR true-sRGB fast path for `Linear` (`8×8`), `FSR`, and `SGSR` (`16×16`) + LCD Lua profile | **`4.2×` faster `Linear`** (`11.33 → 2.68 ms`), **`2.7×` faster `FSR`** (`15.4 → 5.59 ms`), **`2.6×` faster `SGSR`** with 100% accurate sRGB & auto-HDR | **Portrait panels (`--force-orientation left/right`) on GPUs without `supports_uav_ubwc` (Adreno 6xx, Mali)** |
| **`04-fex-emu`** | Enables cross-block JIT `Multiblock=1` in `/usr/share/fex-emu/Config.json` | **`+47%` idle / `+29%` under 3D load** x86_64 CPU speedup (`4367 → 2965 ms` / `4314 → 3338 ms`) | **All ARM64 devices running FEX-Emu** |
| **`05-bluetooth-lowlat`** | `disable_ertm=1`, kernel `hidp.ko` (`UserspaceHID=false`), `/dev/hidraw*` `uaccess`, BLE `7.5 ms`, `MemorySwapMax=0`, `HCI Sniff` off, auto-probed `HCI_QoS_Setup` (`2.5 → 3.75 → 7.5 ms`), `FlushTO=10 ms`, `EV_ABS fuzz=0 & flat=0`, UART PM/IRQ + Wi-Fi BDF / BT FW extractor template | Halves BR/EDR gamepad polling from **`21–25 ms → 10–11 ms` (`92 Hz`, `0` spikes `>20 ms`)**, `3–6 ms` to Steam UI; **`+10..15 dBm`** Wi-Fi | **All ARM64 Linux (core stack) + Qualcomm WCN3990/6855** |
| **`06-memory-storage-cgroups`** | RAM-scaled `ZRAM zstd` (4/6/8/12+ GB), `THP=madvise`, `MGLRU min_ttl_ms=1000`, `sysctl` (TCP BBR + FQ + RFC 4821 `tcp_mtu_probing=1`, `vfs_cache_pressure=50`, `compaction=0`, `autogroup=0`), UFS/NVMe/eMMC `scheduler=none` + `rq_affinity=2`, `TasksMax=infinity` | `~5.5×` ZRAM compression, `0` Steam/Proton `fork()` failures, zero `kcompactd` stalls, reliable store downloads on reduced-MTU networks | **All ARM64 devices** |
| **`07-audio-video`** | PipeWire Hi-Res (`44.1–192 kHz`) aligned to hardware DMA period (QDSP6 `480` frames = `10 ms` or `512`), WirePlumber **LDAC HQ 990 kbps / LC3 / SBC-XQ / AAC**, udev `/dev/video-dec0` (Iris/Venus VA-API) | Half audio latency with **`0` xruns** under active gaming + hardware H.264/HEVC/VP9 decode | **All ARM64 devices + Qualcomm QDSP6/Iris/Venus** |
| **`08-kernel-tuning`** | Universal mainline kernel config overlay (`arm64-gaming-debloat.config`: strip FTRACE/SLUB_DEBUG, BBR, `sched_ext`+BTF, `ANDROID_BINDER_IPC_RUST`+`EROFS_FS`, gamepads, ZRAM ZSTD) + verified patches (`AdrenoBoost` devfreq, PMIC SDAM `-ERANGE` fix, example GPU OC DTS & SMB5 3A) + 2:1 USB-PD PPS daemon template | Faster FEX/Proton syscalls, Android container support (Lepton/Waydroid), sustained GPU/DDR clocks, working `/dev/rtc0` + fuel gauge, 33W+ fast charging | **Mainline Linux kernel porters** |

---

## Quick Start

### 1. Probe Your Device Hardware (Read-Only)
Run on your target ARM64 Linux device:
```bash
git clone https://github.com/Tsifrokayf/armada-arm64-opt.git
cd armada-arm64-opt
./scripts/probe-hardware.sh
```
This inspects CPU capacities, GPU `devfreq`, SMMU coherency (`non-coherent`), native display orientation, UFS/NVMe, BT UART IRQ, and RAM size, printing a ready-to-use `device.env`.

### 2. Install (Auto, Preset, or Selective)
```bash
# Option A: fully automatic based on live hardware probe
sudo ./install.sh --auto

# Option B: use a ready-made SoC preset
sudo ./install.sh --preset sm8250-adreno650          # Pad 6, Retroid Pocket 5, Y700 2022
sudo ./install.sh --preset sm8150-adreno640          # Pad 5, OnePlus 7/7T, Poco X3 Pro
sudo ./install.sh --preset sm8350-sm8450-adreno660-730
sudo ./install.sh --preset sm8550-sm8650-adreno740-750
sudo ./install.sh --preset generic-arm64             # RK3588, Dimensity, Exynos, etc.

# Option C: selective modules or dry-run preview
./install.sh --auto --dry-run
sudo ./install.sh --auto --modules cpu,fex,bt,mm,audio

# Option D: bake directly into a Containerfile / custom rootfs image
./install.sh --preset sm8250-adreno650 --destdir /path/to/rootfs
```

### 3. Native Distro Packages (NixOS, Arch, Ubuntu/Debian, Fedora)

In addition to `./install.sh`, native packaging is included for all 4 major Linux distro families:

- **NixOS (`flake.nix` + `packaging/nixos/module.nix`):**
  ```nix
  # In your flake.nix:
  inputs.armada-opt.url = "github:Tsifrokayf/armada-arm64-opt";

  # In your configuration.nix:
  imports = [ inputs.armada-opt.nixosModules.default ];
  services.armadaArm64Opt = {
    enable = true;
    deviceName = "sm8250-adreno650";
    littleCores = "0-3";
    bigCores = "4-7";
    primeCores = "7";
    turnip.disableCoherentOverride = true;   # true on Adreno 6xx, false on 740/750
    turnip.libvaDriver = "msm";
    gamescopeRotatedVkLayer.enable = true;   # portrait panels lacking UAV UBWC
  };
  ```
- **Arch Linux ARM (`packaging/arch/PKGBUILD`):**
  ```bash
  cd packaging/arch
  PRESET=sm8250-adreno650 makepkg -si
  ```
- **Ubuntu / Debian (`packaging/debian/build-deb.sh`):**
  ```bash
  ./packaging/debian/build-deb.sh sm8250-adreno650 ./dist
  sudo apt install ./dist/armada-arm64-opt_1.0.0-sm8250-adreno650_arm64.deb
  ```
- **Fedora / RPM (`packaging/rpm/armada-arm64-opt.spec`):**
  ```bash
  rpmbuild -bb --define "_preset sm8250-adreno650" packaging/rpm/armada-arm64-opt.spec
  ```

### 4. Verify & Uninstall
```bash
# After reboot, inspect live telemetry for every module:
armada-opt-status

# Cleanly remove all installed files and services:
sudo ./uninstall.sh
```

---

## Included Presets (`presets/`)

| Preset File | SoC Family | Example Devices |
|---|---|---|
| [`sm8150-adreno640.env`](presets/sm8150-adreno640.env) | Snapdragon 855 / 855+ / 860 (Adreno 640) | Xiaomi Pad 5 (`nabu`), OnePlus 7/7T, Poco X3 Pro, Galaxy Tab S6 |
| [`sm8250-adreno650.env`](presets/sm8250-adreno650.env) | Snapdragon 865 / 865+ / 870 (Adreno 650) | Xiaomi Pad 6 (`pipa`), Retroid Pocket 5, Legion Y700 (2022), Poco F3 |
| [`sm8350-sm8450-adreno660-730.env`](presets/sm8350-sm8450-adreno660-730.env) | Snapdragon 888 / 8 Gen 1 / 8+ Gen 1 | Legion Y700 (2023), Galaxy Tab S8, OnePlus 9/10 |
| [`sm8550-sm8650-adreno740-750.env`](presets/sm8550-sm8650-adreno740-750.env) | Snapdragon 8 Gen 2 / 8 Gen 3 (Adreno 740/750) | AYN Odin 2, AYANEO Pocket S, OnePlus Pad 2, RedMagic Astra |
| [`generic-arm64.env`](presets/generic-arm64.env) | Any ARM64 big.LITTLE | Rockchip RK3588, MediaTek Dimensity, Exynos, Apple Silicon Linux |

---

## Documentation & License

- **[PORTING_GUIDE_EN.md](PORTING_GUIDE_EN.md)** — Detailed engineering handbook covering how to adapt every module to a new device, run A/B checks, and avoid hardware pitfalls.
- Reference production port using these optimizations: **[Tsifrokayf/armada-nabu](https://github.com/Tsifrokayf/armada-nabu)**.
- License: **MIT** ([LICENSE](LICENSE)).
