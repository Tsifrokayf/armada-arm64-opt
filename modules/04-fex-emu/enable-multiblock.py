#!/usr/bin/env python3
"""
Enable FEX-Emu Multiblock JIT in /usr/share/fex-emu/Config.json.
Measured speedup on Snapdragon 860 (Kryo 485 / Cortex-A76):
  +47% idle (4367 -> 2965 ms) / +29% under active 3D game load (4314 -> 3338 ms).
Per-app FEX AppConfig files still override this global setting if a specific title needs it.
"""
import json
import sys
from pathlib import Path

CFG_PATH = Path(sys.argv[1] if len(sys.argv) > 1 else "/usr/share/fex-emu/Config.json")
MODE = sys.argv[2] if len(sys.argv) > 2 else "enable"

if not CFG_PATH.is_file():
    print(f"FEX Config.json not found at {CFG_PATH}, skipping.")
    sys.exit(0)

data = json.loads(CFG_PATH.read_text(encoding="utf-8"))
cfg = data.setdefault("Config", {})
target = "1" if MODE == "enable" else "0"
if cfg.get("Multiblock") != target:
    cfg["Multiblock"] = target
    CFG_PATH.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    print(f"Updated {CFG_PATH}: Multiblock={target}")
else:
    print(f"{CFG_PATH}: Multiblock already {target}")
