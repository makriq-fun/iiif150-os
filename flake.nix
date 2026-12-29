{
  description = "Declarative NixOS hardware port & mainline-based Linux 7.3 LTS kernel for IIIF150 R2022 (MediaTek MT6785)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = { self, nixpkgs }:
    let
      targetSystem = "aarch64-linux";
      hostSystems = [ "x86_64-linux" "aarch64-linux" ];
      forAllHosts = f: nixpkgs.lib.genAttrs hostSystems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # Reusable NixOS modules for downstream private server configurations
      nixosModules = {
        default = ./modules;
        hardware = ./modules/hardware.nix;
        battery-guard = ./modules/battery-guard;
        connectivity = ./modules/connectivity.nix;
        host-usb-network = ./modules/host/usb-network.nix;
        example = ./examples/configuration.nix;
      };

      # Example NixOS configuration (add your own SSH key in a separate private repo)
      nixosConfigurations.example = nixpkgs.lib.nixosSystem {
        system = targetSystem;
        modules = [
          self.nixosModules.default
          self.nixosModules.example
        ];
      };

      # Pure Nix packages for kernel, modules, device tree, initramfs, empty.dtbo, and boot.img
      packages = forAllHosts (pkgs:
        let
          k = import ./kernel { inherit pkgs; };
        in
        {
          default = k.bootImage;
          kernel = k.kernel;
          kernel-modules = k.kernelModules;
          device-tree = k.deviceTree;
          empty-dtbo = k.emptyDtbo;
          initramfs = k.initramfs;
          initramfs-rescue-telnet = k.initramfsRescueTelnet;
          boot-image = k.bootImage;
          boot-image-rescue-telnet = k.bootImageRescueTelnet;
        }
      );

      # Convenience apps: `nix run .#deploy`, `nix run .#flash-brom`, etc.
      apps = forAllHosts (pkgs: {
        deploy = {
          type = "app";
          meta.description = "Deploy a NixOS flake configuration to the IIIF150 R2022 over USB RNDIS";
          program = toString (pkgs.writeShellScript "iiif150-deploy" ''
            exec ${./scripts/deploy.sh} "$@"
          '');
        };
        install-modules = {
          type = "app";
          meta.description = "Install built Linux kernel modules to the phone with root:root ownership (per-release, preserving older kernels)";
          program = toString (pkgs.writeShellScript "iiif150-install-modules" ''
            export PATH="${pkgs.lib.makeBinPath [ pkgs.rsync pkgs.openssh pkgs.coreutils ]}:$PATH"
            exec ${./scripts/install-modules.sh} "$@"
          '');
        };
        patch-vbmeta = {
          type = "app";
          meta.description = "Patch stock Android vbmeta*.bin images to disable AVB verification (flags=0x3)";
          program = toString (pkgs.writeShellScript "iiif150-patch-vbmeta" ''
            exec ${pkgs.python3}/bin/python3 ${./kernel/tools/patch-vbmeta.py} "$@"
          '');
        };
        flash-brom = {
          type = "app";
          meta.description = "Flash boot/dtbo (and optionally vbmeta) via MediaTek BROM using mtkclient";
          program = toString (pkgs.writeShellScript "iiif150-flash-brom" ''
            export PATH="${pkgs.lib.makeBinPath [ pkgs.mtkclient pkgs.coreutils ]}:$PATH"
            exec ${./scripts/flash-brom.sh} "$@"
          '');
        };
      });

      # Lightweight verification checks (`nix flake check`)
      checks = forAllHosts (pkgs:
        let
          k = import ./kernel { inherit pkgs; };
        in
        {
          empty-dtbo = k.emptyDtbo;
          battery-guard = pkgs.runCommand "check-battery-guard" {} ''
            bash ${./tests/battery-guard.sh} ${./modules/battery-guard/battery-guard.sh} ${./modules/battery-guard/battery-ntc.sh}
            touch "$out"
          '';
          deploy = pkgs.runCommand "check-deploy" {} ''
            bash ${./tests/deploy.sh} ${./scripts/deploy.sh}
            touch "$out"
          '';
          install-modules = pkgs.runCommand "check-install-modules" {} ''
            bash ${./tests/install-modules.sh} ${./scripts/install-modules.sh}
            touch "$out"
          '';
          initramfs = pkgs.runCommand "check-initramfs" {
            nativeBuildInputs = [ pkgs.cpio ];
          } ''
            test -s ${k.initramfs}/ramdisk.cpio
            test -s ${k.initramfs}/ramdisk.cpio.gz
            cpio -it --quiet < ${k.initramfs}/ramdisk.cpio > list.txt
            grep -qxE '(\./)?init' list.txt
            grep -qxE '(\./)?bin/busybox' list.txt
            grep -qxE '(\./)?bin/switch_root' list.txt
            touch "$out"
          '';
        }
      );

      devShells = forAllHosts (pkgs: {
        default = import ./kernel/shell.nix { inherit pkgs; };
      });
    };
}
