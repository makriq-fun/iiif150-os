{ pkgs ? import <nixpkgs> {} }:
let
  llvm = pkgs.llvmPackages_21;
in
pkgs.mkShell {
  name = "iiif150-r2022-linux-7.1";
  buildInputs = with pkgs; [
    llvm.clang-unwrapped
    llvm.lld
    llvm.llvm
    gnumake
    bc
    bison
    flex
    perl
    python3
    openssl
    openssl.dev
    elfutils
    elfutils.dev
    pahole
    ncurses
    zlib
    zlib.dev
    pkg-config
    cpio
    gzip
    xz
    zstd
    kmod
    dtc
    rsync
    which
    findutils
    diffutils
    patch
    file
    gcc
  ];
  shellHook = ''
    export CC_BIN="${llvm.clang-unwrapped}/bin/clang"
    export HOSTCFLAGS="-I${pkgs.openssl.dev}/include -I${pkgs.zlib.dev}/include -Wno-error"
    export HOSTLDFLAGS="-L${pkgs.openssl.out}/lib -L${pkgs.zlib.out}/lib"
  '';
}
