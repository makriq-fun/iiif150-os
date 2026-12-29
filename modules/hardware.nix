{ config, lib, pkgs, ... }:

let
  hwCfg = config.hardware.iiif150;
  usbCfg = config.services.iiif150.usbGadgetNetwork;
  serialCfg = config.services.iiif150.serialConsole;
  moduleDir =
    if hwCfg.kernelModulesPackage != null
    then "${hwCfg.kernelModulesPackage}/lib/modules"
    else "/lib/modules";
in
{
  options.hardware.iiif150 = {
    kernelModulesPackage = lib.mkOption {
      type = lib.types.nullOr lib.types.package;
      default = null;
      description = ''
        Optional Nix derivation providing `/lib/modules/<kver>` for the external
        Linux kernel. When set, `/lib/modules` is managed declaratively from
        the Nix store (owned by root:root) instead of manually copied files.
      '';
    };

    cpuGovernor = lib.mkOption {
      type = lib.types.str;
      default = "schedutil";
      description = "CPU frequency governor applied across Cortex-A55 and Cortex-A76 clusters.";
    };

    cpuIdle = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Enable deep PSCI CPU idle states (cpu-off, 0x00010001) on all CPU cores
          via cpuidle sysfs after boot (masterxq/linux registers PSCI states disabled
          by default unless cpuidle_psci.states_on=1 is passed).
        '';
      };
    };

    preloadModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "bridge"
        "br_netfilter"
        "veth"
        "nf_conntrack"
        "nf_tables"
        "nf_nat"
        "nft_ct"
        "nft_reject"
        "nft_reject_inet"
        "nft_limit"
        "nft_log"
        "xt_nat"
        "xt_MASQUERADE"
        "xt_conntrack"
        "xt_addrtype"
        "ip_tables"
        "iptable_nat"
        "iptable_filter"
        "tun"
      ];
      description = "Kernel modules preloaded before firewall and container runtimes start.";
    };
  };

  options.services.iiif150.usbGadgetNetwork = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Configure static systemd-networkd IP on the USB RNDIS gadget link (usb0/rndis0).";
    };

    address = lib.mkOption {
      type = lib.types.str;
      default = "10.150.0.2/24";
      description = "Static IPv4 address/CIDR for the phone's USB RNDIS interface.";
    };

    gateway = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "10.150.0.1";
      description = "Default gateway via the host PC over USB RNDIS (set null to disable).";
    };

    dns = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "1.1.1.1" "8.8.8.8" ];
      description = "DNS servers configured on the USB RNDIS link.";
    };
  };

  options.services.iiif150.serialConsole = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable serial getty on USB ACM console (/dev/ttyGS0).";
    };

    autologinRoot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Automatically log in as root on /dev/ttyGS0 without a password.
        Disabled by default for security; only enable if you explicitly want
        unauthenticated physical USB serial console access.
      '';
    };
  };

  config = {
    # Kernel and initramfs live in Android `boot` (/dev/sdc36) and `dtbo` (/dev/sdc39)
    # partitions (mainline-based Linux 7.3 LTS).
    boot.kernel.enable = false;
    boot.initrd.enable = false;
    boot.loader.grub.enable = false;
    boot.loader.generic-extlinux-compatible.enable = false;

    # Root filesystem lives on UFS userdata partition (/dev/sdc44, ~229 GiB ext4)
    fileSystems."/" = lib.mkDefault {
      device = "/dev/disk/by-partlabel/userdata";
      fsType = "ext4";
      options = [ "noatime" ];
    };

    fileSystems."/tmp" = lib.mkDefault {
      device = "tmpfs";
      fsType = "tmpfs";
      options = [ "nosuid" "nodev" "mode=1777" ];
    };

    swapDevices = lib.mkDefault [
      {
        device = "/swapfile";
        size = 4096;
        priority = 10;
      }
    ];

    zramSwap = {
      enable = lib.mkDefault true;
      algorithm = lib.mkDefault "lz4";
      memoryPercent = lib.mkDefault 50;
      priority = lib.mkDefault 100;
    };

    # Point kmod/modprobe/systemd to our external kernel modules
    environment.variables.MODULE_DIR = moduleDir;
    systemd.globalEnvironment.MODULE_DIR = moduleDir;

    systemd.tmpfiles.rules =
      if hwCfg.kernelModulesPackage != null then
        [ "L+ /lib/modules - - - - ${hwCfg.kernelModulesPackage}/lib/modules" ]
      else
        [ "d /lib/modules 0755 root root -" ];

    # Pre-load networking modules needed by nftables/Docker
    systemd.services.iiif150-kernel-modules = {
      description = "Load external Linux kernel networking modules";
      wantedBy = [ "network-pre.target" ];
      before = [ "network-pre.target" "firewall.service" "nftables.service" "docker.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        export MODULE_DIR=${lib.escapeShellArg moduleDir}
        for m in ${lib.escapeShellArgs hwCfg.preloadModules}; do
          ${pkgs.kmod}/bin/modprobe "$m" 2>/dev/null || true
        done
      '';
    };

    # CPU frequency governor across Cortex-A55 and Cortex-A76 clusters
    systemd.services.iiif150-powersave = {
      description = "Configure CPU frequency governor (${hwCfg.cpuGovernor})";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        # Unlock full MT6785 OPP frequency ceiling on kernels (e.g. masterxq 7.3)
        # that default mediatek-cpufreq cap0/cap6 to the bootloader OPP until set.
        if [ -w /sys/module/mediatek_cpufreq/parameters/cap0 ] && [ -r /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq ]; then
          cat /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq > /sys/module/mediatek_cpufreq/parameters/cap0 2>/dev/null || true
        fi
        if [ -w /sys/module/mediatek_cpufreq/parameters/cap6 ] && [ -r /sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq ]; then
          cat /sys/devices/system/cpu/cpufreq/policy6/cpuinfo_max_freq > /sys/module/mediatek_cpufreq/parameters/cap6 2>/dev/null || true
        fi
        for c in /sys/devices/system/cpu/cpu*/cpufreq; do
          [ -w "$c/scaling_governor" ] && echo ${lib.escapeShellArg hwCfg.cpuGovernor} > "$c/scaling_governor" 2>/dev/null || true
          if [ -r "$c/cpuinfo_min_freq" ] && [ -w "$c/scaling_min_freq" ]; then
            cat "$c/cpuinfo_min_freq" > "$c/scaling_min_freq" 2>/dev/null || true
          fi
        done
        # Enable/disable PSCI deep CPU idle states (state1+ = cpu-off) declaratively
        IDLE_DISABLE=${if hwCfg.cpuIdle.enable then "0" else "1"}
        for st in /sys/devices/system/cpu/cpu*/cpuidle/state[1-9]*/disable; do
          [ -w "$st" ] && echo "$IDLE_DISABLE" > "$st" 2>/dev/null || true
        done
      '';
    };

    # Static USB RNDIS link (keeps 10.150.0.2 reachable across reboots)
    networking.useDHCP = lib.mkDefault false;
    networking.useNetworkd = lib.mkDefault usbCfg.enable;
    systemd.network = lib.mkIf usbCfg.enable {
      enable = true;
      networks."10-usb0" = {
        matchConfig.Name = "usb0 rndis0";
        address = [ usbCfg.address ];
        routes = lib.optionals (usbCfg.gateway != null) [
          {
            Gateway = usbCfg.gateway;
            Metric = 200;
          }
        ];
        networkConfig = {
          ConfigureWithoutCarrier = true;
          KeepConfiguration = "yes";
          DNS = usbCfg.dns;
        };
      };
    };

    # USB ACM serial console (/dev/ttyGS0)
    systemd.services."serial-getty@ttyGS0" = lib.mkIf serialCfg.enable (
      {
        wantedBy = [ "getty.target" ];
      }
      // lib.optionalAttrs serialCfg.autologinRoot {
        overrideStrategy = "asDropin";
        serviceConfig.ExecStart = lib.mkForce [
          ""
          "${pkgs.util-linux}/bin/agetty --autologin root --noclear 115200 %I $TERM"
        ];
      }
    );

    nixpkgs.hostPlatform = lib.mkDefault "aarch64-linux";
  };
}
