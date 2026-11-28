# Maintainer: mklnln <mklnln@users.noreply.github.com>
# Unofficial package: Wine 11.0 with giang17's Direct2D / DirectComposition patch
# series (branch d2d1-dcomp-11.0), which makes JUCE8 / VSTGUI plugin GUIs
# (Pianoteq 9, Serum 2, Korg, etc.) render correctly under Wine.
# Installs isolated under /opt/wine-d2d1 so it does NOT replace system wine.
# Patch source: https://github.com/giang17/wine  (branch d2d1-dcomp-11.0)
# Inspired by patrickl's Fedora COPR wine-11.8-vstgui-juce8.

pkgname=wine-d2d1-dcomp-git
pkgver=11.0
pkgrel=3
pkgdesc="Wine with giang17 Direct2D/DComp patches for JUCE8/VSTGUI plugins (Pianoteq 9 etc.), installed to /opt/wine-d2d1"
arch=('x86_64')
url="https://github.com/giang17/wine"
license=('LGPL-2.1-or-later')
# Runtime + build deps mirror a functional Wine build (audio, fonts, vulkan for D2D path).
# new-WoW64 build (--enable-archs=i386,x86_64) means NO lib32-* deps are needed.
depends=('freetype2' 'fontconfig' 'libpng' 'libjpeg-turbo' 'giflib' 'gnutls'
         'alsa-lib' 'libpulse' 'libxcomposite' 'libxcursor' 'libxrandr'
         'libxi' 'libxinerama' 'vulkan-icd-loader')
makedepends=('git' 'mingw-w64-gcc' 'autoconf' 'bison' 'flex' 'perl' 'gettext'
             'vulkan-headers')
options=('!lto' 'staticlibs')
source=("git+https://github.com/giang17/wine.git#branch=d2d1-dcomp-11.0"
        "soothe3-dual-target-subclass-loop.patch"
        "flatline3-colormatrix-imagebrush.patch"
        "flatline3-dxgi-scaling-none.patch")
sha256sums=('SKIP'
            '60f597f4c448ab52e40a9b683300b31d438f8058878ec35feed5533c93514815'
            '6f5aee648f333e6cc58aa1e99b5edc0cd564124be4fe659835999a653726f2e0'
            '9aee3422e40cd976854c4c2fd24b121085022551dc294089d54f4c0dfed3e049')

pkgver() {
    cd "$srcdir/wine"
    printf '%s' "$(git describe --long 2>/dev/null | sed 's/^wine-//;s/\([^-]*-g\)/r\1/;s/-/./g')" \
        || printf '11.0.r0'
}

prepare() {
    cd "$srcdir/wine"
    # Plugins with two composition targets on one HWND plus their own subclass
    # (soothe3) made the dcomp/dxgi subclass procs recurse until the host's
    # main thread overflowed its stack, hanging the DAW.
    patch -Np1 -i "$srcdir/soothe3-dual-target-subclass-loop.patch"
    # Flatline 3 (JUCE 8) chains Composite -> Blend -> ColorMatrix effects and
    # paints with their output as an image brush; d2d1 drew none of it (missing
    # knobs, meters, black blobs). CPU evaluation of those effect chains.
    patch -Np1 -i "$srcdir/flatline3-colormatrix-imagebrush.patch"
    # SetMaximumFrameLatency returned E_NOTIMPL, so Flatline 3 dropped its
    # DXGI_SCALING_NONE flip swapchain for a stretching legacy one and its UI
    # shrank away from the mouse. Implement it and honour SCALING_NONE.
    patch -Np1 -i "$srcdir/flatline3-dxgi-scaling-none.patch"
}

build() {
    mkdir -p "$srcdir/build"
    cd "$srcdir/build"
    "$srcdir/wine/configure" \
        --prefix=/opt/wine-d2d1 \
        --enable-archs=i386,x86_64
    make
}

package() {
    cd "$srcdir/build"
    make DESTDIR="$pkgdir" install
}
