# Engineering Porting Guide: Adapting `armada-arm64-opt` to New ARM64 Devices

**[English](PORTING_GUIDE_EN.md) | [Русский](PORTING_GUIDE_RU.md)**

This guide is a practical engineering handbook for porting and tuning **Armada OS** (or any gaming-focused ARM64 Linux running **Gamescope + Steam + FEX-Emu + Proton + Mesa**) on a new tablet, handheld, or smartphone.

For each of the 8 modules, we document:
1. **Why it exists** (the concrete bottleneck it solves);
2. **How to check whether your target hardware needs it**;
3. **Which values to adapt** in `/etc/armada-opt/device.env`, code, or kernel;
4. **When NOT to enable it** (hard-won hardware pitfalls verified on live silicon).

---

## Section 1. Hardware Recon on a New Device (2 Minutes)

Start by running the read-only hardware probe on your target device:
```bash
./scripts/probe-hardware.sh --write ./my-device.env
```
Then verify these 6 hardware facts — they determine 90% of your configuration:

```bash
# 1. CPU topology & real per-core compute capacity
for c in /sys/devices/system/cpu/cpu[0-9]*; do
  echo "$(basename $c): cap=$(cat $c/cpu_capacity 2>/dev/null) max=$(cat $c/cpufreq/cpuinfo_max_freq 2>/dev/null)"
done

# 2. SMMU coherency (CRITICAL for Mesa Turnip on Qualcomm!)
dmesg | grep -iE 'iommu|smmu|non-coherent|adreno|kgsl' | head -20

# 3. Native panel resolution (width < height => portrait panel rotated by Gamescope!)
cat /sys/class/drm/card*-*/modes | head -5

# 4. GPU driver & UAV UBWC capability
vulkaninfo 2>/dev/null | grep -iE 'deviceName|driverInfo|storageImage' | head -10

# 5. Hardware ALSA DMA period size (for zero-xrun PipeWire quantum)
grep -r 'period_size' /proc/asound/card*/pcm*/sub*/hw_params 2>/dev/null

# 6. Bluetooth UART IRQ (for pinning off noisy CPU 0)
grep -iE 'uart|bt|hci' /proc/interrupts
```

---

## Section 2. Module 01 — CPU Isolator & Dynamic Prime Steering

**Files:** `modules/01-cpu-isolator/`

### Why It Matters
On ARM64 big.LITTLE SoCs, efficiency cores (Cortex-A55 / A510, `cpu_capacity ≈ 250–350`) are **3–4× slower** than Big/Prime cores (`830–1024`). Default Linux scheduling frequently lets main Wine/FEX or `dxvk-cs` threads land on E-cores or contend with `steamwebhelper`, `gamescope`, or unbound `kworker` threads on the Prime core, causing frame-time spikes and 20–40% FPS loss.

### Adapting to Your SoC Topology
`armada-arm64-isolator` auto-detects tiers from `cpu_capacity` (`LITTLE_CORES="auto"`), or you can pin them explicitly:

| SoC Family | Cluster Layout | `LITTLE_CORES` | `BIG_CORES` | `PRIME_CORES` |
|---|---|---|---|---|
| SM8150 / SM8250 / SM8350 / SM8450 | `4 + 3 + 1` | `0-3` | `4-7` | `7` |
| SM8550 (Snapdragon 8 Gen 2) | `3 + 4 + 1` | `0-2` | `3-7` | `7` |
| SM8650 (Snapdragon 8 Gen 3) | `2 + 5 + 1` | `0-1` | `2-7` | `7` |
| SM8750 (Snapdragon 8 Elite, Oryon) | `6 + 2` | `0-1` *(reserve 2 for OS)* | `2-7` | `6-7` |
| RK3588 (4×A55 + 4×A76) | `4 + 4` | `0-3` | `4-7` | `none` |
| Generic 6-core (4+2) | `4 + 2` | `0-3` | `4-5` | `none` |

### Key `device.env` Parameters
- **`CPU_GAME_FLOOR_PCT` (`40`–`55`)** & **`GPU_GAME_FLOOR_PCT` (`55`–`70`)**: active gaming frequency floors expressed as a percentage of your chip's actual OPP max (safe on any SoC!). Lower to `35` / `50` on passively cooled phones with tight thermal envelopes.
- **`EXIT_DEBOUNCE_SEC="15"`**: cooldown before restoring idle clocks/affinity after a game exits, avoiding stutter across launcher handoffs or loading screens.
- **`ZRAM_RECLAIM_MIB="128"`**: gently reclaims cold `system.slice` pages into ZRAM on game start. Set to `0` or `64` on 12–16 GB RAM devices.
- **Required `systemd` drop-in:** make sure `user@.service.d/10-armada-opt-cpuset.conf` (`Delegate=cpu cpuset ...`) is installed — otherwise `AllowedCPUs=` on user PipeWire/WirePlumber services is silently ignored!

---

## Section 3. Module 02 — Mesa Turnip & Adreno GPU

**Files:** `modules/02-adreno-turnip/`

### Critical Pitfall: `tu_override_uncached_as_cache_coherent`
Proton 11 ARM64 (tuned for Steam Frame / Adreno 750) enables `tu_override_uncached_as_cache_coherent=true` by default.
- On **Adreno 6xx (SM8150 / SM8250 / SM8350 / SDM845)**, the SMMU is **non-coherent** (`dmesg` prints `non-coherent table walk`). Forcing `MSM_BO_CACHED_COHERENT` triggers massive CPU cache-snoop overhead on every texture/render target and **destroys FPS by ~5×** (`4.2 → 22.8 FPS` on Adreno 640)! Always set `TU_COHERENT_OVERRIDE="false"`.
- On **Adreno 740 / 750 (SM8550 / SM8650)**, the SMMU is hardware-coherent — keep `TU_COHERENT_OVERRIDE="auto"` (Mesa default) and A/B test before changing.
- On **Adreno 730 (SM8450 / SM8475)**, inspect `dmesg | grep -i non-coherent` and A/B test `false` vs `true` in a real 3D title.

### Steam Frame VR Layers
Keep `STEAM_LAUNCH_WRAPPER_RPO=0`, `STEAM_LAUNCH_WRAPPER_FDM=0`, and `VK_LOADER_LAYERS_DISABLE=VK_LAYER_VALVE_rpo,VK_LAYER_VALVE_fdm_injection` enabled on all non-VR tablets and handhelds.

### Stale Uncompressed GPU Firmware Shadowing Trap (`.fw` vs `.fw.xz`)
Linux's firmware loader prefers **uncompressed** files (`a630_sqe.fw`, `a640_gmu.bin`, `a650_sqe.fw`) over compressed `.xz`/`.zst` files. If a device-specific firmware RPM/package drops an old uncompressed SQE/GMU blob into `/usr/lib/firmware/qcom/`, it silently shadows newer `linux-firmware` `.xz` microcode!
Audit your target device with:
```bash
ls -la /usr/lib/firmware/qcom/a6* /usr/lib/firmware/qcom/a7*
dmesg | grep -iE 'sqe|gmu|adreno'
```
Remove stale uncompressed duplicates (after confirming `CONFIG_FW_LOADER_COMPRESS_XZ=y`) and regenerate your initramfs/UKI. **Never remove OEM-signed `*_zap.mbn` blobs** — those are device-specific!

---

## Section 4. Module 03 — Rotated Gamescope Composite Vulkan Layer

**Files:** `modules/03-gamescope-rotated-vk-layer/`

### When This Layer Gives a Massive 2.6×–4.2× Speedup
Enable it when **both** conditions hold:
1. Your panel is **natively portrait** (e.g. `1600×2560` Pad 5, `1800×2880` Pad 6, `1600×2560` Legion Y700, `1080×1920` Retroid Pocket 5) and Gamescope runs with `--force-orientation right` or `left`.
2. Your GPU **lacks `supports_uav_ubwc`** (all **Adreno 6xx** A618/A630/A640/A650/A660, most **Mali** GPUs). Gamescope then outputs to a `LINEAR` buffer where stock `8×8` / `16×16` rotated writes thrash DRAM across 6400+ byte vertical strides, eating up to **67% of GPU time at 60 FPS**.

### When NOT to Enable It
- Native landscape panels (no 90°/270° rotation).
- **Adreno 740 / 750+** with working `supports_uav_ubwc` (compositor output is already tiled UBWC).

### Building, Color Accuracy & Adaptation
- Zero external Vulkan SDK headers required — builds in 1 second with `gcc` or `clang`:
  ```bash
  cd modules/03-gamescope-rotated-vk-layer
  make && sudo make install
  ```
- Strictly gated to `/usr/bin/gamescope` (`/proc/self/exe` + `ARMADA_GS_OPT=1`) — games/Proton are never intercepted.
- Rewrites both **`cs_composite_blit` (`8×8`, `Linear`)** and **`cs_composite_rcas_16x16` (`16×16`, `FSR` / `SGSR`)** to transposed **`LocalSize(32,4,1)`** (128-byte coalesced cache lines) and routes SDR bilinear sampling to hardware `textureLod`.
- **Preserves exact sRGB gamma & contrast** (keeps hardware `sRGB → linear` decode, linear blending, `FsrRcasF`, and exact `linearToSrgb` output; external HDR pipelines with `SpecId 5 c_output_eotf != 0` automatically keep the full 3D-LUT!). Set `ARMADA_GS_KEEP_LUT=1` if you want 32×4 coalescing while keeping a custom SDR 3D-LUT.
- **OLED note:** remove `paint_mura_plane` from `90-armada-gs-lcd.lua` if your device has an OLED panel with a calibrated mura profile.
- **Verification:**
  ```bash
  journalctl --user -u 'gamescope-session-plus@*' -b | grep armada-gs-opt
  ```

---

## Section 5. Module 04 — FEX-Emu (`Multiblock=1`)

**Files:** `modules/04-fex-emu/enable-multiblock.py`

Cross-block JIT (`"Multiblock": "1"`) yielded **`+47%` idle / `+29%` under game load** on Snapdragon 860. Verify with an A/B test on your target SoC:
```bash
FEX_MULTIBLOCK=0 time FEXInterpreter /path/to/x86_64_bench
FEX_MULTIBLOCK=1 time FEXInterpreter /path/to/x86_64_bench
```
Per-game FEX `AppConfig` files still override this global default if a legacy title ever needs `"Multiblock": "0"`.

---

## Section 6. Module 05 — Bluetooth Gamepad Low-Latency & Wi-Fi BDF

**Files:** `modules/05-bluetooth-lowlat/`

### Universal Linux Stack (Any Device)
1. **`disable_ertm=1`** (`90-armada-bt.conf`): disables L2CAP ERTM retransmissions for BR/EDR controllers.
2. **`UserspaceHID=false`** (`input.conf`): routes Classic BR/EDR HID through in-kernel **`hidp.ko`** instead of userspace `bluetoothd`/`uhid`.
3. **`61-armada-bt-hidraw.rules`**: grants Steam Input direct `/dev/hidraw*` access.
4. **BLE `7.5 ms`** (`main.conf`: `Min/MaxConnectionInterval=6`, `ConnectionLatency=0`, `NotifyMultiple=false`).
5. **Swap-immune services** (`bt-lowlat-service.conf`): `MemorySwapMax=0`, `MemoryLow=32M`, `Nice=-10` for `bluetooth` & `inputplumber`.
6. **Live HCI tuning in `armada-arm64-isolator`**: disables HCI Sniff/Hold (`0x0001`), auto-probes `HCI_QoS_Setup` (`2500 → 3750 → 7500 us`), sets `Automatic Flush Timeout = 16 slots (10 ms)`, and zeroes `EV_ABS fuzz=0 & flat=0` across all 6 analog axes.

### Critical Pitfall!
> **NEVER issue `HCI_Switch_Role -> 1` (Controller = Master)** in a generic daemon! Many third-party controllers (e.g. **Yichip `0x050e`** / BSP-D11) immediately disconnect with HCI status `0x16`. Keep the host as Master (`Role 0`).

### Adapting to Qualcomm Wi-Fi / Bluetooth (WCN3990 / WCN6855 / QCA6390)
1. Set `BT_UART_IRQ_MATCH` and `BT_UART_PM_CONTROL` in `device.env` (or leave `auto`) after checking `grep -i uart /proc/interrupts`.
2. **Extracting factory Wi-Fi BDF (`+10..15 dBm`!) & newer BT firmware/NVM:**
   Use `modules/05-bluetooth-lowlat/qcom-wifi-bt-bdf-template.py` — mount `modem_a` read-only to find your board's `image/bd*.bin`, check `dmesg | grep -iE 'ath10k|ath11k'` for the exact `board-id` lookup string, and check `bluetooth_a` for newer `*.tlv`/`*.bin` (`crbtfw32.tlv`/`crnv32.bin` on WCN3990, `hpbtfw21.tlv`/`hpnv21.bin` on WCN6855).

---

## Section 7. Module 06 — Memory (4/6/8/12+ GB), Storage & cgroups

**Files:** `modules/06-memory-storage-cgroups/`

| Physical RAM | Recommended `ZRAM_SIZE_EXPR` | Rationale |
|---|---|---|
| **4 GB** | `min(ram, 4096)` | 1:1 zstd gives ~7–8 GB effective RAM for lighter PC games |
| **6 GB** | `min(ram, 6144)` | Sweet spot (verified `~5.5×` ratio on Pad 5; prevents Steam+Proton OOM) |
| **8 GB** | `min(ram, 8192)` | Ample room for heavier DX11/DX12 titles via DXVK/VKD3D |
| **12–16 GB** | `min(ram / 2, 8192)` | Cap at 8 GB to save CPU compression cycles |

Also installs `THP=madvise`, `defrag=defer+madvise`, `MGLRU min_ttl_ms=1000`, `TasksMax=infinity` (fixes `cgroup: fork rejected`), and `scheduler=none` + `rq_affinity=2` for UFS/NVMe/eMMC.

---

## Section 8. Module 07 — PipeWire Audio & Hardware Video (VA-API)

**Files:** `modules/07-audio-video/`

Check your real hardware DMA period while audio is playing:
```bash
grep -r 'period_size' /proc/asound/card*/pcm*/sub*/hw_params 2>/dev/null
```
- **Qualcomm QDSP6 / ADSP (`period_size = 480`):** set `PW_QUANTUM=480`, `PW_MIN_QUANTUM=240`, `PW_MAX_QUANTUM=1920`, `PW_POW2=false` (`10 ms` latency, `0` xruns).
- **Power-of-two codecs (`256`/`512`/`1024`, I2S/HDA/USB/RK3588):** set `PW_QUANTUM=512` (or `256`), `PW_POW2=true`.
- **WirePlumber Bluetooth HQ:** universally enables **LDAC HQ (990 kbps)**, **LC3**, **SBC-XQ**, **AAC**, and HW volume.
- **VA-API:** `60-qcom-iris-v4l2.rules` exposes `/dev/video-dec0` & `/dev/video-enc0` for Qualcomm Iris/Venus (`LIBVA_DRIVER_NAME=msm`). On Rockchip/MediaTek, leave `LIBVA_DRIVER="auto"`.

---

## Section 9. Module 08 — Mainline Kernel Tuning & Fast Charging

**Files:** `modules/08-kernel-tuning/`

### Microarchitecture Compiler Flags (`KCFLAGS`)
Merge `arm64-gaming-debloat.config` into your defconfig, add **`audit=0`** to kernel cmdline, and pass `-mcpu`/`-mtune`:

| SoC Generation | Big/Prime Cores | Recommended `KCFLAGS` |
|---|---|---|
| SM8150 (SD 855/860), RK3588 | Cortex-A76 | `-mcpu=cortex-a76 -mtune=cortex-a76` |
| SM8250 (SD 865/870) | Cortex-A77 | `-mcpu=cortex-a77 -mtune=cortex-a77` |
| SM8350 (SD 888) | Cortex-X1 / A78 | `-mcpu=cortex-a78 -mtune=cortex-x1` |
| SM8450 / SM8475 (8 Gen 1 / 8+ Gen 1) | Cortex-X2 / A710 | `-mcpu=cortex-a710 -mtune=cortex-x2` |
| SM8550 (8 Gen 2) | Cortex-X3 / A715 | `-mcpu=cortex-a715 -mtune=cortex-x3` |
| SM8650 (8 Gen 3) | Cortex-X4 / A720 | `-mcpu=cortex-a720 -mtune=cortex-x4` |

### Reference Kernel Patches
- **`0001-drm-msm-adreno-responsive-devfreq-boost.patch`** — **universal for all Qualcomm `drm/msm` GPUs** (`15 ms` poll, `35%` upthreshold, `50 ms` idle hold).
- **`0002-nvmem-qcom-spmi-sdam-fix-nvmem-size.patch`** — **universal for Qualcomm PMIC SDAM** whenever `rtc-pm8xxx` or `qcom-fg` fails with `-34` (`-ERANGE`).
- **`0003-example-sm8150-gpu-oc-and-ddr-bw.dts.patch`** — **template only!** Always verify exact OPP tables, `RPMH_REGULATOR_LEVEL_*`, and `opp-peak-kBps` against your SoC's `.dtsi` and stress-test for zero hangchecks.
- **`0004-example-qcom-smb5-fast-charge-3a.patch` + `qcom-ppsd-template.py`** — **only for 2:1 charge-pump + TCPM USB-PD PPS hardware!** Always match `PPS_MAX_VBAT_UV`, `PPS_MAX_CURR_UA`, and `TEMP_*_DECI_C` strictly to your battery's rated spec.

---

## Section 10. Post-Port Verification Checklist

```bash
armada-opt-status
systemctl --failed; systemctl --user --failed
dmesg -l err,crit,alert,emerg | grep -iE 'adreno|gpu|hangcheck|sdam|rtc|fork rejected' || echo "CLEAN"
sudo hwclock -r && date
pw-top -b -n 2
journalctl --user -u 'gamescope-session-plus@*' -b | grep armada-gs-opt
ls -la /dev/video-dec0 && vainfo 2>/dev/null | head -15
journalctl -u armada-arm64-isolator -b | grep -i 'BT HID'
```
