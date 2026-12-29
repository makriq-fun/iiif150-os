# Recovery & Rollback Guide (IIIF150 R2022)

Because MediaTek BootROM (`Vol+ + Vol- + USB`) is immutable in SoC silicon, you can always recover `boot`, `dtbo`, and `vbmeta*` even if a kernel or configuration update fails to boot.

---

## 1. Roll Back a Bad NixOS Generation

### If SSH is still reachable

After a temporary `deploy test`, reboot to return to the saved profile, or reactivate it immediately with `ssh root@10.150.0.2 /nix/var/nix/profiles/system/bin/switch-to-configuration test`.

For a persistent rollback, list the available generations first. Choose a known-good number and replace `2` below. The initramfs follows the system profile on every boot, so switch that profile before activating it.

```bash
ssh root@10.150.0.2 'nix-env -p /nix/var/nix/profiles/system --list-generations'
ssh root@10.150.0.2 '
  set -e
  profile=/nix/var/nix/profiles/system
  nix-env -p "$profile" --switch-generation 2
  "$profile/bin/switch-to-configuration" switch
'
```

### If SSH is broken, via Initramfs Rescue Shell

1. Boot into rescue shell (either automatically if `/nix/var/nix/profiles/system` is missing, or by touching `/boot/FORCE_RESCUE` on `userdata` before rebooting).
2. Connect over the USB ACM serial console from the host PC:
   ```bash
   picocom -b 115200 /dev/ttyACM0
   ```
3. Point `/newroot/nix/var/nix/profiles/system` back to a known-good generation. Replace `2` with an existing generation number from the listing:
   ```sh
   ls -la /newroot/nix/var/nix/profiles/
   ln -sfn system-2-link /newroot/nix/var/nix/profiles/system
   rm -f /newroot/boot/FORCE_RESCUE /newroot/boot/FORCE_RESCUE_TELNET
   sync
   reboot -f
   ```

### Opt-in Rescue Telnet

For security, unauthenticated `telnetd` in initramfs is **disabled by default**. If you cannot use `/dev/ttyACM0`, you can opt in explicitly by either:
- Creating `/boot/FORCE_RESCUE_TELNET` on `userdata` before rebooting, **or**
- Flashing `.#boot-image-rescue-telnet` via BROM.

Remember to remove `/boot/FORCE_RESCUE_TELNET` (and re-flash the standard hardened `.#boot-image`) after recovery.

---

> **Important:** Rolling back a NixOS generation only restores userspace and `/etc`. It does **not** roll back the kernel in the Android `boot` partition. Keep the previous kernel's `/lib/modules/<old-kver>` directory (preserved automatically by `scripts/install-modules.sh`) and a verified live dump of the previous `boot` partition so you can restore the exact matching kernel + modules + NixOS generation together.

## 2. Re-Flash Known-Good `boot.img` + `empty.dtbo` via BROM

If a new kernel fails to boot or hangs in Little Kernel:

1. Ensure the battery is above **3.8 V**.
2. Hold **Vol+ + Vol-** and plug in the USB cable (or hold **Power** for ~12s to force power-off first, then enter BROM).
3. Flash your verified known-good images:
   ```bash
   nix run .#flash-brom -- boot \
     /path/to/verified/boot.img \
     /path/to/verified/empty.dtbo \
     /path/to/preloader_k85v1_64.bin
   ```
4. Unplug USB for 3 seconds, then hold **Power** for 3–5 seconds.

To re-flash `vbmeta*` as well, use `flash-brom -- full ...`.

---

## 3. Inspecting Boot & Kernel Crash Logs

- **Initramfs log** (copied to rootfs on every boot):
  ```bash
  ssh root@10.150.0.2 cat /var/log/initramfs.log
  ```
- **Kernel panic / `ramoops` `pstore` logs** (preserved across warm reboots):
  ```bash
  ssh root@10.150.0.2 ls -la /var/log/pstore-prev/
  ```
- **Battery guard telemetry & transitions**:
  ```bash
  ssh root@10.150.0.2 cat /run/battery-guard.status
  ssh root@10.150.0.2 journalctl -t battery-guard -n 30 --no-pager
  ```

---

## 4. Recovering Files or Root Subvolume from Btrfs Snapshots

When `userdata` uses Btrfs subvolumes (`@`, `@home`, `@nix`, `@var-log`, `@docker`, `@swap`, `@snapshots`) with read-only snapshots under `/.snapshots` (mounted from `@snapshots` and top-level `subvolid=5` at `/btrfs`):

- **Restore individual files** while running normally:
  ```bash
  ls -la /.snapshots/
  cp -a /.snapshots/root.<timestamp>/etc/some-file /etc/some-file
  ```
- **Roll back `@` (root subvolume)** from a RAM recovery shell (or mounted top-level `/btrfs`):
  ```sh
  mount -t btrfs -o subvolid=5 /dev/disk/by-partlabel/userdata /mnt
  mv /mnt/@ /mnt/@.broken
  btrfs subvolume snapshot /mnt/@snapshots/root.<timestamp> /mnt/@
  sync && reboot -f
  ```
  Because `/nix`, `/var/log`, `/var/lib/docker`, and `/swap` live on separate subvolumes, rolling back `@` preserves your Nix store generations, logs, and Docker state.

---

## 5. Restoring Stock Android Partitions

To revert the modified boot/AVB partitions back to stock Android (using your private offline backup):

```bash
mtk w boot,dtbo,vbmeta,vbmeta_system,vbmeta_vendor \
  backup/boot.bin,backup/dtbo.bin,backup/vbmeta.bin,backup/vbmeta_system.bin,backup/vbmeta_vendor.bin \
  --preloader backup/preloader_k85v1_64.bin
```

Note that `userdata` (`/dev/sdc44`) was reformatted to `ext4` for NixOS; stock Android recovery will prompt to factory-reset/reformat `userdata` on first boot.
