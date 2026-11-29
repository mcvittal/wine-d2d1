#!/usr/bin/env bash
# Recreate the Wine audio setup (patched d2d1/dcomp Wine, WineASIO, UADx, yabridge)
# on a fresh Ubuntu / Ubuntu Studio machine. See README.md in this folder.
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
REPO=$(dirname "$HERE")          # holds the *.patch files
ASSETS=${ASSETS:-$HERE/assets}   # files that cannot be downloaded (see 'collect')
CACHE=${CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/wine-audio-setup}

# Versions known to work. Override from the environment to try newer ones.
STAGING_VERSION=${STAGING_VERSION:-11.16}
D2D1_URL=https://github.com/giang17/wine.git
D2D1_COMMIT=${D2D1_COMMIT:-f27e95a1676588bde0b2499ee96b32ad6138333b}
WINEASIO_URL=https://github.com/wineasio/wineasio.git
WINEASIO_COMMIT=${WINEASIO_COMMIT:-b5e6681}

STAGING=${STAGING:-/opt/wine-staging}
D2D1=${D2D1:-/opt/wine-d2d1}

PATCHES=(soothe3-dual-target-subclass-loop
         flatline3-colormatrix-imagebrush
         flatline3-dxgi-scaling-none)

ALL_PREFIXES=(main dxfix ua rx)
DRY=0

say()  { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
run()  { if ((DRY)); then printf '  [dry-run]'; printf ' %q' "$@"; echo; else "$@"; fi; }

# write_file <path> <mode>   (content on stdin; an existing different file is backed up)
write_file() {
    local dest=$1 mode=$2 tmp
    tmp=$(mktemp); cat >"$tmp"
    if ((DRY)); then echo "  [dry-run] write $dest"; rm -f "$tmp"; return; fi
    mkdir -p "$(dirname "$dest")"
    if [[ -e $dest ]] && ! cmp -s "$tmp" "$dest"; then
        cp -a "$dest" "$dest.bak-$(date +%Y%m%d-%H%M%S)"
        note "backed up previous $dest"
    fi
    install -m "$mode" "$tmp" "$dest"; rm -f "$tmp"
    note "wrote $dest"
}

prefix_dir() {
    case $1 in
        main)  echo "$HOME/.wine" ;;
        dxfix) echo "$HOME/.wine-dxfix" ;;
        ua)    echo "$HOME/.wine-ua-connect" ;;
        rx)    echo "$HOME/.wine-rx12" ;;
        *)     die "unknown prefix '$1' (choose from: ${ALL_PREFIXES[*]})" ;;
    esac
}
prefix_wine() { case $1 in dxfix|ua) echo "$D2D1" ;; *) echo "$STAGING" ;; esac; }

# wine_in <name> <program> [args...]  -- run with the Wine that owns that prefix
wine_in() {
    local name=$1 w; shift
    w=$(prefix_wine "$name")
    run env WINEPREFIX="$(prefix_dir "$name")" WINE="$w/bin/wine" WINESERVER="$w/bin/wineserver" \
            PATH="$w/bin:$PATH" "$@"
}

require_ubuntu() {
    . /etc/os-release
    [[ ${ID:-} == ubuntu || ${ID_LIKE:-} == *ubuntu* ]] ||
        die "the system steps only support Ubuntu-based distros (found ${PRETTY_NAME:-unknown})"
    CODENAME=${UBUNTU_CODENAME:-$VERSION_CODENAME}
}

# ---------------------------------------------------------------- system steps
cmd_deps() {
    require_ubuntu
    say "Adding the WineHQ repository ($CODENAME) and installing packages (sudo)"
    run sudo install -d -m 755 /etc/apt/keyrings
    if ! grep -rqs dl.winehq.org /etc/apt/sources.list.d/; then
        run sudo curl -fsSL -o /etc/apt/keyrings/winehq-archive.key https://dl.winehq.org/wine-builds/winehq.key
        run sudo curl -fsSL -o "/etc/apt/sources.list.d/winehq-$CODENAME.sources" \
            "https://dl.winehq.org/wine-builds/ubuntu/dists/$CODENAME/winehq-$CODENAME.sources"
    fi
    run sudo dpkg --add-architecture i386
    run sudo apt-get update
    local v="$STAGING_VERSION~$CODENAME-1"
    local available; available=$(apt-cache madison winehq-staging 2>/dev/null || true)
    if grep -qF " $v " <<<"$available"; then
        run sudo apt-get install -y --install-recommends \
            "winehq-staging=$v" "wine-staging=$v" "wine-staging-dev=$v"
    else
        warn "wine-staging $v is not in the repository (yet, or any more); installing the current version"
        run sudo apt-get install -y --install-recommends winehq-staging wine-staging-dev
    fi
    run sudo apt-get install -y winetricks git curl unzip cabextract \
        build-essential gcc-mingw-w64 autoconf bison flex perl gettext pkg-config \
        libfreetype-dev libfontconfig-dev libpng-dev libjpeg-dev libgif-dev libgnutls28-dev \
        libasound2-dev libpulse-dev libxcomposite-dev libxcursor-dev libxrandr-dev libxi-dev \
        libxinerama-dev libxrender-dev libxfixes-dev libxdamage-dev libx11-dev libxext-dev \
        libvulkan-dev libgl-dev libegl-dev libdbus-1-dev unixodbc-dev \
        pipewire-jack
}

cmd_audio() {
    say "Realtime audio permissions and PipeWire JACK (sudo)"
    if ! id -nG | grep -qw audio; then run sudo usermod -aG audio "$USER"; note "log out and in to apply"; fi
    if ! grep -rqsE '^@audio.*rtprio' /etc/security/limits.d/ /etc/security/limits.conf; then
        printf '@audio - rtprio 95\n@audio - memlock unlimited\n' |
            run sudo tee /etc/security/limits.d/95-wine-audio.conf
    fi
    # WineASIO dlopens libjack.so.0; make that resolve to PipeWire's implementation.
    local libs jack
    libs=$(/sbin/ldconfig -p)
    jack=$(grep -m1 'libjack.so.0 .*x86-64' <<<"$libs" || true)
    if [[ $jack != *pipewire* ]]; then
        local dir=/usr/lib/x86_64-linux-gnu/pipewire-0.3/jack
        if [[ -d $dir ]]; then
            echo "$dir" | run sudo tee /etc/ld.so.conf.d/00-pipewire-jack.conf
            run sudo ldconfig
        else
            warn "PipeWire JACK library folder not found; WineASIO will use whatever libjack is installed"
        fi
    else
        note "libjack already resolves to PipeWire"
    fi
}

# Fetch exactly one commit into a directory owned by this script.
fetch_commit() {
    local url=$1 commit=$2 dir=$3
    if [[ ! -d $dir/.git ]]; then run git clone "$url" "$dir"; fi
    if ((!DRY)) && ! git -C "$dir" cat-file -e "$commit^{commit}" 2>/dev/null; then
        git -C "$dir" fetch origin "$commit"
    fi
    run git -C "$dir" checkout -qf "$commit"
    run git -C "$dir" clean -qfdx
}

cmd_wine() {
    if [[ -x $D2D1/bin/wine && ${REBUILD:-0} != 1 ]]; then
        say "$D2D1 already exists, not rebuilding (REBUILD=1 to force)"
        return
    fi
    say "Building patched Wine into $D2D1 (30-60 minutes, about 6 GB in $CACHE)"
    local src=$CACHE/wine-src bld=$CACHE/wine-build p
    for p in "${PATCHES[@]}"; do [[ -f $REPO/$p.patch ]] || die "missing $REPO/$p.patch"; done
    run mkdir -p "$CACHE"
    if [[ ! -d $src/.git ]]; then
        run git clone --depth 1 -b d2d1-dcomp-11.0 "$D2D1_URL" "$src"
    fi
    fetch_commit "$D2D1_URL" "$D2D1_COMMIT" "$src"
    # All three must apply: soothe3 hangs REAPER and Flatline 3 renders wrong without them.
    for p in "${PATCHES[@]}"; do
        note "patch: $p"
        run patch -d "$src" -Np1 -i "$REPO/$p.patch"
    done
    run rm -rf "$bld"; run mkdir -p "$bld"
    if ((DRY)); then echo "  [dry-run] configure, make, sudo make install"; return; fi
    (cd "$bld" && "$src/configure" --prefix="$D2D1" --enable-archs=i386,x86_64 && make -j"$(nproc)")
    sudo make -C "$bld" install
}

cmd_wineasio() {
    say "Building WineASIO for both Wine installs"
    local src=$CACHE/wineasio w lib
    run mkdir -p "$CACHE"
    fetch_commit "$WINEASIO_URL" "$WINEASIO_COMMIT" "$src"
    for w in "$STAGING" "$D2D1"; do
        if [[ ! -x $w/bin/winegcc ]] && ((!DRY)); then warn "$w has no winegcc, skipping"; continue; fi
        lib=$w/lib/wine
        run rm -rf "$src/build64"
        run make -C "$src" 64 PREFIX="$w" WINEBUILD="$w/bin/winebuild" WINECC="$w/bin/winegcc"
        run sudo install -m 755 "$src/build64/wineasio64.dll.so" "$lib/x86_64-unix/"
        run sudo install -m 644 "$src/build64/wineasio64.dll" "$lib/x86_64-windows/"
        # Wine looks the module up by its internal name, wineasio.dll. Without this
        # link registration fails with "cannot find builtin library".
        run sudo ln -sfn wineasio64.dll.so "$lib/x86_64-unix/wineasio.dll.so"
    done
}

# ---------------------------------------------------------------- prefixes
register_asio() {
    local name=$1 dll
    dll=$(prefix_wine "$name")/lib/wine/x86_64-windows/wineasio64.dll
    if [[ ! -f $dll ]] && ((!DRY)); then warn "WineASIO not installed for $name; run '$0 wineasio' then '$0 register $name'"; return; fi
    run cp "$dll" "$(prefix_dir "$name")/drive_c/windows/system32/"
    wine_in "$name" wine regsvr32 wineasio64.dll || warn "WineASIO registration failed in $name"
}

tricks() {
    local name=$1; shift
    wine_in "$name" winetricks -q "$@" || warn "winetricks $* failed in $name (re-run it by hand)"
}

reg_add() {  # <prefix> <key> <value> <data> [type]
    wine_in "$1" wine reg add "$2" /v "$3" /t "${5:-REG_SZ}" /d "$4" /f >/dev/null
}

setup_prefix() {
    local name=$1 dir w
    dir=$(prefix_dir "$name"); w=$(prefix_wine "$name")
    if [[ -e $dir && ${FORCE:-0} != 1 ]]; then
        say "$dir exists, leaving it alone (FORCE=1 to re-apply settings to it)"
        return
    fi
    [[ -x $w/bin/wine ]] || ((DRY)) || die "$w/bin/wine not found; run the deps / wine steps first"
    say "Creating $dir with $w"
    wine_in "$name" env WINEDLLOVERRIDES=winemenubuilder.exe=d wine wineboot -u
    wine_in "$name" wineserver -w

    case $name in
        main)
            tricks main corefonts tahoma
            tricks main d3dcompiler_47 vcrun6sp6 vcrun2022
            tricks main dxvk
            tricks main renderer=vulkan
            ;;
        dxfix)
            tricks dxfix corefonts
            tricks dxfix d3dcompiler_47 vcrun2022
            tricks dxfix renderer=gl
            reg_add dxfix 'HKCU\Software\Wine\DllOverrides' d2d1 builtin
            reg_add dxfix 'HKCU\Software\Wine\X11 Driver' UseXInput2 N
            reg_add dxfix 'HKCU\Software\Wine\Drivers' Graphics x11
            ;;
        ua)
            # Deliberately clean: no winetricks. UA's helper only needs a tar.exe.
            if [[ -f $ASSETS/tar.exe ]]; then
                run cp "$ASSETS/tar.exe" "$dir/drive_c/windows/system32/tar.exe"
            else
                warn "no $ASSETS/tar.exe: UA downloads will fail to extract until you add a Windows bsdtar.exe as system32\\tar.exe"
            fi
            ;;
        rx)
            local k='HKCU\Software\Wine\WineASIO'
            reg_add rx "$k" "Number of inputs" 16 REG_DWORD
            reg_add rx "$k" "Number of outputs" 16 REG_DWORD
            reg_add rx "$k" "Preferred buffersize" 1024 REG_DWORD
            reg_add rx "$k" "Fixed buffersize" 1 REG_DWORD
            reg_add rx "$k" "Connect to hardware" 1 REG_DWORD
            reg_add rx "$k" "Autostart server" 0 REG_DWORD
            ;;
    esac
    register_asio "$name"
    wine_in "$name" wineserver -w
}

cmd_prefixes() {
    local names=("$@") n
    ((${#names[@]})) || names=("${ALL_PREFIXES[@]}")
    for n in "${names[@]}"; do prefix_dir "$n" >/dev/null; done   # validate first
    if [[ -z ${DISPLAY:-}${WAYLAND_DISPLAY:-} ]]; then
        warn "no display: some installers (vcrun2022) fail headless. Run this from your desktop session."
    fi
    for n in "${names[@]}"; do setup_prefix "$n"; done
}

cmd_register() {
    local n; (($#)) || set -- "${ALL_PREFIXES[@]}"
    for n in "$@"; do
        [[ -d $(prefix_dir "$n") ]] || { note "no $(prefix_dir "$n"), skipping"; continue; }
        say "Registering WineASIO in $(prefix_dir "$n")"; register_asio "$n"
    done
}

# ---------------------------------------------------------------- integration
cmd_integrate() {
    say "Launchers, per-prefix Wine dispatcher and yabridge environment"
    local bin=$HOME/.local/bin cfg=$HOME/.config apps=$HOME/.local/share/applications

    write_file "$bin/wine-yabridge-dispatch" 755 <<EOF
#!/bin/sh
# Picks the Wine build per prefix. yabridge calls this through WINELOADER.
p="\${WINEPREFIX%/}"
case "\$p" in
    */.wine-dxfix) exec $D2D1/bin/wine "\$@" ;;
    */.wine-ua-connect)
        # UADx GUIs are WebView2 (Chromium). One line of flags, easy to A/B test.
        f="\$HOME/.config/ua-connect-wine/webview2-args"
        if [ -r "\$f" ]; then
            WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS="\$(head -n1 "\$f")"
            export WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS
        fi
        exec $D2D1/bin/wine "\$@" ;;
    *) exec $STAGING/bin/wine "\$@" ;;
esac
EOF

    # No --remote-debugging-port here on purpose: it opens a DevTools port.
    if [[ ! -e $cfg/ua-connect-wine/webview2-args ]]; then
        echo '--in-process-gpu --disable-gpu-sandbox --disable-features=CalculateNativeWinOcclusion --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling' |
            write_file "$cfg/ua-connect-wine/webview2-args" 644
    fi

    echo "WINELOADER=$bin/wine-yabridge-dispatch" |
        write_file "$cfg/environment.d/yabridge-wine.conf" 644

    write_file "$bin/ua-connect-wine" 755 <<EOF
#!/bin/sh
# UA Connect with valid stdio (Electron EBADF fix). dcomp is disabled for this app only.
mkdir -p "\$HOME/.cache"
export WINEPREFIX="\$HOME/.wine-ua-connect"
export WINEDLLOVERRIDES=dcomp=d
cd "\$WINEPREFIX/drive_c/Program Files/UA Connect" || exit 1
exec "\$HOME/.local/bin/wine-yabridge-dispatch" 'C:\\Program Files\\UA Connect\\UA Connect.exe' \\
    </dev/null >>"\$HOME/.cache/ua-connect-wine.log" 2>&1
EOF

    write_file "$apps/ua-connect-wine-ua-connect.desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=UA Connect (.wine-ua-connect)
Exec=$bin/ua-connect-wine
Categories=AudioVideo;
EOF

    local n sub
    for n in dxfix ua; do
        sub='Program Files'; [[ $n == ua ]] && sub='Program Files (x86)'
        write_file "$apps/ilok-$(basename "$(prefix_dir "$n")" | tr -d .).desktop" 644 <<EOF
[Desktop Entry]
Type=Application
Name=iLok License Manager ($(basename "$(prefix_dir "$n")"))
Exec=env "WINEPREFIX=$(prefix_dir "$n")" $bin/wine-yabridge-dispatch "C:\\\\\\\\$sub\\\\\\\\iLok License Manager\\\\\\\\iLok License Manager.exe"
Categories=AudioVideo;
EOF
    done
    note "Log out and back in so your DAW inherits WINELOADER."
}

cmd_yabridge() {
    say "Installing yabridge and registering plugin folders"
    local data=$HOME/.local/share/yabridge f t
    shopt -s nullglob
    local archives=("$ASSETS"/yabridge*.tar.gz "$ASSETS"/yabridge*.tar.gz.zip)
    shopt -u nullglob
    if ((${#archives[@]})); then
        t=$(mktemp -d)
        for f in "${archives[@]}"; do
            if [[ $f == *.zip ]]; then unzip -oq "$f" -d "$t"; else cp "$f" "$t/"; fi
        done
        for f in "$t"/*.tar.gz; do tar -xzf "$f" -C "$t"; done
        run mkdir -p "$data"
        [[ -d $t/yabridge ]] && run cp -a "$t/yabridge/." "$data/"
        [[ -f $t/yabridgectl/yabridgectl ]] && run install -m 755 "$t/yabridgectl/yabridgectl" "$data/"
        rm -rf "$t"
    elif [[ ! -x $data/yabridgectl ]]; then
        warn "no yabridge archive in $ASSETS and none installed."
        warn "Wine $STAGING_VERSION needs a recent development build: https://github.com/robbert-vdh/yabridge/actions"
        return
    fi
    run mkdir -p "$HOME/.local/bin"
    run ln -sfn "$data/yabridgectl" "$HOME/.local/bin/yabridgectl"

    local toml=$HOME/.vst3/yabridge/yabridge.toml
    if [[ -f $ASSETS/yabridge.toml && ! -e $toml ]]; then
        run mkdir -p "$(dirname "$toml")"; run cp "$ASSETS/yabridge.toml" "$toml"
    fi
    cmd_sync
}

cmd_sync() {
    local ctl=$HOME/.local/share/yabridge/yabridgectl n dir
    [[ -x $ctl ]] || ((DRY)) || { warn "yabridgectl not installed; run '$0 yabridge'"; return; }
    for n in "${ALL_PREFIXES[@]}"; do
        dir="$(prefix_dir "$n")/drive_c/Program Files/Common Files/VST3"
        if [[ -d $dir ]]; then run "$ctl" add "$dir"; fi
    done
    run env WINELOADER="$HOME/.local/bin/wine-yabridge-dispatch" "$ctl" sync
}

# ---------------------------------------------------------------- vendor installers
cmd_installer() {   # <prefix> <setup.exe|setup.msi>
    (($# == 2)) || die "usage: $0 installer <${ALL_PREFIXES[*]// /|}> <file.exe|file.msi>"
    local name=$1 file
    file=$(readlink -f "$2")
    [[ -f $file ]] || die "no such file: $2"
    [[ -d $(prefix_dir "$name") ]] || die "create the prefix first: $0 prefixes $name"
    # UA/PACE helpers in other prefixes hold the same local ports (e.g. 4793).
    if [[ $name == ua ]]; then
        note "Quit Wine apps in your other prefixes first: their UA/PACE helpers hold the same"
        note "local ports (e.g. 4793). Per prefix: WINEPREFIX=<dir> wineserver -k"
    fi
    if [[ $file == *.msi ]]; then wine_in "$name" wine msiexec /i "$file"
    else wine_in "$name" wine "$file"; fi
}

# ---------------------------------------------------------------- collect / check
cmd_collect() {
    say "Copying this machine's non-downloadable files into $ASSETS"
    run mkdir -p "$ASSETS"
    local f
    for f in "$HOME/.wine-ua-connect/drive_c/windows/system32/tar.exe" \
             "$HOME"/bin/yabridge*.tar.gz.zip \
             "$HOME/.vst3/yabridge/yabridge.toml"; do
        if [[ -f $f ]]; then run cp -a "$f" "$ASSETS/"; note "$f"; else warn "not found: $f"; fi
    done
    note "Keep $ASSETS with this repo when you move machines (it is git-ignored)."
}

cmd_check() {
    say "Checking the setup (read-only)"
    local bad=0 w n dir
    ok()   { printf '  ok    %s\n' "$*"; }
    fail() { printf '  FAIL  %s\n' "$*"; bad=1; }
    for w in "$STAGING" "$D2D1"; do
        if [[ -x $w/bin/wine ]]; then ok "$w: $("$w/bin/wine" --version)"; else fail "$w/bin/wine missing"; continue; fi
        if [[ -f $w/lib/wine/x86_64-unix/wineasio64.dll.so && -f $w/lib/wine/x86_64-windows/wineasio64.dll &&
              -e $w/lib/wine/x86_64-unix/wineasio.dll.so ]]
        then ok "WineASIO installed in $w"; else fail "WineASIO missing or incomplete in $w"; fi
    done
    for n in "${ALL_PREFIXES[@]}"; do
        dir=$(prefix_dir "$n")
        [[ -d $dir ]] || { fail "$dir not created"; continue; }
        if grep -qsF 'Software\\ASIO\\WineASIO]' "$dir/system.reg"
        then ok "$dir: WineASIO registered"; else fail "$dir: WineASIO not registered"; fi
    done
    if [[ -f $(prefix_dir ua)/drive_c/windows/system32/tar.exe ]]; then ok "UA tar.exe"; else fail "UA tar.exe missing"; fi
    if [[ -x $HOME/.local/bin/wine-yabridge-dispatch ]]; then ok "dispatcher"; else fail "dispatcher missing"; fi
    if [[ ${WINELOADER:-} == */wine-yabridge-dispatch ]]; then ok "WINELOADER set in this session"
    else fail "WINELOADER not set in this session (log out and in)"; fi
    if grep -qs -- '--remote-debugging-port' "$HOME/.config/ua-connect-wine/webview2-args"
    then fail "webview2-args still opens a DevTools debugging port"; else ok "no DevTools port in webview2-args"; fi
    if id -nG | grep -qw audio; then ok "user is in the audio group"; else fail "user not in audio group"; fi
    return $bad
}

usage() {
    cat <<EOF
usage: ${0##*/} [--dry-run] <command>

On the OLD machine:
  collect                 save tar.exe, yabridge archives and yabridge.toml to assets/

On the NEW machine:
  all                     deps, audio, wine, wineasio, prefixes, integrate, yabridge
  deps | audio            system packages / realtime + JACK setup (sudo)
  wine                    build the patched Wine into $D2D1 (sudo to install)
  wineasio                build and install WineASIO for both Wines (sudo)
  prefixes [name...]      create prefixes: ${ALL_PREFIXES[*]}
  register [name...]      (re)register WineASIO in existing prefixes
  integrate               dispatcher, launchers, WINELOADER
  yabridge | sync         install yabridge / re-sync plugins
  installer <name> <file> run a vendor installer inside a prefix
  check                   report what is and isn't in place

Environment: FORCE=1 (re-apply to existing prefixes), REBUILD=1 (rebuild Wine), ASSETS=dir
EOF
}

[[ ${1:-} == --dry-run ]] && { DRY=1; shift; }
cmd=${1:-help}; (($#)) && shift
((EUID != 0)) || die "run as your normal user; the script calls sudo itself"
case $cmd in
    all)       cmd_deps; cmd_audio; cmd_wine; cmd_wineasio; cmd_prefixes; cmd_integrate; cmd_yabridge
               say "Done. Log out and in, then install your vendor software (see README.md)." ;;
    deps|audio|wine|wineasio|integrate|yabridge|sync|collect|check) "cmd_$cmd" ;;
    prefixes|register|installer) "cmd_$cmd" "$@" ;;
    help|-h|--help) usage ;;
    *) usage; die "unknown command '$cmd'" ;;
esac
