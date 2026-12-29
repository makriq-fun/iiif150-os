# Optional NixOS module for the Linux HOST PC connected to the IIIF150 R2022
# over USB RNDIS. Declaratively assigns a static IP on the phone's USB gadget
# link and enables IPv4 NAT masquerading so the phone has internet access.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.iiif150HostUsbNet;
in
{
  options.services.iiif150HostUsbNet = {
    enable = lib.mkEnableOption "declarative USB RNDIS networking & NAT for an attached IIIF150 R2022";

    interfaceName = lib.mkOption {
      type = lib.types.str;
      default = "iiif150usb0";
      description = "Stable network interface name assigned via udev to the IIIF150 R2022 USB gadget.";
    };

    usbSerial = lib.mkOption {
      type = lib.types.str;
      default = "IIIF150-R2022-01";
      description = "USB gadget serial string advertised by initramfs (used for deterministic udev naming).";
    };

    hostAddress = lib.mkOption {
      type = lib.types.str;
      default = "10.150.0.1/24";
      description = "Host-side IPv4 address/CIDR on the USB RNDIS link.";
    };

    subnet = lib.mkOption {
      type = lib.types.str;
      default = "10.150.0.0/24";
      description = "Internal USB RNDIS subnet to masquerade.";
    };

    externalInterface = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "enp3s0";
      description = ''
        Host upstream network interface for NAT masquerading.
        Leave null to masquerade out of any default-route interface.
      '';
    };

    enableNat = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable IPv4 forwarding and NAT masquerading for the phone subnet.";
    };

    useNetworkManager = lib.mkOption {
      type = lib.types.bool;
      default = config.networking.networkmanager.enable;
      description = ''
        When true, installs a declarative NetworkManager connection profile.
        When false, configures the link via systemd-networkd.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # Give the IIIF150 R2022 USB RNDIS gadget a deterministic interface name regardless of USB port
    services.udev.extraRules = ''
      SUBSYSTEM=="net", ACTION=="add", ATTRS{idVendor}=="1d6b", ATTRS{idProduct}=="0104", ATTRS{serial}=="${cfg.usbSerial}", NAME="${cfg.interfaceName}"
    '';

    # Option A: NetworkManager keyfile profile
    environment.etc."NetworkManager/system-connections/iiif150-usb.nmconnection" = lib.mkIf cfg.useNetworkManager {
      mode = "0600";
      text = ''
        [connection]
        id=iiif150-usb
        type=ethernet
        interface-name=${cfg.interfaceName}
        autoconnect=true

        [ipv4]
        method=manual
        address1=${cfg.hostAddress}
        never-default=true

        [ipv6]
        method=ignore
      '';
    };

    # Option B: systemd-networkd
    systemd.network.networks."50-iiif150-usb" = lib.mkIf (!cfg.useNetworkManager) {
      matchConfig.Name = cfg.interfaceName;
      address = [ cfg.hostAddress ];
      networkConfig = {
        ConfigureWithoutCarrier = false;
        IPv6AcceptRA = false;
      };
    };

    # NAT + forwarding for phone internet access over USB
    boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkIf cfg.enableNat (lib.mkDefault 1);

    networking.nat = lib.mkIf cfg.enableNat {
      enable = lib.mkDefault true;
      internalInterfaces = [ cfg.interfaceName ];
      internalIPs = [ cfg.subnet ];
      externalInterface = lib.mkIf (cfg.externalInterface != null) (lib.mkDefault cfg.externalInterface);
    };
  };
}
