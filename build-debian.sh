#!/usr/bin/env bash
# Debian/Ubuntu equivalent of PKGBUILD: builds giang17's d2d1-dcomp-11.0 Wine
# into an isolated prefix (default /opt/wine-d2d1). Usage: ./build-debian.sh [--deps]
set -euo pipefail
PREFIX=${PREFIX:-/opt/wine-d2d1}
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/build-src/wine
BLD=$HERE/build-src/build

if [[ ${1:-} == --deps ]]; then
  sudo apt-get update
  sudo apt-get install -y git gcc-mingw-w64 autoconf bison flex perl gettext pkg-config \
    libfreetype-dev libfontconfig-dev libpng-dev libjpeg-dev libgif-dev libgnutls28-dev \
    libasound2-dev libpulse-dev libxcomposite-dev libxcursor-dev libxrandr-dev libxi-dev \
    libxinerama-dev libvulkan-dev libx11-dev libxext-dev
  exit 0
fi

mkdir -p "$HERE/build-src"
[[ -d $SRC ]] || git clone --depth 1 -b d2d1-dcomp-11.0 https://github.com/giang17/wine.git "$SRC"
mkdir -p "$BLD" && cd "$BLD"
"$SRC/configure" --prefix="$PREFIX" --enable-archs=i386,x86_64
make -j"$(nproc)"
echo "Built. Install with: sudo make -C $BLD install"
