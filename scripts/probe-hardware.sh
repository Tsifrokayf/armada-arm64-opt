#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# probe-hardware.sh — Auto-detect ARM64 Linux device hardware & generate a
# ready-to-use /etc/armada-opt/device.env profile for porting optimizations.
#
# Usage:
#   ./scripts/probe-hardware.sh                         # Print report + env
#   ./scripts/probe-hardware.sh --write ./my-device.env # Save generated profile
# ==============================================================================

OUT_FILE=""
if [ "${1:-}" = "--write" ]; then
    OUT_FILE="${2:?usage: probe-hardware.sh --write <output.env>}"
fi

read_file() { [ -r "$1" ] && tr -d '\0\r' < "$1" | head -n1 || true; }

MODEL="$(read_file /sys/firmware/devicetree/base/model)"
[ -n "$MODEL" ] || MODEL="$(read_file /sys/class/dmi/id/product_name)"
[ -n "$MODEL" ] || MODEL="$(uname -n)"
COMPAT="$(tr '\0' ' ' < /sys/firmware/devicetree/base/compatible 2>/dev/null || true)"
KERNEL="$(uname -r)"
ARCH="$(uname -m)"

# ---- 1. CPU topology via cpu_capacity / max freq ----
TOPO_OUT="$(python3 - <<'PY'
from pathlib import Path
cpu_root = Path("/sys/devices/system/cpu")
def parse(s):
    res = set()
    for p in s.strip().split(","):
        if "-" in p:
            a, b = p.split("-", 1)
            res.update(range(int(a), int(b) + 1))
        elif p.isdigit():
            res.add(int(p))
    return sorted(res)
def fmt(cs):
    if not cs: return "none"
    cs = sorted(cs)
    out, st, pr = [], cs[0], cs[0]
    for c in cs[1:]:
        if c == pr + 1: pr = c
        else:
            out.append(f"{st}-{pr}" if st != pr else f"{st}")
            st = pr = c
    out.append(f"{st}-{pr}" if st != pr else f"{st}")
    return ",".join(out)

present = parse((cpu_root / "present").read_text()) if (cpu_root / "present").exists() else [0]
scores = {}
for c in present:
    cap = cpu_root / f"cpu{c}/cpu_capacity"
    fmax = cpu_root / f"cpu{c}/cpufreq/cpuinfo_max_freq"
    if cap.exists() and cap.read_text().strip().isdigit():
        scores[c] = int(cap.read_text().strip())
    elif fmax.exists() and fmax.read_text().strip().isdigit():
        scores[c] = int(fmax.read_text().strip())
    else:
        scores[c] = 1000
tiers = sorted(set(scores.values()))
if len(tiers) >= 3:
    little = [c for c, s in scores.items() if s == tiers[0]]
    prime = [c for c, s in scores.items() if s == tiers[-1]]
    big = [c for c in present if c not in little]
elif len(tiers) == 2:
    little = [c for c, s in scores.items() if s == tiers[0]]
    big = [c for c, s in scores.items() if s == tiers[1]]
    prime = []
else:
    mid = max(1, len(present) // 2)
    little, big, prime = present[:mid], present[mid:], []
print(f"LITTLE_CORES={fmt(little)}")
print(f"BIG_CORES={fmt(big)}")
print(f"PRIME_CORES={fmt(prime)}")
print(f"BT_UART_IRQ_CPU={max(little) if little else 0}")
PY
)"
eval "$TOPO_OUT"

# ---- 2. GPU, Turnip coherency, UAV UBWC & panel orientation ----
GPU_DEVFREQ_PATH="$(ls -d /sys/class/devfreq/*gpu* /sys/class/devfreq/*kgsl* /sys/class/devfreq/*mali* /sys/class/devfreq/*panthor* 2>/dev/null | head -n1 || true)"
[ -n "$GPU_DEVFREQ_PATH" ] || GPU_DEVFREQ_PATH="none"

IS_QCOM=0
if echo "$COMPAT $GPU_DEVFREQ_PATH" | grep -qiE 'qcom|sm8[0-9]{3}|sdm|msm|adreno|kgsl'; then
    IS_QCOM=1
fi

# Detect non-coherent SMMU / Adreno 6xx (requires tu_override_uncached_as_cache_coherent=false!)
TU_COHERENT_OVERRIDE="auto"
if [ "$IS_QCOM" -eq 1 ]; then
    if echo "$COMPAT" | grep -qiE 'sm8150|sm8250|sm8350|sdm845|sm7150|sm7250|sm7325|sc7180|sc7280|qcs6490'; then
        TU_COHERENT_OVERRIDE="false"
    elif dmesg 2>/dev/null | grep -qi 'non-coherent table walk'; then
        TU_COHERENT_OVERRIDE="false"
    fi
fi

LIBVA_DRIVER="auto"
if [ -e /dev/video0 ] && grep -qiE 'qcom-(iris|venus)-decoder' /sys/class/video4linux/video*/name 2>/dev/null; then
    LIBVA_DRIVER="msm"
fi

# Detect portrait native panel (width < height in DRM mode) -> candidate for rotated Gamescope VK layer
PANEL_MODE="$(cat /sys/class/drm/card*-DSI-*/modes /sys/class/drm/card*-eDP-*/modes 2>/dev/null | head -n1 || true)"
IS_PORTRAIT=0
if [[ "$PANEL_MODE" =~ ^([0-9]+)x([0-9]+) ]]; then
    PW="${BASH_REMATCH[1]}"
    PH="${BASH_REMATCH[2]}"
    [ "$PW" -lt "$PH" ] && IS_PORTRAIT=1
fi
ENABLE_GAMESCOPE_VK_LAYER="0"
if [ "$IS_PORTRAIT" -eq 1 ] && [ "$TU_COHERENT_OVERRIDE" = "false" ]; then
    ENABLE_GAMESCOPE_VK_LAYER="1"
fi

# ---- 3. Storage (UFS / NVMe / eMMC) ----
UFS_HOST_PATH="$(ls -d /sys/devices/platform/soc*/*ufshc* /sys/devices/platform/*ufshc* 2>/dev/null | head -n1 || true)"
[ -n "$UFS_HOST_PATH" ] || UFS_HOST_PATH="none"
UFS_DEVFREQ_PATH="$(ls -d /sys/class/devfreq/*ufshc* 2>/dev/null | head -n1 || true)"
[ -n "$UFS_DEVFREQ_PATH" ] || UFS_DEVFREQ_PATH="none"

# ---- 4. RAM -> ZRAM sizing ----
RAM_KB="$(awk '/^MemTotal:/{print $2}' /proc/meminfo)"
RAM_MB=$((RAM_KB / 1024))
if [ "$RAM_MB" -le 4500 ]; then
    ZRAM_SIZE_EXPR="min(ram, 4096)"
    ZRAM_MAX_MB="4096"
elif [ "$RAM_MB" -le 7000 ]; then
    ZRAM_SIZE_EXPR="min(ram, 6144)"
    ZRAM_MAX_MB="6144"
elif [ "$RAM_MB" -le 10000 ]; then
    ZRAM_SIZE_EXPR="min(ram, 8192)"
    ZRAM_MAX_MB="8192"
else
    ZRAM_SIZE_EXPR="min(ram / 2, 8192)"
    ZRAM_MAX_MB="8192"
fi

# ---- 5. Bluetooth UART ----
BT_UART_IRQ_MATCH="none"
BT_UART_PM_CONTROL="none"
if grep -qi 'qcom_geni_serial_uart' /proc/interrupts 2>/dev/null; then
    BT_UART_IRQ_MATCH="$(grep -i 'qcom_geni_serial_uart' /proc/interrupts | head -n1 | awk '{print $NF}')"
    PM_FOUND="$(ls /sys/devices/platform/soc*/*geniqup*/*.serial/power/control 2>/dev/null | head -n1 || true)"
    [ -n "$PM_FOUND" ] && BT_UART_PM_CONTROL="$PM_FOUND"
fi

# ---- 6. Audio (QDSP6 480-frame vs generic 512-frame) ----
if [ "$IS_QCOM" -eq 1 ]; then
    PW_QUANTUM="480"
    PW_MIN_QUANTUM="240"
    PW_MAX_QUANTUM="1920"
    PW_POW2="false"
else
    PW_QUANTUM="512"
    PW_MIN_QUANTUM="256"
    PW_MAX_QUANTUM="2048"
    PW_POW2="true"
fi

SAFE_NAME="$(echo "$MODEL" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9-' '-' | sed 's/^-//;s/-$//')"
[ -n "$SAFE_NAME" ] || SAFE_NAME="generic-arm64"

echo "=== armada-arm64-opt Hardware Probe Report ===" >&2
echo "  Device / Model : $MODEL ($SAFE_NAME)" >&2
echo "  DT Compatible  : ${COMPAT:-n/a}" >&2
echo "  Kernel / Arch  : $KERNEL ($ARCH)" >&2
echo "  RAM            : ${RAM_MB} MiB -> ZRAM=$ZRAM_SIZE_EXPR" >&2
echo "  CPU Topology   : LITTLE=$LITTLE_CORES | BIG=$BIG_CORES | PRIME=$PRIME_CORES" >&2
echo "  GPU Devfreq    : $GPU_DEVFREQ_PATH (QCOM=$IS_QCOM, Turnip coherent=$TU_COHERENT_OVERRIDE)" >&2
echo "  Panel Mode     : ${PANEL_MODE:-unknown} (portrait=$IS_PORTRAIT -> GS VK layer=$ENABLE_GAMESCOPE_VK_LAYER)" >&2
echo "  UFS Host/DF    : $UFS_HOST_PATH | $UFS_DEVFREQ_PATH" >&2
echo "  BT UART        : irq_match=$BT_UART_IRQ_MATCH (pin CPU $BT_UART_IRQ_CPU), pm=$BT_UART_PM_CONTROL" >&2
echo "  Audio Quantum  : $PW_QUANTUM (pow2=$PW_POW2), VA-API=$LIBVA_DRIVER" >&2
echo "" >&2

ENV_CONTENT="# Auto-generated by armada-arm64-opt/scripts/probe-hardware.sh
# Model: $MODEL | Kernel: $KERNEL | RAM: ${RAM_MB} MiB
DEVICE_NAME=\"$SAFE_NAME\"

LITTLE_CORES=\"$LITTLE_CORES\"
BIG_CORES=\"$BIG_CORES\"
PRIME_CORES=\"$PRIME_CORES\"

GPU_DEVFREQ_PATH=\"$GPU_DEVFREQ_PATH\"
UFS_HOST_PATH=\"$UFS_HOST_PATH\"
UFS_DEVFREQ_PATH=\"$UFS_DEVFREQ_PATH\"

CPU_GAME_FLOOR_PCT=\"50\"
GPU_GAME_FLOOR_PCT=\"65\"
GPU_GAME_POLL_MS=\"10\"
GPU_IDLE_POLL_MS=\"20\"
EXIT_DEBOUNCE_SEC=\"15\"
ZRAM_RECLAIM_MIB=\"128\"

TU_COHERENT_OVERRIDE=\"$TU_COHERENT_OVERRIDE\"
LIBVA_DRIVER=\"$LIBVA_DRIVER\"

ENABLE_GAMESCOPE_VK_LAYER=\"$ENABLE_GAMESCOPE_VK_LAYER\"
ENABLE_FEX_MULTIBLOCK=\"1\"

BT_LOWLAT_ENABLE=\"1\"
BT_QOS_FLOORS_US=\"2500,3750,7500\"
BT_FLUSH_TIMEOUT_SLOTS=\"16\"
BT_UART_IRQ_MATCH=\"$BT_UART_IRQ_MATCH\"
BT_UART_IRQ_CPU=\"$BT_UART_IRQ_CPU\"
BT_UART_PM_CONTROL=\"$BT_UART_PM_CONTROL\"

PW_QUANTUM=\"$PW_QUANTUM\"
PW_MIN_QUANTUM=\"$PW_MIN_QUANTUM\"
PW_MAX_QUANTUM=\"$PW_MAX_QUANTUM\"
PW_POW2=\"$PW_POW2\"

ZRAM_SIZE_EXPR=\"$ZRAM_SIZE_EXPR\"
ZRAM_MAX_MB=\"$ZRAM_MAX_MB\"
"

if [ -n "$OUT_FILE" ]; then
    mkdir -p "$(dirname "$OUT_FILE")"
    printf '%s' "$ENV_CONTENT" > "$OUT_FILE"
    echo "==> Saved generated profile to: $OUT_FILE" >&2
else
    printf '%s' "$ENV_CONTENT"
fi
