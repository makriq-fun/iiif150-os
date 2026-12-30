{ pkgs
, lib ? pkgs.lib
, kernelSrcHash ? "sha256-PaOMbrCgbtyWvAKViAB3oV+plBIYjxWYP2hta52Zkj4="
}:

let
  kernelVersion = "7.3.11";
  kernelRev = "a5fbce99472a6b68ddc7502a33580e4e445e4052";
  kernelTag = "7.3.11-r2";
  connRev = "3a1ea7694219eb2fd513f0e630f2a882eab5c86f";
  begoniaRev = "58a4067127653d0c714ca81d208d0dd79f7c05ab";
  llvm = pkgs.llvmPackages_21;

  busyboxAarch64 =
    if pkgs.stdenv.hostPlatform.isAarch64
    then pkgs.pkgsStatic.busybox
    else pkgs.pkgsCross.aarch64-multiplatform.pkgsStatic.busybox;

  packBootimg = ./tools/pack-bootimg.py;
  dtsFile = ./dts/mt6785-iiif150-r2022.dts;
  defconfigFile = ./config/iiif150-r2022_defconfig;
  initScript = ./initramfs/init;

  # Linux 7.3.11 LTS (official v7.3.11 base 5e357b17c0c2 + MT6785 support)
  kernelSrc = pkgs.fetchFromGitHub {
    owner = "masterxq";
    repo = "linux";
    rev = kernelRev;
    hash = kernelSrcHash;
  };

  # MT6785 CONNSYS WMT/BTIF/gen4m vendor forward-port (mt6785-mainline MR !2)
  mt6785ConnSrc = pkgs.fetchzip {
    name = "mt6785-conn-${builtins.substring 0 8 connRev}";
    url = "https://gitlab.postmarketos.org/minorum/linux/-/archive/${connRev}/linux-${connRev}.tar.gz?path=drivers/misc/mediatek";
    extension = "tar.gz";
    hash = "sha256-splXkbGNFP9e7WbjvvAoVP/KPIFd7XNZBqc+DzXhTE4=";
  };

  # Community MT6785 connectivity fixes + btmtk_wmt Bluetooth HCI driver (eyesblue/begonia-linux)
  begoniaSrc = pkgs.fetchFromGitHub {
    owner = "eyesblue";
    repo = "begonia-linux";
    rev = begoniaRev;
    hash = "sha256-3mFKbFjsvEV4wbjkygn7zXju53N4A3NupRbe/TIc1z8=";
  };

  begoniaPatchDir = "${begoniaSrc}/packages/device/testing/linux-postmarketos-mediatek-mt6785";

  begoniaConnPatches = map (name: "${begoniaPatchDir}/${name}") [
    "0120-begonia-wifi-add-void-prototypes-for-clang.patch"
    "0121-begonia-wifi-adapt-the-WMT-gen4m-forward-port-to-Lin.patch"
    "0122-begonia-wifi-build-gen4m-with-a-single-station-inter.patch"
    "0129-begonia-bt-Bluetooth-HCI-driver-over-the-vendor-WMT-.patch"
    "0130-begonia-wifi-fix-WMT-teardown-and-init-failure-unwin.patch"
    "0131-begonia-wifi-keep-the-CONN-power-domain-on-across-sy.patch"
    "0135-begonia-wifi-set-the-WMT-STP-transport-at-module-ini.patch"
    "0136-begonia-wifi-switch-the-CONN-power-domain-through-ru.patch"
    "0138-begonia-wifi-abort-a-pending-station-scan-when-Wi-Fi.patch"
    "0143-begonia-wifi-gen4m-check-broadcast-PN-per-key-index.patch"
    "0144-begonia-connectivity-stop-BTIF-and-gen4m-ISR-log-spa.patch"
    "0147-begonia-connectivity-do-not-use-trace_printk.patch"
    "0148-begonia-connectivity-log-WMT-STP-info-messages-at-in.patch"
    "0149-begonia-connectivity-do-not-report-unset-WMT-config-.patch"
    "0150-begonia-connectivity-quiet-the-optional-consys-pin-m.patch"
    "0151-begonia-connectivity-accept-an-explicit-WMT-power-on.patch"
    "0152-begonia-connectivity-do-not-log-normal-WMT-steps-as-.patch"
    "0172-begonia-connectivity-adapt-the-vendor-WMT-BTIF-gen4m.patch"
    "0190-mmc-mtk-sd-do-not-warn-about-command-timeouts-while-.patch"
    "0191-begonia-bt-report-the-controller-as-able-to-wake-the.patch"
    "0200-begonia-wlan-gen4m-do-not-send-wireless-events-for-u.patch"
    "0205-iio-adc-mt6360-fix-the-junction-temperature-scale-an.patch"
    "0206-begonia-connectivity-WMT-thermal-zone-errors-and-log.patch"
    "0219-begonia-wifi-gen4m-build-on-Linux-7.4.patch"
    "0223-connectivity-wmt-skip-the-UTC-time-sync-when-the-con.patch"
    "0251-misc-mediatek-connectivity-do-not-report-normal-stat.patch"
    "0253-misc-mediatek-connectivity-pass-the-Wi-Fi-NVRAM-to-g.patch"
    "0254-wifi-gen4m-accept-SAE-connect-requests-from-upstream.patch"
    "0255-wifi-gen4m-implement-update_mgmt_frame_registrations.patch"
    "0256-wifi-gen4m-do-not-reuse-a-stale-PMKID-after-external.patch"
    "0257-wifi-gen4m-fix-two-kCFI-function-type-mismatches.patch"
    "0258-wifi-gen4m-register-only-p2p0-at-probe-so-wlan0-can-.patch"
    "0259-wifi-gen4m-accept-PSK-SHA256-clients-in-AP-mode.patch"
    "0260-wifi-gen4m-hand-SAE-authentication-to-hostapd-in-tra.patch"
    "0261-wifi-gen4m-advertise-hostapd-s-RSN-element-in-AP-mod.patch"
    "0262-wifi-gen4m-advertise-hostapd-s-RSNXE-in-AP-mode.patch"
    "0263-wifi-gen4m-use-cfg80211-s-world-rules-as-the-default.patch"
    "0264-wifi-gen4m-schedule-NAPI-so-that-GRO-packets-are-not.patch"
    "0265-wifi-gen4m-remove-the-group-keys-from-the-firmware-w.patch"
    "0266-misc-mediatek-connectivity-turn-Wi-Fi-on-again-after.patch"
    "0267-wifi-gen4m-do-not-reconnect-by-itself-after-a-chip-r.patch"
    "0268-Bluetooth-btmtk_wmt-reset-the-HCI-device-once-the-ch.patch"
    "0269-wifi-gen4m-stop-an-AP-on-wlan0-when-Wi-Fi-goes-away.patch"
    "0270-wifi-gen4m-keep-wlan0-s-address-and-queues-when-Wi-F.patch"
    "0274-misc-mediatek-connectivity-wmt-initialize-the-temper.patch"
    "0276-misc-mediatek-connectivity-bt-send-a-packet-again-wh.patch"
  ];

  # Standalone Device Tree build (fast, ~2s) compiled with `dtc -@` (/__symbols__
  # is required by MediaTek LK ufdt_apply_overlay) and wrapped in dt_table_header.
  deviceTree = pkgs.runCommand "iiif150-r2022-dtb" {
    nativeBuildInputs = [
      pkgs.gcc
      pkgs.dtc
      pkgs.python3
    ];
  } ''
    mkdir -p "$out"
    cp ${dtsFile} ./mt6785-iiif150-r2022.dts
    cpp -nostdinc \
      -I${kernelSrc}/include \
      -I${kernelSrc}/arch/arm64/boot/dts \
      -I${kernelSrc}/arch/arm64/boot/dts/mediatek \
      -I${kernelSrc}/scripts/dtc/include-prefixes \
      -undef -D__DTS__ -x assembler-with-cpp \
      ./mt6785-iiif150-r2022.dts \
      ./mt6785-iiif150-r2022.dts.tmp

    dtc -@ -I dts -O dtb \
      -o "$out/mt6785-iiif150-r2022.dtb" \
      ./mt6785-iiif150-r2022.dts.tmp

    python3 ${packBootimg} dtimg \
      --dtb "$out/mt6785-iiif150-r2022.dtb" \
      --output "$out/mt6785-iiif150-r2022.dtimg"
  '';

  # Valid empty DTBO image so MediaTek LK does not apply Android 4.14 overlays onto Linux 7.3 DTB
  emptyDtbo = pkgs.runCommand "iiif150-r2022-empty-dtbo" {
    nativeBuildInputs = [
      pkgs.dtc
      pkgs.python3
    ];
  } ''
    mkdir -p "$out"
    python3 ${packBootimg} empty-dtbo \
      --dtc ${pkgs.dtc}/bin/dtc \
      --output "$out/empty.dtbo"
  '';

  # Pure Nix aarch64 BusyBox initramfs (USB RNDIS+ACM bringup -> switch_root into NixOS stage-2)
  mkInitramfs = { enableRescueTelnet ? false }:
    let
      telnetFlag = if enableRescueTelnet then "1" else "0";
      suffix = if enableRescueTelnet then "-rescue-telnet" else "";
    in
    pkgs.runCommand "iiif150-r2022-initramfs${suffix}" {
      nativeBuildInputs = [
        pkgs.cpio
        pkgs.gzip
        pkgs.findutils
      ];
    } ''
      mkdir -p "$out"
      rd="$TMPDIR/initramfs-root"
      mkdir -p "$rd"/{bin,sbin,dev,proc,sys,run,tmp,newroot}

      cp ${busyboxAarch64}/bin/busybox "$rd/bin/busybox"
      chmod 0755 "$rd/bin/busybox"

      for app in sh ash mount umount mkdir rmdir mknod mdev ip ifconfig route ping sleep usleep \
                 cut ls cat cp mv rm grep sed awk seq ln echo chmod chown dd df sync reboot poweroff \
                 setsid getty telnetd head tail tr wc sort stat test readlink basename dirname \
                 switch_root sha256sum dmesg uname date ps kill pkill top free stty touch id lsmod blkid; do
        ln -sf /bin/busybox "$rd/bin/$app"
      done

      for app in mdev ip switch_root reboot poweroff halt init modprobe insmod; do
        ln -sf /bin/busybox "$rd/sbin/$app"
      done

      sed 's/^ENABLE_RESCUE_TELNET=.*/ENABLE_RESCUE_TELNET="${telnetFlag}"/' ${initScript} > "$rd/init"
      chmod 0755 "$rd/init"

      (
        cd "$rd"
        find . | LC_ALL=C sort | cpio -H newc -o --reproducible > "$out/ramdisk.cpio"
      )
      gzip -n -9 -c "$out/ramdisk.cpio" > "$out/ramdisk.cpio.gz"
    '';

  initramfs = mkInitramfs { enableRescueTelnet = false; };
  initramfsRescueTelnet = mkInitramfs { enableRescueTelnet = true; };

  # Full Linux 7.3.11 LTS kernel (Image + modules) compiled with Clang 21 (ARCH=arm64 LLVM=1).
  # Decoupled from dtsFile/deviceTree so Device Tree edits repack boot.img in seconds without
  # triggering a full kernel rebuild.
  kernelBuild = pkgs.stdenvNoCC.mkDerivation {
    pname = "linux-iiif150-r2022-image";
    version = kernelTag;
    src = kernelSrc;

    nativeBuildInputs = [
      llvm.clang-unwrapped
      llvm.lld
      llvm.llvm
      pkgs.gcc
      pkgs.gnumake
      pkgs.bc
      pkgs.bison
      pkgs.flex
      pkgs.perl
      pkgs.python3
      pkgs.openssl
      pkgs.openssl.dev
      pkgs.elfutils
      pkgs.elfutils.dev
      pkgs.pahole
      pkgs.zlib
      pkgs.zlib.dev
      pkgs.pkg-config
      pkgs.kmod
      pkgs.dtc
      pkgs.gzip
      pkgs.xz
      pkgs.zstd
      pkgs.rsync
      pkgs.findutils
      pkgs.which
    ];

    dontConfigure = true;
    dontFixup = true;

    postPatch = ''
      # Import MT6785 CONNSYS WMT/BTIF/gen4m drivers and apply connectivity patch series
      cp -r ${mt6785ConnSrc}/drivers/misc/mediatek drivers/misc/
      chmod -R u+w drivers/misc/mediatek

      patch -p1 < ${./patches/0001-misc-hook-up-mtk-wmt-fwport.patch}
      patch -p1 < ${./patches/0002-pmdomain-mt6785-conn-keep-default-off.patch}
      patch -p1 < ${./patches/0003-regulator-mt6360-disable-sdcard-det.patch}
      for p in ${lib.concatMapStringsSep " " lib.escapeShellArg begoniaConnPatches}; do
        patch -p1 < "$p"
      done

      patchShebangs scripts/ tools/
    '';

    buildPhase = ''
      runHook preBuild

      export HOME="$TMPDIR"
      export KBUILD_BUILD_TIMESTAMP="Thu Jan  1 00:00:00 UTC 1970"
      export KBUILD_BUILD_USER="nix"
      export KBUILD_BUILD_HOST="iiif150"
      export LD_LIBRARY_PATH="${lib.makeLibraryPath [ pkgs.elfutils pkgs.openssl pkgs.zlib ]}"
      export HOSTCFLAGS="-I${pkgs.openssl.dev}/include -I${pkgs.zlib.dev}/include -I${pkgs.elfutils.dev}/include -Wno-error"
      export HOSTLDFLAGS="-L${pkgs.openssl.out}/lib -L${pkgs.zlib.out}/lib -L${pkgs.elfutils.out}/lib -Wl,-rpath,${lib.makeLibraryPath [ pkgs.elfutils pkgs.openssl pkgs.zlib ]}"

      mkdir -p build
      cp ${defconfigFile} build/.config
      chmod 0644 build/.config

      MAKE_ARGS=(
        O="$PWD/build"
        ARCH=arm64
        LLVM=1
        CC="${llvm.clang-unwrapped}/bin/clang"
        LD="${llvm.lld}/bin/ld.lld"
        AR="${llvm.llvm}/bin/llvm-ar"
        NM="${llvm.llvm}/bin/llvm-nm"
        OBJCOPY="${llvm.llvm}/bin/llvm-objcopy"
        OBJDUMP="${llvm.llvm}/bin/llvm-objdump"
        STRIP="${llvm.llvm}/bin/llvm-strip"
        READELF="${llvm.llvm}/bin/llvm-readelf"
        HOSTCC="${pkgs.gcc}/bin/gcc"
        HOSTCXX="${pkgs.gcc}/bin/g++"
        KCFLAGS="-Wno-unused-command-line-argument"
      )

      make "''${MAKE_ARGS[@]}" olddefconfig
      make "''${MAKE_ARGS[@]}" -j"$NIX_BUILD_CORES" Image modules

      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      mkdir -p "$out"
      cp build/arch/arm64/boot/Image "$out/Image"
      gzip -n -9 -c "$out/Image" > "$out/Image.gz"
      cp build/.config "$out/config"
      cp build/include/config/kernel.release "$out/kernel.release"

      make O="$PWD/build" ARCH=arm64 LLVM=1 \
        STRIP="${llvm.llvm}/bin/llvm-strip" \
        INSTALL_MOD_PATH="$out" \
        INSTALL_MOD_STRIP=1 \
        DEPMOD="${pkgs.kmod}/bin/depmod" \
        modules_install

      # Remove build/source symlinks pointing into temporary build directory
      find "$out/lib/modules" -maxdepth 2 \( -name build -o -name source \) -delete

      runHook postInstall
    '';

    meta = with lib; {
      description = "Mainline-based Linux ${kernelVersion} LTS kernel for IIIF150 R2022 (MediaTek MT6785)";
      license = licenses.gpl2Only;
      platforms = [ "x86_64-linux" "aarch64-linux" ];
    };
  };

  # Combined kernel + Device Tree output (preserves all expected paths while keeping DTS fast to iterate)
  kernel = pkgs.runCommand "linux-iiif150-r2022-${kernelTag}" {
    passthru = {
      inherit kernelBuild;
      src = kernelSrc;
    };
    meta = kernelBuild.meta;
  } ''
    mkdir -p "$out"
    ln -s ${kernelBuild}/Image "$out/Image"
    ln -s ${kernelBuild}/Image.gz "$out/Image.gz"
    ln -s ${kernelBuild}/config "$out/config"
    ln -s ${kernelBuild}/kernel.release "$out/kernel.release"
    ln -s ${kernelBuild}/lib "$out/lib"
    ln -s ${deviceTree}/mt6785-iiif150-r2022.dtb "$out/mt6785-iiif150-r2022.dtb"
    ln -s ${deviceTree}/mt6785-iiif150-r2022.dtimg "$out/mt6785-iiif150-r2022.dtimg"
  '';

  # Standalone kernel modules output (lightweight closure for deploying to /lib/modules).
  # Verified on Linux 7.3.11 + Clang 21 + pahole 1.32: split module .BTF validates cleanly
  # (no "BPF: Invalid name / -22" errors on nf_defrag_ipv4, libchacha, etc.) and allows
  # netfilter/other modules to register BPF kfuncs alongside full vmlinux BTF.
  kernelModules = pkgs.runCommand "linux-iiif150-r2022-modules" {} ''
    mkdir -p "$out/lib"
    cp -a ${kernelBuild}/lib/modules "$out/lib/modules"
  '';

  # Complete Android v2 boot.img + empty.dtbo ready to flash via BROM
  mkBootImage = { rd ? initramfs, nameSuffix ? "" }:
    pkgs.runCommand "iiif150-r2022-boot-image${nameSuffix}" {
      nativeBuildInputs = [ pkgs.python3 ];
    } ''
      mkdir -p "$out"
      python3 ${packBootimg} bootimg \
        --kernel ${kernelBuild}/Image.gz \
        --ramdisk ${rd}/ramdisk.cpio.gz \
        --dtb ${deviceTree}/mt6785-iiif150-r2022.dtimg \
        --output "$out/boot.img"
      cp ${emptyDtbo}/empty.dtbo "$out/empty.dtbo"
    '';

  bootImage = mkBootImage {};
  bootImageRescueTelnet = mkBootImage {
    rd = initramfsRescueTelnet;
    nameSuffix = "-rescue-telnet";
  };
in
{
  inherit
    kernelSrc
    deviceTree
    emptyDtbo
    initramfs
    initramfsRescueTelnet
    kernel
    kernelModules
    bootImage
    bootImageRescueTelnet
    mkInitramfs
    mkBootImage;
}
