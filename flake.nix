{
  description = "Universal modular ARM64 hardware optimization kit for NixOS / Armada OS / Linux gaming";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      supportedSystems = [ "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs supportedSystems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: {
        gamescope-vk-layer = pkgs.stdenv.mkDerivation {
          pname = "armada-gamescope-vk-layer";
          version = "1.0.0";
          src = ./modules/03-gamescope-rotated-vk-layer;
          makeFlags = [
            "LIBDIR=/lib"
            "DESTDIR=$(out)"
          ];
          installPhase = ''
            runHook preInstall
            mkdir -p $out/lib $out/share/vulkan/implicit_layer.d
            install -m 755 libVkLayer_armada_gs_opt.so $out/lib/libVkLayer_armada_gs_opt.so
            substitute VkLayer_armada_gs_opt.json $out/share/vulkan/implicit_layer.d/VkLayer_armada_gs_opt.json \
              --replace-fail "/usr/lib64/libVkLayer_armada_gs_opt.so" "$out/lib/libVkLayer_armada_gs_opt.so"
            runHook postInstall
          '';
          meta = with pkgs.lib; {
            description = "Gamescope rotated-composite 32x4 coalescing + SDR true-sRGB Vulkan layer for ARM64 GPUs";
            license = licenses.mit;
            platforms = [ "aarch64-linux" ];
          };
        };

        isolator = pkgs.stdenvNoCC.mkDerivation {
          pname = "armada-arm64-isolator";
          version = "1.0.0";
          src = ./.;
          nativeBuildInputs = [ pkgs.makeWrapper ];
          installPhase = ''
            mkdir -p $out/libexec/armada-opt $out/bin
            install -m 755 modules/01-cpu-isolator/armada-arm64-isolator $out/libexec/armada-opt/armada-arm64-isolator
            install -m 755 scripts/armada-opt-status $out/bin/armada-opt-status
            install -m 755 scripts/probe-hardware.sh $out/bin/armada-opt-probe
            patchShebangs $out/libexec/armada-opt $out/bin
            wrapProgram $out/libexec/armada-opt/armada-arm64-isolator \
              --prefix PATH : ${pkgs.lib.makeBinPath [ pkgs.python3 ]}
          '';
          meta = with pkgs.lib; {
            description = "Universal ARM64 big.LITTLE game isolator, dynamic Prime steering & BT low-latency daemon";
            license = licenses.mit;
            platforms = [ "aarch64-linux" ];
          };
        };

        default = self.packages.${pkgs.system}.isolator;
      });

      nixosModules.default = import ./packaging/nixos/module.nix { inherit self; };
      nixosModules.armada-arm64-opt = self.nixosModules.default;
    };
}
