# From-Scratch Installation Guide (IIIF150 R2022)

This guide walks through converting a stock **IIIF150 R2022** (MediaTek MT6785) to native **NixOS** on mainline-based **Linux 7.1.0**.

> **Warning:** Flashing device partitions can brick your device if critical stock partitions are lost. Complete Step 1 (full backup) before writing anything to flash.

---

## Prerequisites

- A Linux host PC with Nix (flakes enabled) and a reliable USB-C data cable.
- Battery charged above **~3.8 V** (~40%+). A standard 500 mA USB port is not enough to survive LK boot spikes on an empty battery.
- `mtkclient` (available via `nix shell nixpkgs#mtkclient` or `nix run .#flash-brom`).

---

## Step 1: Back Up Stock Partitions via MediaTek BROM

Power off the phone completely. Hold **Vol+ + Vol-** while plugging in USB to enter MediaTek BROM mode, and dump your stock partitions (keep these **offline and private** — never commit them to Git):

```bash
mkdir -p backup
# Dump preloader + critical boot/calibration partitions
mtk da seccfg unlock  # only if bootloader is still locked
mtk r boot,dtbo,vbmeta,vbmeta_system,vbmeta_vendor,lk,lk2,nvram,nvdata,proinfo,persist,seccfg \
  backup/boot.bin,backup/dtbo.bin,backup/vbmeta.bin,backup/vbmeta_system.bin,backup/vbmeta_vendor.bin,backup/lk.bin,backup/lk2.bin,backup/nvram.bin,backup/nvdata.bin,backup/proinfo.bin,backup/persist.bin,backup/seccfg.bin
```

Also obtain your device's `preloader_k85v1_64.bin` (dumped via `mtk r preloader` / stock firmware package) and verify checksums of all backups. Store a second copy on an independent drive.

---

## Step 2: Patch `vbmeta` Partitions (Disable Android Verified Boot)

MediaTek LK validates `boot` and `dtbo` against AVB unless verification flags are cleared in `vbmeta`, `vbmeta_system`, and `vbmeta_vendor`:

```bash
mkdir -p patched-vbmeta
nix run .#patch-vbmeta -- backup/vbmeta.bin        patched-vbmeta/vbmeta_disabled.img
nix run .#patch-vbmeta -- backup/vbmeta_system.bin patched-vbmeta/vbmeta_system_disabled.img
nix run .#patch-vbmeta -- backup/vbmeta_vendor.bin patched-vbmeta/vbmeta_vendor_disabled.img
```

This sets AVB header flags at offset `0x78` to `0x3` (`HASHTREE_DISABLED | VERIFICATION_DISABLED`).

---

## Step 3: Build Kernel, Modules, `boot.img`, and `empty.dtbo`

All boot artifacts build reproducibly in Nix (no stock `boot.img`, no `magiskboot`, no external BusyBox needed):

```bash
nix build .#boot-image -o result-boot
nix build .#kernel-modules -o result-modules
ls -lh result-boot/boot.img result-boot/empty.dtbo
```

*(Optional)* If you need unauthenticated rescue telnet over USB RNDIS during initial bring-up (when `/dev/ttyACM0` serial is inconvenient), build `.#boot-image-rescue-telnet` instead, and switch back to the hardened `.#boot-image` once SSH is working.

---

## Step 4: Flash `boot`, `dtbo`, and `vbmeta*` via BROM

Enter BROM mode (**Vol+ + Vol-** + plug USB) and flash:

```bash
nix run .#flash-brom -- full \
  result-boot/boot.img \
  result-boot/empty.dtbo \
  patched-vbmeta/vbmeta_disabled.img \
  patched-vbmeta/vbmeta_system_disabled.img \
  patched-vbmeta/vbmeta_vendor_disabled.img \
  backup/preloader_k85v1_64.bin
```

Unplug the USB cable for ~3 seconds, then hold **Power** for 3–5 seconds to boot.

---

## Step 5: Configure Host PC USB RNDIS Networking & NAT

Once Linux 7.1 boots into initramfs, the phone exposes a composite USB gadget:
- **RNDIS Ethernet** (`10.150.0.2/24`)
- **ACM Serial Console** (`/dev/ttyACM0` on the host)

### Option A: Declarative NixOS Host PC

Import `iiif150.nixosModules.host-usb-network` in your workstation's NixOS config:

```nix
{
  services.iiif150HostUsbNet = {
    enable = true;
    hostAddress = "10.150.0.1/24";
    externalInterface = "enp3s0"; # your PC's upstream interface
    enableNat = true;
  };
}
```

### Option B: NetworkManager / Non-NixOS Linux Host

```bash
./scripts/setup-host-usb-net.sh
```

Verify connectivity: `ping -c 2 10.150.0.2`.

---

## Step 6: Format `userdata` & Bootstrap NixOS

On the very first boot, `userdata` (`/dev/sdc44`) still contains Android data (or is unformatted), so initramfs drops into the rescue shell on `/dev/ttyACM0`:

```bash
# Connect to the phone's USB ACM serial console from the host PC
picocom -b 115200 /dev/ttyACM0
# (or: screen /dev/ttyACM0 115200)
```

Inside the initramfs rescue shell, wipe and format `userdata` as `ext4` (you can run `mke2fs`/`mkfs.ext4` from a static tool or mount an existing ext4 image):

1. Format `/dev/sdc44` as `ext4` (with `PARTNAME=userdata` preserved in GPT).
2. Mount `/dev/sdc44` on `/newroot` and create base directories:
   ```sh
   mkdir -p /newroot/nix/store /newroot/nix/var/nix/profiles /newroot/etc /newroot/lib/modules /newroot/boot
   touch /newroot/etc/NIXOS
   ```
3. Build your private NixOS system closure (`aarch64-linux`) from your private server flake:
   ```bash
   nix build .#nixosConfigurations.iiif150.config.system.build.toplevel -o result-system
   ```
4. Copy the Nix store closure (`nix-store -qR result-system`) and `./result-modules/lib/modules` (`chown -R 0:0`) onto `/newroot`, then create the system profile symlink:
   ```sh
   ln -sfn /nix/store/<toplevel-hash>-nixos-system-iiif150-... /newroot/nix/var/nix/profiles/system-1-link
   ln -sfn system-1-link /newroot/nix/var/nix/profiles/system
   sync
   reboot -f
   ```

On the next boot, initramfs mounts `/dev/sdc44`, finds `/nix/var/nix/profiles/system`, and executes `switch_root` into NixOS stage-2 (`systemd`, `sshd`, `docker`, `iiif150-battery-guard`).

---

## Step 7: Ongoing Declarative Updates

Once NixOS is running and reachable via SSH (`root@10.150.0.2`):

```bash
# Deploy NixOS configuration from your private server repository:
FLAKE_ATTR=".#nixosConfigurations.iiif150" ./scripts/deploy.sh root@10.150.0.2 switch

# Update Linux 7.1 kernel modules (owned by root:root):
nix build .#kernel-modules -o result-modules
nix run .#install-modules -- ./result-modules root@10.150.0.2
```

> **Note:** `nixos-rebuild` / `deploy.sh` updates NixOS userland, services, and profiles. Updating the Linux kernel binary or initramfs requires flashing the new `boot.img` (Step 4) and syncing matching `kernel-modules`.
