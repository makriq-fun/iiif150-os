{ pkgs
, lib ? pkgs.lib
, kernelSrcHash ? "sha256-MYP9NJLqPl627ohHopXDv0ybds+GbAfCHm52La1t6X8="
}:

let
  kernelRev = "811c3c80dac368d5722957149e44071716e6ac20";
  kernelTag = "7.1-r0";
  llvm = pkgs.llvmPackages_21;

  busyboxAarch64 =
    if pkgs.stdenv.hostPlatform.isAarch64
    then pkgs.pkgsStatic.busybox
    else pkgs.pkgsCross.aarch64-multiplatform.pkgsStatic.busybox;

  packBootimg = ./scripts/pack-bootimg.py;
  dtsFile = ./dts/mt6785-iiif150-r2022.dts;
  defconfigFile = ./config/iiif150-r2022_defconfig;
  initScript = ./initramfs/init;

  kernelSrc = pkgs.fetchzip {
    name = "linux-mt6785-${kernelTag}";
    url = "https://gitlab.nura.eco/mt6785-mainline/linux/-/archive/${kernelRev}/linux-${kernelRev}.tar.gz";
    hash = kernelSrcHash;
  };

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

  # Valid empty DTBO image so MediaTek LK does not apply Android 4.14 overlays onto Linux 7.1 DTB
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

  # Full Linux 7.1.0 kernel (Image + modules + DTB) compiled with Clang 21 (ARCH=arm64 LLVM=1)
  kernel = pkgs.stdenvNoCC.mkDerivation {
    pname = "linux-iiif150-r2022";
    version = "7.1.0-${kernelTag}";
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
      cp ${dtsFile} arch/arm64/boot/dts/mediatek/mt6785-iiif150-r2022.dts
      if ! grep -q "mt6785-iiif150-r2022.dtb" arch/arm64/boot/dts/mediatek/Makefile; then
        echo 'dtb-$(CONFIG_ARCH_MEDIATEK) += mt6785-iiif150-r2022.dtb' >> arch/arm64/boot/dts/mediatek/Makefile
      fi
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
      cp ${deviceTree}/mt6785-iiif150-r2022.dtb "$out/"
      cp ${deviceTree}/mt6785-iiif150-r2022.dtimg "$out/"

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
      description = "Mainline-based Linux 7.1 kernel for IIIF150 R2022 (MediaTek MT6785)";
      license = licenses.gpl2Only;
      platforms = [ "x86_64-linux" "aarch64-linux" ];
    };
  };

  # Standalone kernel modules output (lightweight closure for deploying to /lib/modules)
  kernelModules = pkgs.runCommand "linux-iiif150-r2022-modules" {} ''
    mkdir -p "$out/lib"
    cp -a ${kernel}/lib/modules "$out/lib/modules"
  '';

  # Complete Android v2 boot.img + empty.dtbo ready to flash via BROM
  mkBootImage = { rd ? initramfs, nameSuffix ? "" }:
    pkgs.runCommand "iiif150-r2022-boot-image${nameSuffix}" {
      nativeBuildInputs = [ pkgs.python3 ];
    } ''
      mkdir -p "$out"
      python3 ${packBootimg} bootimg \
        --kernel ${kernel}/Image.gz \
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
