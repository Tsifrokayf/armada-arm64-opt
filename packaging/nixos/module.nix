{ self }:
{ config, lib, pkgs, ... }:
let
  cfg = config.services.armadaArm64Opt;
  inherit (lib) mkEnableOption mkOption mkIf types optionalString;

  envFile = pkgs.writeText "armada-opt-device.env" ''
    DEVICE_NAME="${cfg.deviceName}"
    LITTLE_CORES="${cfg.littleCores}"
    BIG_CORES="${cfg.bigCores}"
    PRIME_CORES="${cfg.primeCores}"
    GPU_DEVFREQ_PATH="${cfg.gpuDevfreqPath}"
    UFS_HOST_PATH="${cfg.ufsHostPath}"
    UFS_DEVFREQ_PATH="${cfg.ufsDevfreqPath}"
    CPU_GAME_FLOOR_PCT="${toString cfg.cpuGameFloorPct}"
    GPU_GAME_FLOOR_PCT="${toString cfg.gpuGameFloorPct}"
    GPU_GAME_POLL_MS="${toString cfg.gpuGamePollMs}"
    GPU_IDLE_POLL_MS="${toString cfg.gpuIdlePollMs}"
    EXIT_DEBOUNCE_SEC="${toString cfg.exitDebounceSec}"
    ZRAM_RECLAIM_MIB="${toString cfg.zramReclaimMiB}"
    BT_LOWLAT_ENABLE="${if cfg.bluetoothLowLatency.enable then "1" else "0"}"
    BT_QOS_FLOORS_US="${cfg.bluetoothLowLatency.qosFloorsUs}"
    BT_FLUSH_TIMEOUT_SLOTS="${toString cfg.bluetoothLowLatency.flushTimeoutSlots}"
    BT_UART_IRQ_MATCH="${cfg.bluetoothLowLatency.uartIrqMatch}"
    BT_UART_IRQ_CPU="${toString cfg.bluetoothLowLatency.uartIrqCpu}"
    BT_UART_PM_CONTROL="${cfg.bluetoothLowLatency.uartPmControl}"
  '';

  isolatorPkg = self.packages.${pkgs.system}.isolator;
  vkLayerPkg = self.packages.${pkgs.system}.gamescope-vk-layer;
in
{
  options.services.armadaArm64Opt = {
    enable = mkEnableOption "Universal ARM64 big.LITTLE gaming hardware optimizations";

    deviceName = mkOption {
      type = types.str;
      default = "generic-arm64";
      description = "Profile label written to /etc/armada-opt/device.env.";
    };

    littleCores = mkOption {
      type = types.str;
      default = "auto";
      description = "LITTLE / efficiency CPU list (e.g. '0-3', '0-2', '0-1', or 'auto').";
    };

    bigCores = mkOption {
      type = types.str;
      default = "auto";
      description = "BIG+PRIME game CPU list (e.g. '4-7', '3-7', '2-7', or 'auto').";
    };

    primeCores = mkOption {
      type = types.str;
      default = "auto";
      description = "Prime core(s) for hottest game thread steering (e.g. '7', 'none', or 'auto').";
    };

    gpuDevfreqPath = mkOption { type = types.str; default = "auto"; };
    ufsHostPath = mkOption { type = types.str; default = "auto"; };
    ufsDevfreqPath = mkOption { type = types.str; default = "auto"; };

    cpuGameFloorPct = mkOption { type = types.int; default = 50; };
    gpuGameFloorPct = mkOption { type = types.int; default = 65; };
    gpuGamePollMs = mkOption { type = types.int; default = 10; };
    gpuIdlePollMs = mkOption { type = types.int; default = 20; };
    exitDebounceSec = mkOption { type = types.int; default = 15; };
    zramReclaimMiB = mkOption { type = types.int; default = 128; };

    turnip = {
      disableCoherentOverride = mkOption {
        type = types.bool;
        default = false;
        description = "Set tu_override_uncached_as_cache_coherent=false (REQUIRED on Adreno 6xx / non-coherent SMMU for 5.4x FPS fix).";
      };
      disableSteamFrameVrLayers = mkOption {
        type = types.bool;
        default = true;
        description = "Disable incompatible Steam Frame VR Vulkan layers (rpo, fdm_injection).";
      };
      libvaDriver = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Optional LIBVA_DRIVER_NAME (e.g. 'msm' for Qualcomm Iris/Venus V4L2).";
      };
    };

    gamescopeRotatedVkLayer.enable = mkEnableOption "32x4 coalesced rotated-composite + SDR true-sRGB Vulkan layer for portrait panels without UAV UBWC";

    bluetoothLowLatency = {
      enable = mkOption { type = types.bool; default = true; };
      qosFloorsUs = mkOption { type = types.str; default = "2500,3750,7500"; };
      flushTimeoutSlots = mkOption { type = types.int; default = 16; };
      uartIrqMatch = mkOption { type = types.str; default = "qcom_geni_serial_uart"; };
      uartIrqCpu = mkOption { type = types.int; default = 3; };
      uartPmControl = mkOption { type = types.str; default = "auto"; };
    };

    memoryAndStorage = {
      enable = mkOption { type = types.bool; default = true; };
      zramPercent = mkOption { type = types.int; default = 100; };
    };

    audio = {
      enable = mkOption { type = types.bool; default = true; };
      quantum = mkOption { type = types.int; default = 480; description = "480 for Qualcomm QDSP6 (10ms), 512 for generic power-of-two codecs."; };
      minQuantum = mkOption { type = types.int; default = 240; };
      maxQuantum = mkOption { type = types.int; default = 1920; };
      powerOfTwo = mkOption { type = types.bool; default = false; };
      bluetoothHq = mkOption { type = types.bool; default = true; };
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ isolatorPkg ] ++ lib.optional cfg.gamescopeRotatedVkLayer.enable vkLayerPkg;

    environment.etc."armada-opt/device.env".source = envFile;

    # Module 01: CPU Isolator Daemon + cgroup offload
    systemd.services.armada-arm64-isolator = {
      description = "Universal ARM64 big.LITTLE Game Isolation, HW Boost & BT Low-Latency Daemon";
      wantedBy = [ "multi-user.target" ];
      after = [ "multi-user.target" "bluetooth.service" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${isolatorPkg}/libexec/armada-opt/armada-arm64-isolator";
        Restart = "always";
        RestartSec = 3;
        Nice = -5;
        OOMScoreAdjust = -500;
      };
    };

    systemd.services."user@".serviceConfig.Delegate = "cpu cpuset io memory pids";

    systemd.slices."system".sliceConfig = mkIf (cfg.littleCores != "auto" && cfg.littleCores != "none") {
      AllowedCPUs = cfg.littleCores;
    };

    # Module 02: Turnip / Adreno & VA-API environment
    environment.sessionVariables =
      (lib.optionalAttrs cfg.turnip.disableCoherentOverride {
        tu_override_uncached_as_cache_coherent = "false";
      })
      // (lib.optionalAttrs cfg.turnip.disableSteamFrameVrLayers {
        STEAM_LAUNCH_WRAPPER_RPO = "0";
        STEAM_LAUNCH_WRAPPER_FDM = "0";
        VK_LOADER_LAYERS_DISABLE = "VK_LAYER_VALVE_rpo,VK_LAYER_VALVE_fdm_injection";
      })
      // (lib.optionalAttrs (cfg.turnip.libvaDriver != null) {
        LIBVA_DRIVER_NAME = cfg.turnip.libvaDriver;
      });

    # Module 03: Gamescope rotated composite Vulkan layer
    hardware.graphics.extraPackages = lib.optional cfg.gamescopeRotatedVkLayer.enable vkLayerPkg;
    environment.variables = lib.optionalAttrs cfg.gamescopeRotatedVkLayer.enable {
      VK_ADD_IMPLICIT_LAYER_PATH = "${vkLayerPkg}/share/vulkan/implicit_layer.d";
    };

    # Module 05: Bluetooth Gamepad Low-Latency
    boot.extraModprobeConfig = mkIf cfg.bluetoothLowLatency.enable ''
      options bluetooth disable_ertm=1
    '';

    hardware.bluetooth.settings = mkIf cfg.bluetoothLowLatency.enable {
      General = {
        ControllerMode = "dual";
        FastConnectable = true;
      };
      LE = {
        MinConnectionInterval = 6;
        MaxConnectionInterval = 6;
        ConnectionLatency = 0;
        ConnectionSupervisionTimeout = 300;
      };
      GATT = {
        Cache = "always";
        NotifyMultiple = false;
      };
    };

    hardware.bluetooth.input = mkIf cfg.bluetoothLowLatency.enable {
      General = {
        IdleTimeout = 0;
        UserspaceHID = false;
        ClassicBondedOnly = true;
        LEAutoSecurity = true;
      };
    };

    systemd.services.bluetooth.serviceConfig = mkIf cfg.bluetoothLowLatency.enable {
      MemorySwapMax = 0;
      MemoryLow = "32M";
      Nice = -10;
    };

    # Module 06: Memory, ZRAM, UFS/NVMe & TasksMax=infinity
    boot.kernel.sysctl = mkIf cfg.memoryAndStorage.enable {
      "vm.vfs_cache_pressure" = 50;
      "vm.compaction_proactiveness" = 0;
      "vm.stat_interval" = 10;
      "kernel.sched_autogroup_enabled" = 0;
      "net.core.default_qdisc" = "fq";
      "net.ipv4.tcp_congestion_control" = "bbr";
      "net.ipv4.tcp_mtu_probing" = 1;
    };

    systemd.tmpfiles.rules = mkIf cfg.memoryAndStorage.enable [
      "w /sys/kernel/mm/transparent_hugepage/enabled - - - - madvise"
      "w /sys/kernel/mm/transparent_hugepage/defrag - - - - defer+madvise"
      "w /sys/kernel/mm/lru_gen/min_ttl_ms - - - - 1000"
    ];

    zramSwap = mkIf cfg.memoryAndStorage.enable {
      enable = true;
      algorithm = "zstd";
      memoryPercent = cfg.memoryAndStorage.zramPercent;
      priority = 100;
    };

    systemd.slices."user-".sliceConfig = mkIf cfg.memoryAndStorage.enable {
      TasksMax = "infinity";
    };

    services.udev.extraRules =
      (optionalString cfg.bluetoothLowLatency.enable ''
        KERNEL=="hidraw*", SUBSYSTEM=="hidraw", KERNELS=="0005:*", TAG+="uaccess"
      '')
      + (optionalString cfg.memoryAndStorage.enable ''
        ACTION=="add|change", KERNEL=="sd[a-z]|nvme[0-9]n[0-9]|mmcblk[0-9]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none", ATTR{queue/iostats}="0", ATTR{queue/add_random}="0", ATTR{queue/rq_affinity}="2", ATTR{queue/nr_requests}="256", ATTR{queue/read_ahead_kb}="256"
      '')
      + (optionalString (cfg.turnip.libvaDriver == "msm") ''
        SUBSYSTEM=="video4linux", ATTR{name}=="qcom-iris-decoder|qcom-venus-decoder", SYMLINK+="video-dec0"
        SUBSYSTEM=="video4linux", ATTR{name}=="qcom-iris-encoder|qcom-venus-encoder", SYMLINK+="video-enc0"
      '');

    # Module 07: PipeWire Hi-Res & WirePlumber Bluetooth LDAC HQ
    services.pipewire.extraConfig.pipewire."99-armada-opt-hires" = mkIf cfg.audio.enable {
      "context.properties" = {
        "default.clock.rate" = 48000;
        "default.clock.allowed-rates" = [ 44100 48000 88200 96000 192000 ];
        "default.clock.quantum" = cfg.audio.quantum;
        "default.clock.min-quantum" = cfg.audio.minQuantum;
        "default.clock.max-quantum" = cfg.audio.maxQuantum;
        "clock.power-of-two-quantum" = cfg.audio.powerOfTwo;
      };
    };

    services.pipewire.wireplumber.extraConfig."60-armada-opt-bluez-hq" = mkIf (cfg.audio.enable && cfg.audio.bluetoothHq) {
      "monitor.bluez.properties" = {
        "bluez5.enable-sbc-xq" = true;
        "bluez5.enable-msbc" = true;
        "bluez5.enable-hw-volume" = true;
        "bluez5.codecs" = [ "ldac" "lc3" "aac" "opus_05" "opus_05_51" "sbc_xq" "sbc" ];
      };
      "monitor.bluez.rules" = [
        {
          matches = [ { "device.name" = "~bluez_card.*"; } ];
          actions.update-props."bluez5.a2dp.ldac.quality" = "hq";
        }
      ];
    };
  };
}
