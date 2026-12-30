#!/usr/bin/env python3
"""
Template: Extract device-specific Qualcomm WCN3990 / WCN6855 factory Wi-Fi RF
calibration (board-2.bin) and Bluetooth firmware/NVM from the device's own
Android `modem_a/b` and `bluetooth_a/b` partitions.

Why this matters:
  Upstream linux-firmware often lacks per-device board calibration (BDF) and
  falls back to generic Qualcomm MTP tables (-10 to -15 dBm weaker Wi-Fi!),
  and ships older BT firmware/NVM than the tablet/phone's factory Android ROM.

How to adapt for YOUR Qualcomm device (see PORTING_GUIDE_RU.md Section 6):
  1. Mount /dev/disk/by-partlabel/modem_a (ro) and inspect `image/bd*.bin`
     to find your device's exact BDF filename (e.g. bd_k82g.bin on Xiaomi Pad 5).
  2. Check `dmesg | grep -E 'ath10k|ath11k|btqca'` for:
       - exact firmware directory (`ath10k/WCN3990/hw1.0` vs `ath11k/WCN6855/hw2.0`)
       - exact board-id lookup string (`bus=snoc,qmi-board-id=ff,qmi-chip-id=320`)
       - exact BT firmware & NVM filenames (`crbtfw32.tlv` / `crnv32.bin` on WCN3990,
         or `hpbtfw21.tlv` / `hpnv21.bin` on WCN6855).
  3. Update the constants below for your target device.
"""

import lzma
import os
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

# === ADAPT THESE FOR YOUR TARGET DEVICE ===
MODEM_DEVS = (Path("/dev/disk/by-partlabel/modem_a"), Path("/dev/disk/by-partlabel/modem_b"))
BT_DEVS = (Path("/dev/disk/by-partlabel/bluetooth_a"), Path("/dev/disk/by-partlabel/bluetooth_b"))

# Example values for WCN3990 (SM8150 / SM8250):
FW_DIR = Path("/usr/lib/firmware/ath10k/WCN3990/hw1.0")
BDF_CANDIDATES = ("image/bd_k82g.bin", "image/bdwlan.bin")
BOARD_ID_STRINGS = ("bus=snoc,qmi-board-id=ff,qmi-chip-id=320", "bus=snoc,qmi-board-id=ff")

QCA_BT_DIR = Path("/usr/lib/firmware/qca")
BT_FILES = (
    # (relative_path_in_bluetooth_part, dest_path, tlv_type_byte, min_bytes)
    ("image/crbtfw32.tlv", QCA_BT_DIR / "crbtfw32.tlv", 0x01, 65536),
    ("image/crnv32.bin", QCA_BT_DIR / "crnv32.bin", 0x04, 2048),
)


def pad4(data: bytes) -> bytes:
    rem = len(data) % 4
    return data + (b"\x00" * (4 - rem) if rem else b"")


def make_ie(ie_id: int, payload: bytes) -> bytes:
    return struct.pack("<II", ie_id, len(payload)) + pad4(payload)


def make_entry(name: str, data: bytes) -> bytes:
    return make_ie(0, make_ie(0, name.encode("ascii")) + make_ie(1, data))


def extract_bt() -> None:
    dev = next((d for d in BT_DEVS if d.exists()), None)
    if not dev or not QCA_BT_DIR.is_dir():
        return
    mnt = tempfile.mkdtemp(prefix="qcom-bt-")
    mounted = False
    try:
        subprocess.run(["mount", "-o", "ro", str(dev), mnt], check=True)
        mounted = True
        for rel, dst, expected_type, min_sz in BT_FILES:
            src = Path(mnt) / rel
            if not src.is_file():
                continue
            data = src.read_bytes()
            if len(data) < min_sz or data[0] != expected_type:
                continue
            tlv_len = data[1] | (data[2] << 8) | (data[3] << 16)
            if tlv_len + 4 != len(data):
                continue
            tmp = dst.with_suffix(".tmp")
            tmp.write_bytes(data)
            os.chmod(tmp, 0o644)
            os.replace(tmp, dst)
            print(f"Installed {dst} ({len(data)}B) from {dev.name}/{rel}")
    finally:
        if mounted:
            subprocess.run(["umount", mnt], check=False)
        try:
            os.rmdir(mnt)
        except OSError:
            pass


def extract_wifi_bdf() -> None:
    dev = next((d for d in MODEM_DEVS if d.exists()), None)
    out_board = FW_DIR / "board-2.bin"
    stock_xz = FW_DIR / "board-2.bin.xz"
    if not dev or not FW_DIR.is_dir():
        return

    magic = b"QCA-ATH10K-BOARD\x00\x00\x00\x00"
    if stock_xz.exists():
        try:
            with lzma.open(stock_xz, "rb") as f:
                hdr = f.read(20)
                if len(hdr) == 20 and hdr.startswith(b"QCA-ATH10K-BOARD\x00"):
                    magic = hdr
        except OSError:
            pass

    mnt = tempfile.mkdtemp(prefix="qcom-modem-")
    mounted = False
    try:
        subprocess.run(["mount", "-o", "ro", str(dev), mnt], check=True)
        mounted = True
        bdf = None
        chosen = ""
        for rel in BDF_CANDIDATES:
            p = Path(mnt) / rel
            if p.is_file() and p.stat().st_size >= 16384:
                bdf = p.read_bytes()
                chosen = rel
                break
        if not bdf:
            return
        blob = magic + b"".join(make_entry(s, bdf) for s in BOARD_ID_STRINGS)
        tmp = out_board.with_suffix(".tmp")
        tmp.write_bytes(blob)
        os.chmod(tmp, 0o644)
        os.replace(tmp, out_board)
        print(f"Installed {out_board} ({len(blob)}B) from {dev.name}/{chosen}")
    finally:
        if mounted:
            subprocess.run(["umount", mnt], check=False)
        try:
            os.rmdir(mnt)
        except OSError:
            pass


if __name__ == "__main__":
    extract_bt()
    extract_wifi_bdf()
