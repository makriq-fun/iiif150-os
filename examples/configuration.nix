# Example NixOS server configuration for IIIF150 R2022.
# Copy this into your own private configuration repository and add your SSH public key!
{ config, lib, pkgs, ... }:

{
  system.stateVersion = "26.05";

  networking.hostName = lib.mkDefault "iiif150";
  time.timeZone = lib.mkDefault "UTC";
  i18n.defaultLocale = lib.mkDefault "en_US.UTF-8";

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    auto-optimise-store = true;
  };

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
  };

  # Allow DHCP on any future USB-Ethernet adapter (requires OTG/Host mode support)
  systemd.network.networks."20-wired-dhcp" = {
    matchConfig.Name = "en* eth*";
    networkConfig = {
      DHCP = "yes";
      IPv6AcceptRA = true;
    };
  };

  # Firewall: native nftables on Linux 7.1; only SSH is opened by default
  networking.nftables.enable = true;
  networking.firewall = {
    enable = true;
    checkReversePath = false;
    allowedTCPPorts = [ 22 ];
  };

  # Key-only SSH server
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };

  # IMPORTANT: Add your own SSH public key(s) in your private configuration!
  users.users.root.openssh.authorizedKeys.keys = lib.mkDefault [
    # "ssh-ed25519 AAAA... you@host"
  ];

  # 24/7 battery protection (MT6360 NVDC power-path at 3.90 V ceiling + 45 C cutoff)
  services.iiif150.batteryGuard.enable = true;

  # Serial console on USB ACM (/dev/ttyGS0), password/login required by default
  services.iiif150.serialConsole = {
    enable = true;
    autologinRoot = false;
  };

  # Native Docker on Linux 7.1 cgroup v2 + overlay2
  virtualisation.docker = {
    enable = lib.mkDefault true;
    enableOnBoot = lib.mkDefault true;
    storageDriver = lib.mkDefault "overlay2";
    daemon.settings = {
      "exec-opts" = [ "native.cgroupdriver=systemd" ];
      "log-driver" = "json-file";
      "log-opts" = {
        "max-size" = "10m";
        "max-file" = "3";
      };
    };
  };

  # Keep journald compact on flash storage
  services.journald.settings.Journal = {
    SystemMaxUse = "100M";
    RuntimeMaxUse = "32M";
  };

  environment.systemPackages = with pkgs; [
    vim
    htop
    tmux
    git
    curl
    jq
    iproute2
    ethtool
    usbutils
    lsof
    kmod
    util-linux
  ];
}
