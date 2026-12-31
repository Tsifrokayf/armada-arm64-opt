# `armada-arm64-opt` — Универсальный набор аппаратных оптимизаций для ARM64 Linux / Armada OS

**[English](README_EN.md) | [Русский](README.md)**

Модульный, аппаратно-проверенный комплект системных, графических, ядерных и игровых оптимизаций для портирования **[Armada OS](https://github.com/armada-os/armada)** / SteamOS-подобного Linux (**Gamescope + Steam Big Picture + FEX-Emu + Proton ARM64 + Mesa Turnip/Panfrost + KDE Plasma**) на **любые ARM64-планшеты, портативные консоли и смартфоны** (Snapdragon SM8150 / SM8250 / SM8350 / SM8450 / SM8550 / SM8650, RK3588, Dimensity, Exynos и др.).

Все модули выросли из практического портирования и живых A/B-бенчмарков на **[Xiaomi Pad 5 (`armada-nabu`)](https://github.com/Tsifrokayf/armada-nabu)**, очищены от привязки к одному устройству, параметризованы через `/etc/armada-opt/device.env` и дополнены автодетектором железа **`scripts/probe-hardware.sh`**.

> **[Подробное руководство по адаптации на новое устройство (с объяснением каждого параметра и подводных камней) → PORTING_GUIDE_RU.md](PORTING_GUIDE_RU.md)**

---

## Что внутри (8 независимых модулей)

| Модуль | Что оптимизирует | Реальный эффект (замеры на живом железе) | Кому подходит |
|---|---|---|---|
| **`01-cpu-isolator`** | Автоопределение кластеров (`4+3+1`, `3+4+1`, `2+5+1`, `4+4`), жёсткий пиннинг игр на Big+Prime, динамический Prime-пиннинг самого горячего потока, вынос ОС/IRQ/Gamescope/Steam/PipeWire на LITTLE, буст CPU/GPU/UFS + 15-сек дебаунс | Убирает просадки и микрофризы от потоков FEX/Wine на слабых E-ядрах и фонового `steamwebhelper` | **Все big.LITTLE ARM64 SoC** |
| **`02-adreno-turnip`** | Фикс `tu_override_uncached_as_cache_coherent=false` для не-когерентных SMMU, отключение VR-слоёв Steam Frame (`rpo`/`fdm`), глобальный профиль `game-tweaks.json` | **`+5.4×` FPS** на Adreno 6xx (`4.2 → 22.8 FPS` в *FlatOut UC* 1440×900 Ultra) | **Qualcomm Adreno 6xx** (`false`), Adreno 7xx (`auto`) |
| **`03-gamescope-rotated-vk-layer`** | Самодостаточный C Vulkan-слой `libVkLayer_armada_gs_opt.so` (без внешних Vulkan SDK): `32×4` коалесцинг + SDR true-sRGB быстрый путь для `Linear` (`8×8`), `FSR` и `SGSR` (`16×16`) + Lua LCD-профиль | **`4.2×` быстрее `Linear`** (`11.33 → 2.68 мс`), **`2.7×` быстрее `FSR`** (`15.4 → 5.59 мс`), **`2.6×` быстрее `SGSR`** при 100% точных цветах и авто-HDR | **Портретные панели (`--force-orientation left/right`) на GPU без `supports_uav_ubwc` (Adreno 6xx, Mali)** |
| **`04-fex-emu`** | Включение кросс-блочного JIT `Multiblock=1` в `/usr/share/fex-emu/Config.json` | **`+47%` CPU в простое / `+29%` в игре** (`4367 → 2965 мс` / `4314 → 3338 мс`) | **Все ARM64 устройства с FEX-Emu** |
| **`05-bluetooth-lowlat`** | `disable_ertm=1`, ядерный `hidp.ko` (`UserspaceHID=false`), `/dev/hidraw*` `uaccess`, BLE `7.5 мс`, `MemorySwapMax=0`, `HCI Sniff` выкл., автоподбор `HCI_QoS_Setup` (`2.5 → 3.75 → 7.5 мс`), `FlushTO=10 мс`, сброс `EV_ABS fuzz=0 & flat=0`, UART PM/IRQ + шаблон Wi-Fi BDF / BT FW | Интервал опроса BR/EDR геймпада **`21–25 мс → 10–11 мс` (`92 Гц`, `0` провалов `>20 мс`)**, `3–6 мс` до Steam UI; Wi-Fi **`+10..15 дБм`** | **Все ARM64 Linux (общий стек) + Qualcomm WCN3990/6855** |
| **`06-memory-storage-cgroups`** | Адаптивный `ZRAM zstd` под 4/6/8/12+ ГБ RAM, `THP=madvise`, `MGLRU min_ttl_ms=1000`, `sysctl` (TCP BBR + FQ + RFC 4821 `tcp_mtu_probing=1`, `vfs_cache_pressure=50`, `compaction=0`, `autogroup=0`), UFS/NVMe/eMMC `scheduler=none` + `rq_affinity=2`, `TasksMax=infinity` | Сжатие ZRAM `~5.5×`, `0` отказов `fork()` в Steam/Proton, нет статтеров от `kcompactd`, стабильные загрузки в сетях с нестандартным MTU | **Все ARM64 устройства** |
| **`07-audio-video`** | PipeWire Hi-Res (`44.1–192 кГц`) с квантом под аппаратный DMA (QDSP6 `480` сэмплов = `10 мс` или `512`), WirePlumber **LDAC HQ 990 kbps / LC3 / SBC-XQ / AAC**, udev `/dev/video-dec0` (Iris/Venus VA-API) | Вдвое ниже аудио-задержка при **`0` xruns** под игровой нагрузкой + аппаратный H.264/HEVC/VP9 decode | **Все ARM64 устройства + Qualcomm QDSP6/Iris/Venus** |
| **`08-kernel-tuning`** | Универсальный kernel config overlay (`arm64-gaming-debloat.config`: вырезка FTRACE/SLUB_DEBUG, BBR, `sched_ext`+BTF, `ANDROID_BINDER_IPC_RUST`+`EROFS_FS`, геймпады, ZRAM ZSTD) + проверенные патчи (`AdrenoBoost` devfreq, PMIC SDAM `-ERANGE` фикс, примеры DTS GPU OC и SMB5 3A) + шаблон 2:1 USB-PD PPS демона | Быстрее системные вызовы FEX/Proton, поддержка Android-контейнеров (Lepton/Waydroid), стабильный разгон GPU/DDR, рабочий `/dev/rtc0` + fuel gauge, быстрая зарядка 33W+ | **Портирующие mainline Linux ядро** |

---

## Быстрый старт

### 1. Авторазведка железа вашего устройства (ничего не меняет)
Запустите на целевом ARM64-устройстве под Linux:
```bash
git clone https://github.com/Tsifrokayf/armada-arm64-opt.git
cd armada-arm64-opt
./scripts/probe-hardware.sh
```
Скрипт определит кластеры CPU (`cpu_capacity`), путь GPU `devfreq`, когерентность SMMU (`non-coherent`), ориентацию экрана, UFS/NVMe, BT UART IRQ, объём ОЗУ и выдаст готовый `device.env` с рекомендациями.

### 2. Установка (автоматически, по пресету или выборочно)
```bash
# Вариант A: полностью автоматически по результатам probe-hardware.sh
sudo ./install.sh --auto

# Вариант B: готовый пресет под ваш SoC
sudo ./install.sh --preset sm8250-adreno650          # Pad 6, Retroid Pocket 5, Y700 2022
sudo ./install.sh --preset sm8150-adreno640          # Pad 5, OnePlus 7/7T, Poco X3 Pro
sudo ./install.sh --preset sm8350-sm8450-adreno660-730
sudo ./install.sh --preset sm8550-sm8650-adreno740-750
sudo ./install.sh --preset generic-arm64             # RK3588, Dimensity, Exynos и др.

# Вариант C: только выбранные модули или предварительный просмотр (--dry-run)
./install.sh --auto --dry-run
sudo ./install.sh --auto --modules cpu,fex,bt,mm,audio

# Вариант D: встроить прямо в Containerfile / сборку rootfs образа:
./install.sh --preset sm8250-adreno650 --destdir /path/to/rootfs
```

### 3. Установка через нативные пакеты дистрибутивов (NixOS, Arch, Ubuntu/Debian, Fedora)

Помимо универсального `./install.sh`, в репозитории есть готовая упаковка под все 4 основных семейства Linux:

- **NixOS (`flake.nix` + `packaging/nixos/module.nix`):**
  ```nix
  # В вашем flake.nix:
  inputs.armada-opt.url = "github:Tsifrokayf/armada-arm64-opt";

  # В configuration.nix:
  imports = [ inputs.armada-opt.nixosModules.default ];
  services.armadaArm64Opt = {
    enable = true;
    deviceName = "sm8250-adreno650";   # или оставьте "auto" на ядрах
    littleCores = "0-3";
    bigCores = "4-7";
    primeCores = "7";
    turnip.disableCoherentOverride = true;   # обязательно true на Adreno 6xx, false на 740/750
    turnip.libvaDriver = "msm";
    gamescopeRotatedVkLayer.enable = true;   # для портретных экранов без UAV UBWC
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

### 4. Проверка работы и откат
```bash
# После перезагрузки посмотреть живую телеметрию всех модулей:
armada-opt-status

# Полное удаление всех файлов и сервисов набора:
sudo ./uninstall.sh
```

---

## Готовые пресеты (`presets/`)

| Файл пресета | Платформа | Примеры устройств |
|---|---|---|
| [`sm8150-adreno640.env`](presets/sm8150-adreno640.env) | Snapdragon 855 / 855+ / 860 (Adreno 640) | Xiaomi Pad 5 (`nabu`), OnePlus 7/7T, Poco X3 Pro, Galaxy Tab S6 |
| [`sm8250-adreno650.env`](presets/sm8250-adreno650.env) | Snapdragon 865 / 865+ / 870 (Adreno 650) | Xiaomi Pad 6 (`pipa`), Retroid Pocket 5, Legion Y700 (2022), Poco F3 |
| [`sm8350-sm8450-adreno660-730.env`](presets/sm8350-sm8450-adreno660-730.env) | Snapdragon 888 / 8 Gen 1 / 8+ Gen 1 | Legion Y700 (2023), Galaxy Tab S8, OnePlus 9/10 |
| [`sm8550-sm8650-adreno740-750.env`](presets/sm8550-sm8650-adreno740-750.env) | Snapdragon 8 Gen 2 / 8 Gen 3 (Adreno 740/750) | AYN Odin 2, AYANEO Pocket S, OnePlus Pad 2, RedMagic Astra |
| [`generic-arm64.env`](presets/generic-arm64.env) | Любой ARM64 big.LITTLE | Rockchip RK3588, MediaTek Dimensity, Exynos, Apple Silicon Linux |

---

## Документация и лицензия

- **[PORTING_GUIDE_RU.md](PORTING_GUIDE_RU.md)** — детальное инженерное руководство по адаптации каждого из 8 модулей под новое устройство, диагностике, A/B-тестированию и обходу известных граблей.
- Эталонная рабочая интеграция в реальный порт: **[Tsifrokayf/armada-nabu](https://github.com/Tsifrokayf/armada-nabu)**.
- Лицензия: **MIT** ([LICENSE](LICENSE)).
