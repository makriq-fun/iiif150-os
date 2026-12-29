# IIIF150 R2022 — NixOS + Mainline-Based Linux 7.1 Hardware Port

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Turn an **IIIF150 R2022** smartphone (**MediaTek MT6785V/CD** Helio G95, 8-core Cortex-A76/A55, 8 GiB RAM, 256 GiB UFS 2.1 — e.g. with a broken display) into a declarative **NixOS** headless ARM64 Linux server running a mainline-based **Linux 7.1.0** kernel.

> This repository is the **public hardware port** (kernel, Device Tree, initramfs, pure-Nix `boot.img` builder, and reusable NixOS modules). Keep your personal SSH keys, hostnames, services, and secrets in a **separate private flake** that imports this repository as an input.

---

## Hardware & Feature Status

| Component | Status | Notes |
|---|---|---|
| **Kernel** | Working | Mainline-based `Linux 7.1.0` (`aarch64`) from [`mt6785-mainline/linux`](https://gitlab.nura.eco/mt6785-mainline/linux) (`7.1-r0`, rev `811c3c80`) + custom [`mt6785-iiif150-r2022.dts`](kernel/dts/mt6785-iiif150-r2022.dts) |
| **OS** | Working | Native **NixOS** (`aarch64-linux`) with `cgroup v2`, `eBPF`, `io_uring`, `overlayfs`, `nftables` |
| **CPU** | Working | 8/8 cores (6x Cortex-A55 + 2x Cortex-A76) + `cpufreq` (`schedutil`) |
| **Memory** | Working | 7.3 GiB RAM + `zram` (`lz4`) + 4 GiB swapfile |
| **Storage** | Working | 256 GiB UFS 2.1 (`/dev/disk/by-partlabel/userdata`, ~229 GiB ext4 root) |
| **USB Networking & Console** | Working | USB Composite Gadget (`mtu3`, forced `dr_mode = "peripheral"`): **RNDIS** (`10.150.0.2/24`) + **ACM Serial** (`/dev/ttyGS0` / `/dev/ttyACM0`) |
| **KVM & Docker** | Working | `/dev/kvm` initialized; native Docker (`overlay2` + systemd `cgroup v2`) |
| **PMIC & Battery Guard** | Working | `MT6359` + `MT6360` ADC/Charger. [Battery guard](nixos/battery-guard.nix) sets and verifies a 3.90 V CV ceiling and requests a pause at 45 °C charger IC junction temperature (`temp_jc`). Missing critical samples block resume and appear as errors in `/run/battery-guard.status`. |
| **Display & Backlight** | Disabled | Intentionally powered off from early boot via `gpio-hog` in DTS (headless / broken-screen use) |
| **Crash Logs (`pstore`)** | Working | `ramoops` at `0x4d010000` (via `CONFIG_CMDLINE`), preserved across reboots in `/var/log/pstore-prev/` |
| **USB Host / OTG Hub** | Not ready | DTS currently forces `dr_mode = "peripheral"`. Host/OTG role switching and VBUS/PD hub support are not yet implemented or verified |
| **Built-in Wi-Fi & Bluetooth** | Working | MediaTek MT6785 CONNSYS (`wmt_drv` + `wlan_gen4m` + `btmtk_wmt` from `mt6785-mainline` / `eyesblue/begonia-linux`); 2.4 & 5 GHz Wi-Fi (WPA2/WPA3) via NetworkManager + Bluetooth 5.2 (BR/EDR & BLE) via BlueZ. [`connectivity.nix`](nixos/connectivity.nix) extracts stock firmware on-device from `super/vendor` (`ro,noload`) and loads per-device RF NVRAM & factory BD_ADDR from `nvdata` (zero proprietary blobs in repo) |
| **Cellular Modem** | Not supported | MediaTek cellular modem (`md1img` / CCCI) is not enabled |
| **Battery Cell NTC Temp** | Factory estimate | [MT6359 battery temperature](docs/BATTERY.md) uses the stock NTC curve and measured VBIF. Telemetry only, pending independent verification. |

---

## Boot Architecture & Modified Partitions

Stock MediaTek BootROM, Preloader, and Little Kernel (`lk`) are retained. Android is completely replaced as the OS:

```text
BootROM -> Preloader -> Little Kernel (lk)
                           ├── vbmeta / vbmeta_system / vbmeta_vendor (AVB disabled: flags=0x3)
                           ├── dtbo (valid empty.dtbo — disables stock 4.14 Android overlays)
                           └── boot (Android v2 boot.img: Linux 7.1.0 + DTB + BusyBox initramfs)
                                  ├── Brings up USB RNDIS (10.150.0.2) + ACM (/dev/ttyGS0)
                                  ├── Mounts UFS `userdata` (/dev/sdc44)
                                  └── switch_root -> /nix/var/nix/profiles/system/init (NixOS)
```

Out of 45 stock UFS partitions (`/dev/sdc`), **6 partitions** are modified:

| Partition | Device | Size | Contents |
|---|---|---|---|
| `vbmeta` | `/dev/sdc6` | 8 MiB | Stock `vbmeta` patched with AVB `flags = 0x3` (verification + hashtree disabled) |
| `vbmeta_system` | `/dev/sdc7` | 8 MiB | Stock `vbmeta_system` patched with AVB `flags = 0x3` |
| `vbmeta_vendor` | `/dev/sdc8` | 8 MiB | Stock `vbmeta_vendor` patched with AVB `flags = 0x3` |
| `boot` | `/dev/sdc36` | 32 MiB | Pure-Nix Android v2 `boot.img` (Linux 7.1 + initramfs + `dt_table` DTB) |
| `dtbo` | `/dev/sdc39` | 8 MiB | Valid `empty.dtbo` (prevents LK from applying stock 4.14 overlays) |
| `userdata` | `/dev/sdc44` | ~229 GiB | NixOS root filesystem (`ext4`) |

> **Never commit stock partition backups** (`nvram`, `nvdata`, `proinfo`, `persist`, `seccfg`, `lk.bin`, `preloader`) to Git — they contain unique device IMEIs, MAC addresses, serial numbers, and proprietary vendor binaries.

---

## MediaTek MT6785 Little Kernel (`lk`) Quirks

Stock Little Kernel enforces two strict checks before jumping to the kernel; violating either hangs LK in `while (1)`:

1. **`reserved_memory_conflict_check`**: `/reserved-memory` **must** exist in the DTB, and must **not** declare fixed `reg` regions overlapping `mblock_reserve` (e.g., `ramoops@4d010000` or `consys@ab000000` inside `mblock-20-md_mem_usage`). Dynamic `alloc-ranges` + `size` regions (such as `consys-reserve-memory` and `wifi-reserve-memory`) are safe; pass `ramoops.*` parameters via `CONFIG_CMDLINE`.
2. **`ufdt_apply_overlay`**: The DTB **must** be compiled with `dtc -@` (to include `/__symbols__`), wrapped in an Android `dt_table_header`, and paired with a valid `empty.dtbo` flashed to the `dtbo` partition.
3. **Boot current / battery level**: A standard 500 mA PC USB port cannot cover LK boot current spikes on a deeply discharged battery (causing a `MT65xx Preloader` boot loop). Keep the battery charged above ~3.8 V before flashing.

---

## Flake Outputs (Pure Nix Build)

Everything — kernel, modules, Device Tree, `empty.dtbo`, static `aarch64` BusyBox initramfs, and Android v2 `boot.img` — builds reproducibly via Nix with **zero proprietary blobs** and no `magiskboot` or stock `boot.img` required:

```bash
# Build complete boot.img + empty.dtbo (cross-compiles Linux 7.1 with Clang 21 on x86_64 or natively on aarch64)
nix build .#boot-image

# Build individual components
nix build .#kernel          # Image, Image.gz, config, DTB, dtimg, lib/modules
nix build .#kernel-modules  # Standalone /lib/modules/<kver> tree (root:root)
nix build .#device-tree     # mt6785-iiif150-r2022.dtb + .dtimg
nix build .#empty-dtbo      # empty.dtbo
nix build .#initramfs       # Hardened initramfs (rescue telnetd OFF by default)

# Optional: initramfs/boot.img with opt-in rescue telnetd enabled
nix build .#boot-image-rescue-telnet

# Helper apps
nix run .#patch-vbmeta -- backup/vbmeta.bin vbmeta_disabled.img
nix run .#flash-brom -- boot result/boot.img result/empty.dtbo /path/to/preloader.bin
nix run .#install-modules -- ./result root@10.150.0.2
```

---

## Using This Port from a Private Server Repository

Create a separate **private** Git repository for your personal server configuration:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    iiif150 = {
      url = "github:makriq-fun/iiif150-r2022-nixos";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, iiif150 }: {
    nixosConfigurations.iiif150 = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        iiif150.nixosModules.default
        ./hosts/iiif150/configuration.nix
      ];
    };
  };
}
```

See [`nixos/example-configuration.nix`](nixos/example-configuration.nix) for a clean starting template, and [`nixos/host-usb-network.nix`](nixos/host-usb-network.nix) to declaratively configure USB RNDIS + NAT on a NixOS host PC.

---

## Security Defaults

- **No SSH keys bundled**: [`nixos/example-configuration.nix`](nixos/example-configuration.nix) leaves `authorizedKeys` empty; configure your own key in your private repo.
- **Rescue `telnetd` disabled by default**: In [`kernel/initramfs/init`](kernel/initramfs/init), rescue mode only attaches to the local USB ACM serial console (`/dev/ttyGS0`). Unauthenticated `telnetd` is strictly opt-in (either build `.#boot-image-rescue-telnet` or create `/boot/FORCE_RESCUE_TELNET`).
- **No passwordless serial autologin by default**: `services.iiif150.serialConsole.autologinRoot` defaults to `false`.
- **Minimal firewall surface**: Only TCP port `22` (SSH) is opened by default (`usb0` is not blindly trusted).

---

## Documentation

- **[From-Scratch Installation Guide](docs/INSTALL.md)** — BROM backup, `vbmeta` patching, flashing, `userdata` formatting, NixOS bootstrap, and host USB NAT setup.
- **[Recovery & Rollback Guide](docs/RECOVERY.md)** — NixOS generation rollback, `FORCE_RESCUE` shell, BROM recovery, and crash log inspection.

---

## License

This repository is licensed under the [MIT License](LICENSE). `kernel/dts/mt6785-iiif150-r2022.dts` is dual-licensed `(GPL-2.0 OR MIT)`, and compiled Linux kernels are licensed under `GPL-2.0`.
