{ config, lib, pkgs, ... }:

let
  cfg = config.services.iiif150.connectivity;
  hwCfg = config.hardware.iiif150;
  moduleDir =
    if hwCfg.kernelModulesPackage != null
    then "${hwCfg.kernelModulesPackage}/lib/modules"
    else "/lib/modules";

  firmwareFiles = [
    "BT_FW.cfg"
    "WIFI_RAM_CODE_soc1_0_2a_1.bin"
    "WMT_SOC.cfg"
    "soc1_0_patch_mcu_2a_1_hdr.bin"
    "soc1_0_ram_bt_2a_1_hdr.bin"
    "soc1_0_ram_mcu_2a_1_hdr.bin"
    "soc1_0_ram_wifi_2a_1_hdr.bin"
  ];

  # Parse Android LP metadata ("0PLA") in /dev/disk/by-partlabel/super to find
  # the exact byte offset and length of the `vendor` logical partition.
  findVendorExtent = pkgs.writeScript "iiif150-find-vendor-extent" ''
    #!${pkgs.python3}/bin/python3
    import struct
    import sys

    dev = sys.argv[1]
    with open(dev, "rb") as f:
        f.seek(12288)
        buf = f.read(65536)

    if buf[:4] != b"0PLA":
        sys.stderr.write("iiif150-firmware: super does not contain Android LP metadata (0PLA)\n")
        sys.exit(1)

    hdr_size = struct.unpack_from("<I", buf, 8)[0]
    p_off, p_cnt, p_ent, e_off, e_cnt, e_ent = struct.unpack_from("<6I", buf, 80)

    for i in range(p_cnt):
        name, attrs, first_ext, num_ext, grp = struct.unpack_from("<36s4I", buf, hdr_size + p_off + i * p_ent)
        pname = name.split(b"\x00", 1)[0].decode("ascii", "ignore")
        if pname in ("vendor", "vendor_a") and num_ext > 0:
            num_sectors, target_type, target_data, target_src = struct.unpack_from(
                "<QIQI", buf, hdr_size + e_off + first_ext * e_ent
            )
            if target_type == 0:
                print(f"{target_data * 512} {num_sectors * 512}")
                sys.exit(0)

    sys.stderr.write("iiif150-firmware: vendor logical partition not found in super\n")
    sys.exit(1)
  '';

  firmwareSetupScript = pkgs.writeShellScript "iiif150-firmware-setup" ''
    set -euo pipefail

    FW_CACHE=${lib.escapeShellArg cfg.firmwareDir}
    FW_FILES=(${lib.concatMapStringsSep " " lib.escapeShellArg firmwareFiles})
    mkdir -p "$FW_CACHE" /lib/firmware

    missing=0
    for f in "''${FW_FILES[@]}"; do
      if [ ! -s "$FW_CACHE/$f" ]; then
        missing=1
        break
      fi
    done

    if [ "$missing" -eq 1 ] && [ "${if cfg.autoExtractVendorFirmware then "1" else "0"}" = "1" ]; then
      SUPER=/dev/disk/by-partlabel/super
      if [ -b "$SUPER" ]; then
        if read -r offset size < <(${findVendorExtent} "$SUPER"); then
          lo="$(${pkgs.util-linux}/bin/losetup -r -o "$offset" --sizelimit "$size" -f --show "$SUPER")"
          mnt="$(${pkgs.coreutils}/bin/mktemp -d)"
          cleanup() {
            ${pkgs.util-linux}/bin/umount "$mnt" 2>/dev/null || true
            ${pkgs.coreutils}/bin/rmdir "$mnt" 2>/dev/null || true
            ${pkgs.util-linux}/bin/losetup -d "$lo" 2>/dev/null || true
          }
          trap cleanup EXIT
          ${pkgs.util-linux}/bin/mount -t ext4 -o ro,noload,nodev,nosuid,noexec "$lo" "$mnt"
          for f in "''${FW_FILES[@]}"; do
            if [ -f "$mnt/firmware/$f" ]; then
              ${pkgs.coreutils}/bin/install -m 0644 -o root -g root "$mnt/firmware/$f" "$FW_CACHE/$f"
            else
              echo "iiif150-firmware: warning: $f missing in vendor/firmware" >&2
            fi
          done
          cleanup
          trap - EXIT
        fi
      else
        echo "iiif150-firmware: $SUPER not present, skipping vendor firmware extraction" >&2
      fi
    fi

    for f in "''${FW_FILES[@]}"; do
      if [ -f "$FW_CACHE/$f" ]; then
        ${pkgs.coreutils}/bin/ln -sfn "$FW_CACHE/$f" "/lib/firmware/$f"
      fi
    done

    # Link signed CRDA regulatory database so cfg80211 unlocks 5 GHz channels properly
    for f in regulatory.db regulatory.db.p7s; do
      if [ -f "${pkgs.wireless-regdb}/lib/firmware/$f" ]; then
        ${pkgs.coreutils}/bin/ln -sfn "${pkgs.wireless-regdb}/lib/firmware/$f" "/lib/firmware/$f"
      fi
    done
  '';

  wifiControlScript = pkgs.writeShellScript "iiif150-wifi-ctl" ''
    set -euo pipefail
    export MODULE_DIR=${lib.escapeShellArg moduleDir}

    set_wifi_power() {
      # Never create a regular file if the driver removes the node during startup.
      printf '%s' "$1" | ${pkgs.coreutils}/bin/dd of=/dev/wmtWifi conv=nocreat,notrunc status=none
    }

    send_nvram() {
      local part=/dev/disk/by-partlabel/nvdata
      [ -b "$part" ] || return 0
      local mnt
      mnt="$(${pkgs.coreutils}/bin/mktemp -d)"
      if ${pkgs.util-linux}/bin/mount -t ext4 -o ro,noload,nodev,nosuid,noexec "$part" "$mnt"; then
        local rec="$mnt/APCFG/APRDEB/WIFI"
        local size=0
        if [ -f "$rec" ]; then
          size="$(${pkgs.coreutils}/bin/stat -c %s "$rec" 2>/dev/null || echo 0)"
        fi
        if [ "$size" -gt 2 ]; then
          local buf
          buf="$(${pkgs.coreutils}/bin/mktemp)"
          {
            printf 'WR-BUF:NVRAM'
            ${pkgs.coreutils}/bin/head -c $((size - 2)) "$rec"
          } > "$buf"
          ${pkgs.coreutils}/bin/dd if="$buf" of=/dev/wmtWifi conv=nocreat,notrunc bs="$(${pkgs.coreutils}/bin/stat -c %s "$buf")" count=1 2>/dev/null \
            || echo "iiif150-wifi: NVRAM record not accepted, falling back to firmware defaults" >&2
          ${pkgs.coreutils}/bin/rm -f "$buf"
        fi
        ${pkgs.util-linux}/bin/umount "$mnt" || true
      fi
      ${pkgs.coreutils}/bin/rmdir "$mnt" || true
    }

    case "''${1:-}" in
      start)
        if ! ${pkgs.kmod}/bin/modprobe -nq wlan_gen4m; then
          echo "iiif150-wifi: wlan_gen4m module not available for kernel $(${pkgs.coreutils}/bin/uname -r), skipping" >&2
          exit 0
        fi
        ${pkgs.kmod}/bin/modprobe wlan_gen4m
        for _ in $(${pkgs.coreutils}/bin/seq 1 50); do
          [ -c /dev/wmtWifi ] && break
          ${pkgs.coreutils}/bin/sleep 0.1
        done
        if [ ! -c /dev/wmtWifi ]; then
          echo "iiif150-wifi: timed out waiting for character device /dev/wmtWifi" >&2
          exit 1
        fi
        send_nvram || true
        set_wifi_power 1
        ;;
      stop)
        # Never rmmod wlan_gen4m (known kernel oops on unload); power down via WMT instead.
        if [ -c /dev/wmtWifi ]; then
          set_wifi_power 0 || true
        fi
        ;;
      *)
        echo "Usage: $0 {start|stop}" >&2
        exit 2
        ;;
    esac
  '';

  bluetoothSetupScript = pkgs.writeShellScript "iiif150-bluetooth-setup" ''
    set -euo pipefail
    export MODULE_DIR=${lib.escapeShellArg moduleDir}

    if ! ${pkgs.kmod}/bin/modprobe -nq btmtk_wmt; then
      echo "iiif150-bluetooth: btmtk_wmt module not available for kernel $(${pkgs.coreutils}/bin/uname -r), skipping" >&2
      exit 0
    fi

    ${pkgs.kmod}/bin/modprobe btmtk_wmt

    for _ in $(${pkgs.coreutils}/bin/seq 1 50); do
      [ -d /sys/class/bluetooth/hci0 ] && break
      ${pkgs.coreutils}/bin/sleep 0.1
    done

    # Apply factory Bluetooth public address from nvdata (read-only, noload) if available
    part=/dev/disk/by-partlabel/nvdata
    if [ -d /sys/class/bluetooth/hci0 ] && [ -b "$part" ]; then
      mnt="$(${pkgs.coreutils}/bin/mktemp -d)"
      if ${pkgs.util-linux}/bin/mount -t ext4 -o ro,noload,nodev,nosuid,noexec "$part" "$mnt"; then
        rec="$mnt/APCFG/APRDEB/BT_Addr"
        if [ -f "$rec" ]; then
          addr="$(${pkgs.python3}/bin/python3 -c '
import sys
b = open(sys.argv[1], "rb").read(6)
if len(b) == 6 and any(x != 0 for x in b) and any(x != 0xff for x in b):
    print(":".join(f"{x:02X}" for x in b))
' "$rec" 2>/dev/null || true)"
          if [ -n "$addr" ]; then
            ${pkgs.bluez}/bin/btmgmt --index 0 public-addr "$addr" 2>/dev/null || true
          fi
        fi
        ${pkgs.util-linux}/bin/umount "$mnt" || true
      fi
      ${pkgs.coreutils}/bin/rmdir "$mnt" || true
    fi
  '';
in
{
  options.services.iiif150.connectivity = {
    enable = lib.mkEnableOption "MediaTek MT6785 CONNSYS internal Wi-Fi and Bluetooth support";

    firmwareDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/iiif150-firmware";
      description = "Persistent directory caching factory CONNSYS firmware extracted from the phone's vendor partition.";
    };

    autoExtractVendorFirmware = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Automatically extract the 7 stock MediaTek CONNSYS firmware files from
        `/dev/disk/by-partlabel/super` (mounted read-only with `noload`) into
        `firmwareDir` when missing.
      '';
    };

    wifi = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable internal MT6785 Wi-Fi (wlan_gen4m + WMT/NVRAM bring-up).";
      };

      useNetworkManager = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Enable NetworkManager to manage `wlan0` while leaving USB RNDIS (`usb0`/`rndis0`),
          Docker bridges, and gen4m auxiliary interfaces (`p2p0`/`ap0`) unmanaged.
        '';
      };

      powerSave = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable 802.11 Wi-Fi power saving on `wlan0`. Disabled by default for low-latency
          24/7 server operation (power save adds ~40-110 ms ping latency).
        '';
      };
    };

    bluetooth = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable internal MT6785 Bluetooth (btmtk_wmt + BlueZ + factory BD_ADDR from nvdata).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Extract/link factory CONNSYS firmware + signed wireless-regdb into /lib/firmware
    systemd.services.iiif150-firmware-setup = {
      description = "Prepare IIIF150 R2022 CONNSYS & regulatory firmware in /lib/firmware";
      wantedBy = [ "multi-user.target" ];
      before = [
        "iiif150-wifi.service"
        "iiif150-bluetooth.service"
        "NetworkManager.service"
        "bluetooth.service"
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${firmwareSetupScript}";
      };
    };

    # Internal Wi-Fi bring-up (loads wlan_gen4m -> feeds NVRAM -> writes 1 to /dev/wmtWifi)
    systemd.services.iiif150-wifi = lib.mkIf cfg.wifi.enable {
      description = "MediaTek MT6785 internal Wi-Fi (WMT/gen4m)";
      wantedBy = [ "multi-user.target" ];
      after = [ "iiif150-firmware-setup.service" "iiif150-kernel-modules.service" ];
      wants = [ "iiif150-firmware-setup.service" ];
      before = [ "wpa_supplicant.service" "NetworkManager.service" "network.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${wifiControlScript} start";
        ExecStop = "${wifiControlScript} stop";
      };
    };

    # Internal Bluetooth bring-up (loads btmtk_wmt -> applies factory BD_ADDR from nvdata)
    systemd.services.iiif150-bluetooth = lib.mkIf cfg.bluetooth.enable {
      description = "MediaTek MT6785 internal Bluetooth (btmtk_wmt)";
      wantedBy = [ "multi-user.target" ];
      after = [ "iiif150-firmware-setup.service" "iiif150-kernel-modules.service" ]
        ++ lib.optional cfg.wifi.enable "iiif150-wifi.service";
      wants = [ "iiif150-firmware-setup.service" ];
      before = [ "bluetooth.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${bluetoothSetupScript}";
      };
    };

    # NetworkManager for wlan0 (keeps USB RNDIS, Docker, and gen4m p2p0/ap0 untouched)
    networking.networkmanager = lib.mkIf (cfg.wifi.enable && cfg.wifi.useNetworkManager) {
      enable = lib.mkDefault true;
      wifi.powersave = lib.mkDefault cfg.wifi.powerSave;
      # Explicit [device-*] rules are required for NM 1.50+ to ignore gen4m's p2p0/ap0
      # and to keep systemd-networkd in full control of usb0/rndis0.
      settings."device-iiif150-unmanaged" = {
        match-device = "interface-name:usb0;interface-name:rndis0;interface-name:p2p0;interface-name:ap0;interface-name:docker0;interface-name:veth*";
        managed = false;
      };
    };

    # BlueZ stack
    hardware.bluetooth = lib.mkIf cfg.bluetooth.enable {
      enable = lib.mkDefault true;
      powerOnBoot = lib.mkDefault true;
      settings = {
        General = {
          Experimental = true;
        };
      };
    };

    environment.systemPackages =
      lib.optionals cfg.wifi.enable [ pkgs.iw ]
      ++ lib.optionals cfg.bluetooth.enable [ pkgs.bluez ];
  };
}
