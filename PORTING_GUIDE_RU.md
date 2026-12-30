# Руководство по адаптации `armada-arm64-opt` на новые ARM64-устройства

**[English](PORTING_GUIDE_EN.md) | [Русский](PORTING_GUIDE_RU.md)**

Этот документ — практический инженерный чек-лист для портирования и тонкой настройки **Armada OS** (и любого игрового ARM64 Linux с **Gamescope + Steam + FEX-Emu + Proton + Mesa**) на новый планшет, смартфон или портативную консоль.

Для каждого модуля объясняется:
1. **Зачем он нужен** (какую реальную проблему решает);
2. **Как проверить, нужен ли он именно вашему устройству**;
3. **Какие значения нужно адаптировать** в `/etc/armada-opt/device.env`, коде или ядре;
4. **Когда модуль включать НЕ нужно** (подводные камни, проверенные на реальном железе).

---

## Раздел 1. Разведка железа нового устройства (2 минуты)

Первым делом запустите на целевом устройстве скрипт авторазведки:
```bash
./scripts/probe-hardware.sh --write ./my-device.env
```
После этого проверьте 6 ключевых фактов о вашем железе вручную — они определят 90% настроек:

```bash
# 1. Топология CPU и реальная производительность ядер (cpu_capacity + max частота)
for c in /sys/devices/system/cpu/cpu[0-9]*; do
  echo "$(basename $c): cap=$(cat $c/cpu_capacity 2>/dev/null) max=$(cat $c/cpufreq/cpuinfo_max_freq 2>/dev/null)"
done

# 2. Когерентность SMMU (КРИТИЧНО для Mesa Turnip на Qualcomm!)
dmesg | grep -iE 'iommu|smmu|non-coherent|adreno|kgsl' | head -20

# 3. Нативное разрешение экрана (если ширина < высоты -> панель портретная, Gamescope её поворачивает!)
cat /sys/class/drm/card*-*/modes | head -5

# 4. Поддерживает ли GPU UAV UBWC (нужно для решения по Vulkan-слою Gamescope)
vulkaninfo 2>/dev/null | grep -iE 'deviceName|driverInfo|storageImage' | head -10

# 5. Аппаратный период звука ALSA (нужно для PipeWire quantum без xruns)
grep -r 'period_size' /proc/asound/card*/pcm*/sub*/hw_params 2>/dev/null

# 6. Прерывание Bluetooth UART (для привязки IRQ на чистое LITTLE-ядро)
grep -iE 'uart|bt|hci' /proc/interrupts
```

---

## Раздел 2. Модуль 01 — CPU-изолятор и динамический Prime-пиннинг

**Файлы:** `modules/01-cpu-isolator/`

### Зачем это нужно
На ARM64 big.LITTLE слабые E-ядра (Cortex-A55 / A510, `cpu_capacity ≈ 250–350`) в **3–4 раза медленнее** старших ядер A76/A77/A78/X-серии (`830–1024`). Стандартный планировщик Linux легко сажает главный поток игры или `dxvk-cs` на E-ядро (или делит Prime-ядро с `steamwebhelper` / `gamescope` / `kworker`), что вызывает рваный фреймтайм и потерю 20–40% FPS.

### Как адаптировать под свой SoC
`armada-arm64-isolator` умеет определять кластеры сам (`LITTLE_CORES="auto"`), но для надёжности лучше сверить с таблицей:

| Платформа | Конфигурация | `LITTLE_CORES` | `BIG_CORES` | `PRIME_CORES` |
|---|---|---|---|---|
| SM8150 / SM8250 / SM8350 / SM8450 | `4 + 3 + 1` | `0-3` | `4-7` | `7` |
| SM8550 (Snapdragon 8 Gen 2) | `3 + 4 + 1` | `0-2` | `3-7` | `7` |
| SM8650 (Snapdragon 8 Gen 3) | `2 + 5 + 1` | `0-1` | `2-7` | `7` |
| SM8750 (Snapdragon 8 Elite, Oryon) | `6 + 2` | `0-1` *(выделить 2 под фон)* | `2-7` | `6-7` |
| RK3588 (4×A55 + 4×A76) | `4 + 4` | `0-3` | `4-7` | `none` |
| Любой 6-ядерный (4+2 / 2+4) | `4 + 2` | `0-3` | `4-5` | `none` |

### Важные параметры в `device.env`
- **`CPU_GAME_FLOOR_PCT` (`40`–`55`)** и **`GPU_GAME_FLOOR_PCT` (`55`–`70`)**: минимальная «полка» частоты во время активной игры (в процентах от максимальной частоты из OPP-таблицы вашего чипа — безопасно на любом SoC!). Если устройство сильно греется или имеет слабый корпус без кулера, снизьте до `35` / `50`.
- **`EXIT_DEBOUNCE_SEC="15"`**: задержка перед возвратом в тихий режим после закрытия процесса игры. Защищает от лагов при сворачивании, перезапуске лаунчера или смене уровня.
- **`ZRAM_RECLAIM_MIB="128"`**: при запуске игры мягко сжимает холодные фоновые сервисы `system.slice` в ZRAM, освобождая физическую ОЗУ игре. На устройствах с `12–16 ГБ` RAM можно поставить `0` или `64`.
- **Важно для систем с `systemd`:** убедитесь, что drop-in `user@.service.d/10-armada-opt-cpuset.conf` (`Delegate=cpu cpuset ...`) установлен — без него `AllowedCPUs=` у пользовательских сервисов `pipewire`/`wireplumber` не применяется!

---

## Раздел 3. Модуль 02 — Mesa Turnip и Adreno GPU

**Файлы:** `modules/02-adreno-turnip/`

### Критическая ловушка: `tu_override_uncached_as_cache_coherent`
Proton 11 ARM64 (и сборки под Steam Frame / Adreno 750) по умолчанию включает переменную `tu_override_uncached_as_cache_coherent=true`.
- На **Adreno 6xx (SM8150 / SM8250 / SM8350 / SDM845)** шина SMMU **не когерентна** (`dmesg` содержит `non-coherent table walk`). Принудительный `MSM_BO_CACHED_COHERENT` вызывает шторм кэш-снупинга CPU на каждой текстуре и **роняет FPS в 5×** (`4.2 → 22.8 FPS` на Adreno 640)!
- На **Adreno 740 / 750 (SM8550 / SM8650)** SMMU аппаратно когерентна, поэтому там нужно ставить `TU_COHERENT_OVERRIDE="auto"` (не трогать дефолт Turnip) и при желании проверять A/B-замером.
- На **Adreno 730 (SM8450 / SM8475)** обязательно проверьте `dmesg | grep -i non-coherent` и сравните FPS с `false` и `true` в реальной 3D-игре!

### VR-слои Steam Frame
`STEAM_LAUNCH_WRAPPER_RPO=0`, `STEAM_LAUNCH_WRAPPER_FDM=0` и `VK_LOADER_LAYERS_DISABLE=VK_LAYER_VALVE_rpo,VK_LAYER_VALVE_fdm_injection` **нужны на всех планшетах и портативках** (эти слои предназначены только для VR-шлемов с foveated rendering и могут ломать или замедлять рендер).

### Ловушка устаревших микрокодов GPU (`.fw` перекрывает `.fw.xz`!)
На Linux загрузчик прошивок ядра ищет сначала **несжатый** файл (`a630_sqe.fw`, `a640_gmu.bin`, `a650_sqe.fw`), и только потом сжатый (`.xz` / `.zst`).
Если ваш device-пакет ставит старый несжатый `a630_sqe.fw` в `/usr/lib/firmware/qcom/`, он **молча перекроет** свежий `a630_sqe.fw.xz` из системного `linux-firmware` / `qcom-firmware`!
Проверьте на своём устройстве:
```bash
ls -la /usr/lib/firmware/qcom/a6* /usr/lib/firmware/qcom/a7*
dmesg | grep -iE 'sqe|gmu|adreno'
```
Удалите устаревший несжатый дубликат (если в ядре включён `CONFIG_FW_LOADER_COMPRESS_XZ=y`) и обновите `initramfs`/UKI (`dracut`). **Внимание:** OEM-подписанный `*_zap.mbn` (например `a640_zap.mbn` или `a650_zap.mbn`) **НИКОГДА не удаляйте** — он специфичен для конкретного производителя устройства!

---

## Раздел 4. Модуль 03 — Vulkan-слой ускорения повёрнутого Gamescope

**Файлы:** `modules/03-gamescope-rotated-vk-layer/`

### Когда этот слой даёт огромный прирост (2.6×–4.2×)
Слой нужен, если выполняются **оба** условия:
1. Экран вашего планшета/портативки **физически портретный** (например `1600×2560` на Pad 5, `1800×2880` на Pad 6, `1600×2560` на Legion Y700, `1080×1920` на Retroid Pocket 5), и Gamescope запускается с `--force-orientation right` или `left`.
2. У вашего GPU **нет аппаратного `supports_uav_ubwc`** (все **Adreno 6xx**: A618/A630/A640/A650/A660, большинство **Mali**). В этом случае Gamescope рендерит композит в `LINEAR` буфер, и стоковый тайл `8×8` / `16×16` при повороте на 90° пишет по столбцам с огромным шагом по памяти (6400+ байт между соседними потоками), съедая до **67% мощности GPU при 60 FPS**.

### Когда слой НЕ нужен
- У вас **нативный альбомный дисплей** (поворота нет).
- У вас **Adreno 740 / 750+** с рабочим `supports_uav_ubwc` (там буфер композита уже тайловый UBWC — проверьте реальное время кадра Gamescope перед включением).

### Как работает и как адаптировать
- Код `src/vk_layer_armada_gs_opt.c` **не требует заголовков Vulkan SDK** и компилируется за 1 секунду на любом ARM64 Linux:
  ```bash
  cd modules/03-gamescope-rotated-vk-layer
  make && sudo make install
  ```
- Активируется **строго для процесса `/usr/bin/gamescope`** (проверка `/proc/self/exe` + переменная `ARMADA_GS_OPT=1` из обёртки) — на сами игры и Proton не влияет вообще.
- Автоматически переписывает **и `cs_composite_blit` (`8×8`, `ЛИНЕЙН.`), и `cs_composite_rcas_16x16` (`16×16`, `РЕЗК.` FSR / `SGSR`)** в транспонированный **`LocalSize(32,4,1)`** (128 потоков = полный вейв Adreno, 32 пикселя подряд = 128-байтная кэш-линия).
- Для SDR-панелей (`SpecId 5 c_output_eotf == 0`) убирает лишний `17×17×17` 3D-LUT и программный 4× `textureGather`, **сохраняя аппаратный `sRGB → linear`, линейный блендинг, резкость `FsrRcasF` и точный `linearToSrgb` на выходе** (никакого провала контраста!). При подключении внешнего **HDR**-экрана (`c_output_eotf != 0`) автоматически включается полный 3D-LUT.
- Если на вашем дисплее используется аппаратный ICC/3D-LUT профиль калибровки цвета и вы хотите оставить 3D-LUT, но получить `32×4` коалесцинг — добавьте `export ARMADA_GS_KEEP_LUT=1` в `gamescope-opt-wrapper`.
- **Важно про OLED:** файл `90-armada-gs-lcd.lua` выключает `paint_mura_plane` (компенсацию муры OLED). Если на вашем устройстве **OLED-экран с профилем муры**, уберите строку `paint_mura_plane` из Lua-скрипта.
- **Проверка после установки:**
  ```bash
  journalctl --user -u 'gamescope-session-plus@*' -b | grep armada-gs-opt
  # Должны появиться строки:
  # [armada-gs-opt] Patched rotated blit-8x8 shader -> 32x4 coalesced + true-sRGB fast path ...
  # [armada-gs-opt] Patched rotated RCAS-16x16 shader -> 32x4 coalesced + true-sRGB fast path ...
  ```

---

## Раздел 5. Модуль 04 — FEX-Emu (`Multiblock=1`)

**Файлы:** `modules/04-fex-emu/enable-multiblock.py`

### Почему это работает
По умолчанию FEX компилирует по одному базовому блоку x86 за раз. Включение `"Multiblock": "1"` позволяет JIT-компилятору оптимизировать горячие циклы сразу через несколько базовых блоков — на Snapdragon 860 это дало **`+47%`** производительности x86_64 в простое и **`+29%`** под активной игрой.

### Как проверить на своём SoC
Проведите быстрый A/B-тест через FEX (любой CPU-цикл x86_64 под `FEXInterpreter`):
```bash
FEX_MULTIBLOCK=0 time FEXInterpreter /usr/bin/x86_test_bin
FEX_MULTIBLOCK=1 time FEXInterpreter /usr/bin/x86_test_bin
```
Если в конкретной редкой игре возникнет нестабильность, глобальную настройку отключать не нужно — достаточно задать `"Multiblock": "0"` в индивидуальном `AppConfig` FEX для этой игры.

---

## Раздел 6. Модуль 05 — Низкая задержка Bluetooth-геймпадов и Wi-Fi BDF

**Файлы:** `modules/05-bluetooth-lowlat/`

### Универсальная часть (работает на ЛЮБОМ ARM64 Linux)
1. **`disable_ertm=1`** (`90-armada-bt.conf`): отключает ретрансмиссии L2CAP ERTM для Classic BR/EDR геймпадов (Xbox `045e:02e0`, DualShock 4, DualSense, BSP-D11).
2. **`UserspaceHID=false`** (`input.conf`): переводит Classic HID напрямую в ядерный драйвер **`hidp.ko`** вместо прогона каждого пакета через `bluetoothd` / `uhid` в userspace.
3. **`61-armada-bt-hidraw.rules`**: даёт Steam Input прямой доступ к `/dev/hidraw*` без задержек evdev.
4. **BLE `7.5 мс`** (`main.conf`: `Min/MaxConnectionInterval=6`, `ConnectionLatency=0`, `NotifyMultiple=false`).
5. **Защита от свопа** (`bt-lowlat-service.conf`): `MemorySwapMax=0`, `MemoryLow=32M`, `Nice=-10` для `bluetooth.service` и `inputplumber.service`.
6. **Динамический тюнинг HCI в `armada-arm64-isolator`** (при подключении любого BT HID-устройства):
   - Отключает **HCI Sniff / Hold** (`LinkPolicy = 0x0001` + `Exit Sniff Mode`).
   - Пробует согласовать **`HCI_QoS_Setup`** по списку `BT_QOS_FLOORS_US` (`2500 → 3750 → 7500 мкс`) — контроллер сам примет минимальный поддерживаемый аппаратный пол (на WCN3990 это `2.5 мс`, что снижает реальный интервал опроса геймпада с `21–25 мс` до **`10–11 мс` / 92 Гц**!).
   - Ставит **`Automatic Flush Timeout = 16 слотов (10 мс)`**, чтобы при краткой помехе в эфире старые пакеты сбрасывались, а не копились в очередь.
   - Сбрасывает ядерные **`EV_ABS fuzz=0` и `flat=0`** на всех 6 осях стиков — убирает микросглаживание и двойную мёртвую зону.

### Критический подводный камень!
> **НИКОГДА не отправляйте `HCI_Switch_Role -> 1` (перевод геймпада в Master)** в универсальном демоне! На многих геймпадах (например на чипе **Yichip `0x050e`** — BSP-D11 и аналоги) попытка сменить роль вызывает мгновенный разрыв связи (`status 0x16`). Хост должен оставаться Master (`Role 0`).

### Адаптация под конкретный чип Wi-Fi / Bluetooth (Qualcomm WCN3990 / WCN6855 / QCA6390)
1. **BT UART IRQ и управление питанием:**
   Найдите свой UART в `/proc/interrupts` (`grep -i uart /proc/interrupts`) и путь `power/control` (`ls /sys/devices/platform/soc*/*geniqup*/*.serial/power/control`), затем пропишите `BT_UART_IRQ_MATCH` и `BT_UART_PM_CONTROL` в `/etc/armada-opt/device.env` (или оставьте `auto`).
2. **Извлечение родного Wi-Fi BDF (`+10..15 дБм`!) и свежей прошивки Bluetooth:**
   Апстримный `linux-firmware` часто не содержит RF-калибровки антенн конкретной модели планшета/телефона и откатывается на общий профиль Qualcomm MTP, из-за чего Wi-Fi ловит заметно хуже, чем в Android.
   Используйте шаблон `modules/05-bluetooth-lowlat/qcom-wifi-bt-bdf-template.py`:
   - Смонтируйте read-only раздел `modem_a` и посмотрите список файлов `image/bd*.bin` (найдите BDF под кодовое имя вашей платы, например `bd_k82g.bin` для Xiaomi Pad 5).
   - Посмотрите в `dmesg | grep -iE 'ath10k|ath11k|ath12k'` точную строку поиска `board-id` (`bus=snoc,qmi-board-id=...`).
   - Смонтируйте `bluetooth_a` и найдите актуальные `*.tlv` и `*.bin` (`crbtfw32.tlv`/`crnv32.bin` для WCN3990, `hpbtfw21.tlv`/`hpnv21.bin` для WCN6855, `msbtfw11.mbn` для WCN6750/7850).
   - Вставьте эти имена в шаблон и подключите как oneshot systemd-сервис до `NetworkManager` и `bluetooth`.

---

## Раздел 7. Модуль 06 — Память (4/6/8/12+ ГБ), накопитель и cgroups

**Файлы:** `modules/06-memory-storage-cgroups/`

### Расчёт `ZRAM` под объём ОЗУ вашего устройства

| Физическая ОЗУ | Рекомендуемый `ZRAM_SIZE_EXPR` | Пояснение |
|---|---|---|
| **4 ГБ** | `min(ram, 4096)` | `1:1` zstd даёт ~7–8 ГБ эффективной памяти для лёгких PC-игр |
| **6 ГБ** | `min(ram, 6144)` | Оптимум (проверено на Pad 5: сжатие `~5.5×`, Steam + Proton + FEX не падают по OOM) |
| **8 ГБ** | `min(ram, 8192)` | Полный запас под тяжёлые DX11/DX12-игры через DXVK/VKD3D |
| **12–16 ГБ** | `min(ram / 2, 8192)` | Больше 8 ГБ ZRAM обычно не требуется, экономит CPU на компрессии |

- **`THP=madvise` + `defrag=defer+madvise` + `MGLRU min_ttl_ms=1000`**: предотвращает раздувание 2-мегабайтных страниц на 4–8 ГБ RAM и вытеснение горячего рабочего набора игры в ZRAM.
- **`TasksMax=infinity`** (`user-.slice` и `gamescope-session-plus@`): обязателен везде, где запускаются Steam + Proton + FEX + DXVK (иначе на 2500+ потоках случаются отказы `fork()`).
- **Накопитель (`60-armada-storage-iosched.rules`)**: для всех флеш-накопителей (`UFS`, `NVMe`, `eMMC` с `rotational=0`) выставляет `scheduler=none`, `rq_affinity=2`, `read_ahead_kb=256`.

---

## Раздел 8. Модуль 07 — Звук PipeWire / WirePlumber и видео VA-API

**Файлы:** `modules/07-audio-video/`

### Подбор `PW_QUANTUM` под ваш звуковой тракт
Запустите любой звук и проверьте реальный аппаратный период DMA:
```bash
grep -r 'period_size' /proc/asound/card*/pcm*/sub*/hw_params 2>/dev/null
```
- Если там **`480`** (или `960` / `240` — стандарт для всех **Qualcomm QDSP6 / ADSP** на SM8150–SM8650): ставьте `PW_QUANTUM=480`, `PW_MIN_QUANTUM=240`, `PW_MAX_QUANTUM=1920`, `PW_POW2=false`. Это даёт задержку `10 мс` и **`0` xruns** под нагрузкой.
- Если там степень двойки (**`256` / `512` / `1024`** — I2S, HDA, USB Audio, RK3588): ставьте `PW_QUANTUM=512` (или `256`), `PW_POW2=true`.
- **Bluetooth HQ (`60-armada-bluez-hq.conf`)**: универсальный для всех устройств — включает **LDAC HQ (990 kbps)**, **LC3**, **SBC-XQ**, **AAC** и аппаратную громкость.

### Аппаратное декодирование видео (VA-API / V4L2)
- **Qualcomm (Iris / Venus):** правило `60-qcom-iris-v4l2.rules` создаёт `/dev/video-dec0` и `/dev/video-enc0`, а `LIBVA_DRIVER_NAME=msm` включает декодер в Steam/Chromium/ffmpeg. Проверка: `ffmpeg -hwaccel vaapi -vaapi_device /dev/dri/renderD128 ...` (ошибок `video-dec0` в `steamwebhelper.log` быть не должно).
- **Rockchip RK3588 / MediaTek:** `rkmpp` / `v4l2-request` — ставьте `LIBVA_DRIVER="auto"` и используйте соответствующий драйвер вашей платформы.

---

## Раздел 9. Модуль 08 — Оптимизация mainline-ядра и быстрая зарядка

**Файлы:** `modules/08-kernel-tuning/`

### 1. Компиляция под микроархитектуру вашего SoC
При сборке ядра передайте `KCFLAGS` под старшие ядра вашего процессора и смержите `arm64-gaming-debloat.config`:

| Поколение SoC | Старшие ядра | Рекомендуемый `KCFLAGS` |
|---|---|---|
| SM8150 (Snapdragon 855/860), RK3588 | Cortex-A76 | `-mcpu=cortex-a76 -mtune=cortex-a76` |
| SM8250 (Snapdragon 865/870) | Cortex-A77 | `-mcpu=cortex-a77 -mtune=cortex-a77` |
| SM8350 (Snapdragon 888) | Cortex-X1 / A78 | `-mcpu=cortex-a78 -mtune=cortex-x1` |
| SM8450 / SM8475 (8 Gen 1 / 8+ Gen 1) | Cortex-X2 / A710 | `-mcpu=cortex-a710 -mtune=cortex-x2` |
| SM8550 (Snapdragon 8 Gen 2) | Cortex-X3 / A715 | `-mcpu=cortex-a715 -mtune=cortex-x3` |
| SM8650 (Snapdragon 8 Gen 3) | Cortex-X4 / A720 | `-mcpu=cortex-a720 -mtune=cortex-x4` |

Также добавьте **`audit=0`** в `cmdline` ядра — убирает спам подсистемы аудита в `dmesg` и лишние проверки на системных вызовах.

### 2. Какие патчи ядра брать с собой на новое устройство
- **`0001-drm-msm-adreno-responsive-devfreq-boost.patch`** — **подходит ВСЕМ Qualcomm с `drm/msm`** (Adreno 6xx и 7xx): снижает `polling_ms` с `50` до `15 мс`, `upthreshold` с `50%` до `35%`, поднимает `idle_work` с `1` до `50 мс`, чтобы GPU не ронял частоту между кадрами.
- **`0002-nvmem-qcom-spmi-sdam-fix-nvmem-size.patch`** — **подходит ВСЕМ Qualcomm с PMIC SDAM** (PM8150/PM8150B/PM8350 и др.), если в `dmesg` есть ошибки `-34` (`-ERANGE`) от `rtc-pm8xxx` или `qcom-fg` и не работает `/dev/rtc0`.
- **`0003-example-sm8150-gpu-oc-and-ddr-bw.dts.patch`** — **только как шаблон!** На каждом SoC свои безопасные OPP-частоты, `RPMH_REGULATOR_LEVEL_*`, `opp-peak-kBps` и `opp-supported-hw` — сверяйте строго с `dtsi` вашего SoC и проверяйте отсутствие `hangcheck` под длительной нагрузкой.
- **`0004-example-qcom-smb5-fast-charge-3a.patch` + `qcom-ppsd-template.py`** — **только для устройств с 2:1 charge-pump (LN8000 / SMB1390 / BQ2597x) и TCPM USB-PD PPS!** Обязательно подгоните `PPS_MAX_VBAT_UV`, `PPS_MAX_CURR_UA` и температурные пороги `TEMP_*_DECI_C` строго под паспорт вашей батареи (не превышайте `0.5C`–`0.7C` без аппаратной термозащиты!).

---

## Раздел 10. Финальный чек-лист проверки после портирования

После установки и холодной перезагрузки нового устройства прогоните 8 проверок:
```bash
# 1. Все оптимизации и изолятор активны
armada-opt-status

# 2. 0 упавших системных и пользовательских юнитов
systemctl --failed; systemctl --user --failed

# 3. 0 ошибок GPU / SDAM / RTC / fork-лимитов в dmesg
dmesg -l err,crit,alert,emerg | grep -iE 'adreno|gpu|hangcheck|sdam|rtc|fork rejected' || echo "CLEAN"

# 4. Аппаратные часы синхронны с системой
sudo hwclock -r && date

# 5. PipeWire: 0 xruns под нагрузкой в игре
pw-top -b -n 2

# 6. Vulkan-слой подхватил оба шейдера Gamescope (если включён)
journalctl --user -u 'gamescope-session-plus@*' -b | grep armada-gs-opt

# 7. Видеодекодер VA-API работает
ls -la /dev/video-dec0 && vainfo 2>/dev/null | head -15

# 8. Bluetooth геймпад: проверить, что изолятор применил QoS и сбросил fuzz/flat
journalctl -u armada-arm64-isolator -b | grep -i 'BT HID'
```
