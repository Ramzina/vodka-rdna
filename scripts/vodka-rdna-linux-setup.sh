#!/usr/bin/env bash
# vodka-rndata (VGLALALA fork of VODKA) on Linux via Wine — setup for v1.4.1-pre.4
#
# Run from anywhere:
#   bash vodka-rdna-linux-setup.sh /path/to/Vodka-Rnda-win64 [--with-sdl]
#
# What it does (all files hash-verified):
#   1. Installs GE-Proton (bundles Wine + vkd3d-proton + DXVK; upstream VODKA's tested Linux runtime)
#   2. Installs the verified Microsoft SDK d3dcompiler_47.dll beside vodka.exe
#   3. Downloads VODKA's replacement shaders (shader-replace/) from skuza-oss/vodka
#   4. Downloads AMD FidelityFX (FSR upscaler + frame generation) into fsr/
#   5. Downloads Intel XeSS SDK 3.0.2 (libxess/libxell, used by FSR frame generation) into xess/
#   6. Optionally downloads SDL3 for controller support (--with-sdl)
#   7. Generates play-linux.sh in the release folder
#
# No PowerShell, no WebView2 launcher: we use the same CLI path play.ps1 uses.
set -euo pipefail

BIN=""
WITH_SDL=0
for arg in "$@"; do
    case $arg in
        --with-sdl) WITH_SDL=1 ;;
        -h|--help) grep '^#' "$0" | sed 's/^#\{0,1} //'; exit 0 ;;
        *) BIN=$arg ;;
    esac
done
BIN=${BIN:-$PWD}
[[ -d $BIN ]] || { echo "Folder not found: $BIN" >&2; exit 1; }
if [[ ! -f $BIN/vodka.exe ]]; then
    echo "vodka.exe not found in $BIN — is this the extracted vodka-rndata release folder?" >&2
    ls -la -- "$BIN" >&2 || true
    exit 1
fi
BIN=$(cd -- "$BIN" && pwd)

ROOT="${VODKA_ROOT:-$HOME/.vodka-rndata}"
COMPATDATA="${VODKA_COMPATDATA:-$ROOT/compatdata}"   # Proton compat data; its prefix lives at $COMPATDATA/pfx
PREFIX="$COMPATDATA/pfx"                              # shared by GE-Proton and the RUNTIME=wine fallback
DATA="${VODKA_DATA:-$ROOT/data}"
CACHE="${VODKA_CACHE:-$ROOT/cache}"
SYS32="$PREFIX/drive_c/windows/system32"

# Pinned runtime — no env override: the tarball is verified against GEP_SHA512 below.
GEP_TAG="GE-Proton11-19"    # a release of GloriousEggroll/proton-ge-custom (Wine + vkd3d-proton + DXVK)
GEP_SHA512=b50f3727df97500a25964e17325383498a9aab774851197cb08f78b3c4dd91a05b40b299b33816eb5dfbadabe8bb8ac988a1cd9890c9aef3c5c2eee596e71dc5
SDL3_TAG=release-3.4.20   # SDL3          (controller, optional)
FSR_BASE='https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/raw/7539ae8b6568ad29ed78a753404351daf3b5cca7/Kits/FidelityFX'

# --- helpers ---------------------------------------------------------------
die() { echo "ERROR: $*" >&2; exit 1; }
need() { # command package — the same package name on Arch, Debian and Fedora
    command -v "$1" >/dev/null 2>&1 || die "Missing '$1' — install it (Arch/CachyOS: sudo pacman -S $2; Debian/Ubuntu: sudo apt install $2; Fedora: sudo dnf install $2)"
}
# sha_is FILE PIN — returns 0 when FILE's SHA-256 equals PIN (case-insensitive), 1 otherwise.
# It never exits on its own; callers decide whether a mismatch is fatal or means re-download.
sha_is() {
    [[ $(sha256sum -- "$1" 2>/dev/null | cut -d' ' -f1) == "${2,,}" ]]
}
# sha_ok FILE PIN — like sha_is, but exits on mismatch (for files this script just produced).
sha_ok() { sha_is "$1" "$2" || die "SHA-256 mismatch for $1"; }
# Verify SHA-512 of $1 against the pinned value $2 (used for the GE-Proton tarball).
sha512_is() {
    local sum want51
    sum=$(sha512sum "$1" 2>/dev/null) || return 1
    sum=${sum%% *}
    want51=$(printf '%s' "$2" | tr 'A-F' 'a-f')
    [[ $sum == "$want51" ]]
}
sha512_ok() { sha512_is "$1" "$2" || die "SHA-512 check failed for $1"; }
download() { # [-b] url dest [expected-sha]; -b prints body to stdout
    if [[ ${1:-} == -b ]]; then curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$2" || die "download failed: $2"; return; fi
    local url=$1 dest=$2 sha=${3:-}
    # Keep an existing file only when it matches the pinned hash; a stale or corrupt copy is re-downloaded.
    if [[ -n $sha && -f $dest ]] && sha_is "$dest" "$sha"; then return 0; fi
    echo "  downloading $(basename "$dest")"
    curl -fL --retry 3 --proto '=https' --proto-redir '=https' -o "$dest.part" "$url" || die "download failed: $url"
    if [[ -n $sha ]]; then sha_ok "$dest.part" "$sha"; fi
    mv -f "$dest.part" "$dest"
}

# --- 0. dependencies -------------------------------------------------------
echo "== Checking dependencies =="
need cabextract cabextract
need unzip unzip
need sha256sum coreutils
need sha512sum coreutils
need tar tar
need curl curl
command -v vulkaninfo >/dev/null 2>&1 || echo "  tip: install vulkan-tools and run 'vulkaninfo --summary' to confirm your RX 7900 XT shows up as a hardware GPU"
WINE_BIN="${WINE_BIN:-$(command -v wine || true)}"   # optional fallback runtime (RUNTIME=wine)
echo "  system wine (optional): ${WINE_BIN:-none}"
echo "  release folder: $BIN"
echo "  prefix:         $PREFIX"

# --- 1. GE-Proton runtime ---------------------------------------------------
echo "== Runtime: $GEP_TAG (bundles Wine + vkd3d-proton + DXVK) =="
mkdir -p -- "$DATA" "$CACHE" "$ROOT/ge-proton"
tmp=$(mktemp -d); trap 'rm -rf -- "$tmp"' EXIT
GEP_DIR="$ROOT/ge-proton/$GEP_TAG"
# The launcher is <root>/proton in the current tarball layout and <root>/bin/proton in the flat one.
if [[ -x $GEP_DIR/proton || -x $GEP_DIR/bin/proton ]]; then
    echo "  already installed at $GEP_DIR"
else
    # GE-Proton is published by GloriousEggroll at proton-ge-custom; URL and hash are pinned above.
    url="https://github.com/GloriousEggroll/proton-ge-custom/releases/download/$GEP_TAG/${GEP_TAG}-x86_64.tar.gz"
    dest="$CACHE/$(basename "$url")"
    # A cached tarball is reused only when it still matches the pinned hash; a corrupt or stale
    # copy is re-downloaded instead of stopping setup.
    if [[ ! -f $dest ]] || ! sha512_is "$dest" "$GEP_SHA512"; then
        [[ -f $dest ]] && echo "  cached tarball failed the SHA-512 check — re-downloading"
        echo "  fetching $(basename "$url")"
        curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' -o "${dest}.part" "$url" || die "cannot download $GEP_TAG from GitHub"
        sha512_ok "${dest}.part" "$GEP_SHA512"
        mv -f -- "${dest}.part" "$dest"
    fi
    mkdir -p -- "$tmp/gep"
    tar -xzf "$CACHE/$(basename "$url")" -C "$tmp/gep" || die "extraction failed"
    # The top-level folder name varies between releases (GE-Proton11-19-x86_64, GE-Proton10-4, ...):
    # find the one that actually contains a proton launcher and rename it to $GEP_TAG.
    src=""
    for d in "$tmp/gep"/*/; do
        [[ -x ${d}proton || -x ${d}bin/proton ]] && { src="${d%/}"; break; }
    done
    [[ -n $src ]] || die "could not find the proton launcher inside the GE-Proton archive"
    # Only remove runtimes this script installed itself (tracked in a manifest); foreign folders stay.
    MANIFEST="$ROOT/ge-proton/.vodka-setup-manifest"
    if [[ -f $MANIFEST ]]; then
        while IFS= read -r old_tag; do
            [[ -n $old_tag && $old_tag != "$GEP_TAG" ]] && rm -rf -- "$ROOT/ge-proton/$old_tag"
        done < "$MANIFEST"
    fi
    mv -f -- "$src" "$GEP_DIR" || die "could not move GE-Proton into place"
    printf '%s\n' "$GEP_TAG" > "$MANIFEST"
    echo "  installed at $GEP_DIR"
fi
if [[ -x $GEP_DIR/proton ]]; then PROTON_BIN="$GEP_DIR/proton"; else PROTON_BIN="$GEP_DIR/bin/proton"; fi
[[ -x $PROTON_BIN ]] || die "no proton launcher in $GEP_DIR (checked ./proton and ./bin/proton)"
echo "  launcher: $PROTON_BIN"

# --- 2. Wine prefix (initialized with GE-Proton's own wine) -----------------
# Dummy dir under the compat data (the same default play-linux.sh uses); this Proton build
# needs the env var set even without Steam.
STEAM_CLIENT_DIR="$COMPATDATA/steam-client"
echo "== Wine prefix =="
mkdir -p -- "$COMPATDATA" "$STEAM_CLIENT_DIR"
if [[ ! -f $PREFIX/system.reg ]]; then
    echo "  creating new win64 prefix at $PREFIX (first boot can take a few minutes)"
    # This Proton build has no 'wine'/'wineboot' verbs, and 'runinprefix' skips prefix setup,
    # which crashes on a fresh compatdata. 'waitforexitandrun' runs the full session init
    # (setup_prefix creates the skeleton) and, with UMU_ID set and a bare command name, launches
    # plain wine: files/bin/wine wineboot --init. STEAM_COMPAT_CLIENT_INSTALL_PATH is required.
    STEAM_COMPAT_DATA_PATH="$COMPATDATA" \
    STEAM_COMPAT_CLIENT_INSTALL_PATH="$STEAM_CLIENT_DIR" \
    UMU_ID=vodka-rndata \
        "$PROTON_BIN" waitforexitandrun wineboot --init >"$tmp/wineboot.log" 2>&1 || true
fi
[[ -d $SYS32 ]] || die "prefix system32 not found at $SYS32 (proton log: $tmp/wineboot.log)"

# --- 3. Microsoft SDK shader compiler (verified by upstream VODKA #204) ----
echo "== Shader compiler: Microsoft Windows SDK d3dcompiler_47 =="
CAB_URL='https://download.microsoft.com/download/38ab8f6d-3676-4860-ae84-3361308b9d7f/KIT_BUNDLE_WINDOWSSDK_MEDIACREATION/Installers/61d57a7a82309cd161a854a6f4619e52.cab'
CAB_SHA=d951f1eefc051643ed28a0ba8bee804097bb9d6e7ee309d5c1be04f8272c0486
MEMBER=fil3585cb2ea5db13cc0838f8d06b5c9679
DLL_SHA=3e56c1a0867aa04cbca948b3664fcac5d51275865cd044a45a3fd6ce636ee914
dll_present=0
if [[ -f $BIN/d3dcompiler_47.dll ]]; then
    if sha_is "$BIN/d3dcompiler_47.dll" "$DLL_SHA"; then
        echo "  already present and verified"
        dll_present=1
    else
        echo "  existing d3dcompiler_47.dll does not match the pinned hash — replacing it"
    fi
fi
if (( dll_present == 0 )); then
    download "$CAB_URL" "$tmp/sdk.cab" "$CAB_SHA"
    cabextract -q -L -F "$MEMBER" -d "$tmp" -- "$tmp/sdk.cab"
    sha_ok "$tmp/$MEMBER" "$DLL_SHA"
    cp -f -- "$tmp/$MEMBER" "$BIN/d3dcompiler_47.dll"
    echo "  installed $BIN/d3dcompiler_47.dll (verified)"
fi

# --- 4. replacement shaders (from OG VODKA's latest release, like play.ps1) -
echo "== Replacement shaders (shader-replace/) =="
fetch_shaders() {
    local api=$1 meta zip url sum_url
    meta=$(curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$api" || return 1)
    zip=$(printf '%s' "$meta" | grep -oE '"(browser_download_url|download_url)"[[:space:]]*:[[:space:]]*"[^"]*vodka-win64\.zip"' | head -1 | sed 's/.*:\s*"//; s/"$//')
    sum_url=$(printf '%s' "$meta" | grep -oE '"(browser_download_url|download_url)"[[:space:]]*:[[:space:]]*"[^"]*SHA256SUMS\.txt"' | head -1 | sed 's/.*:\s*"//; s/"$//')
    [[ -n ${zip:-} && -n ${sum_url:-} ]] || return 1
    download "$sum_url" "$tmp/SHA256SUMS.txt"
    want=$(grep -i 'vodka-win64\.zip' "$tmp/SHA256SUMS.txt" | head -1 | awk '{print $1}')
    [[ ${#want} == 64 ]] || die "could not find vodka-win64.zip hash in SHA256SUMS.txt"
    download "$zip" "$tmp/vodka-win64.zip" "$want"
    rm -rf -- "$tmp/x"
    mkdir -p -- "$tmp/x"
    unzip -q -o "$tmp/vodka-win64.zip" 'shader-replace/*' -d "$tmp/x" || die "shader-replace/ missing from vodka-win64.zip"

    # Verify every pinned file exists in the release and matches its SHA-256 before installing.
    pinlist=$(find_pinlist) || return 1
    while IFS= read -r line; do
        [[ -z $line || ${line:0:1} == '#' ]] && continue
        read -r h n _ <<< "$line"
        f=""
        for c in "$tmp/x/shader-replace/$n" "$tmp/x/$n"; do [[ -f $c ]] && { f=$c; break; }; done
        # The pinned set is installed on purpose (it is what this build was tested with), so a
        # drift against the latest skuza-oss/vodka release is reported as such.
        [[ -n $f ]] || die "pinned shader '$n' is missing from the latest skuza-oss/vodka release. This script installs only what scripts/shader-pack.sha256 pins — if upstream shipped new shaders, update that file to match the current release (see README, Linux)."
        sha_is "$f" "$h" || die "pinned shader '$n' differs from its SHA-256 in scripts/shader-pack.sha256. The script keeps the pinned set on purpose — if upstream shipped new shaders, update that file to match the current release (see README, Linux)."
    done <<< "$pinlist"
    # Install exactly the pinned set; report anything extra in the release.
    rm -rf -- "$BIN/shader-replace"
    mkdir -p -- "$BIN/shader-replace"
    while IFS= read -r line; do
        [[ -z $line || ${line:0:1} == '#' ]] && continue
        read -r h n _ <<< "$line"
        f=""
        for c in "$tmp/x/shader-replace/$n" "$tmp/x/$n"; do [[ -f $c ]] && { f=$c; break; }; done
        cp -f -- "$f" "$BIN/shader-replace/$(basename -- "$n")"
    done <<< "$pinlist"
    extra=$(( $(find "$tmp/x/shader-replace" -type f 2>/dev/null | wc -l) - $(grep -c '^[0-9a-fA-F]\{64\}' <<< "$pinlist") ))
    if (( extra > 0 )); then
        echo "  note: $extra unpinned files in the release were not installed"
    fi
}
# An existing shader-replace/ is replaced below; the pinned set is re-verified on every run.

# Pinned SHA-256 list — the same file get-runtimes.ps1 verifies against; ships in the release zip.
find_pinlist() {
    local c d
    c="$BIN/scripts/shader-pack.sha256"
    [[ -f $c ]] && { cat -- "$c"; return 0; }
    d=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)
    [[ -f $d/shader-pack.sha256 ]] && { cat -- "$d/shader-pack.sha256"; return 0; }
    echo "  shader-pack.sha256 not found — run from the release zip" >&2
    return 1
}

fetch_shaders 'https://api.github.com/repos/skuza-oss/vodka/releases/latest' \
    || die "could not download shaders from GitHub. Re-run with network, or keep the existing shader-replace/."
n=$(find "$BIN/shader-replace" -type f | wc -l)
echo "  installed $n pinned shader files into $BIN/shader-replace (verified against scripts/shader-pack.sha256)"

# --- 5. AMD FidelityFX (FSR) ------------------------------------------------
echo "== AMD FidelityFX (FSR upscaler + frame generation) =="
mkdir -p -- "$BIN/fsr"
download "$FSR_BASE/signedbin/amd_fidelityfx_loader_dx12.dll"        "$BIN/fsr/amd_fidelityfx_loader_dx12.dll"        E2191D3C0828BE45EB8AFFD4E3EC0378F2293ADC345B772A7170EDCF3B021ECB
download "$FSR_BASE/signedbin/amd_fidelityfx_upscaler_dx12.dll"      "$BIN/fsr/amd_fidelityfx_upscaler_dx12.dll"      AAD4FCCCCB29084A655F9A4F9F613BD22C8C03FB4A0F8840148CC6543B4CCACE
download "$FSR_BASE/signedbin/amd_fidelityfx_framegeneration_dx12.dll" "$BIN/fsr/amd_fidelityfx_framegeneration_dx12.dll" E6843252F58B0341A0D80F6A20BC0D840643EE95BC48C22CAC08745344577BB6
download "$FSR_BASE/docs/license.md"   "$BIN/fsr/LICENSE.md"    32357259B965D6A8001E9E508BA60EDA6034027C5923A7D226FFBAFF813C2BFB
echo "  installed into $BIN/fsr"

# --- 5b. Intel XeSS (libxess/libxell, used by FSR frame generation) ---------
echo "== Intel XeSS SDK 3.0.2 =="
XESS_ZIP='https://github.com/intel/xess/releases/download/v3.0.2/XeSS_SDK_3.0.2.zip'
XESS_SHA=88B8A373F30E33F3558A77A93E634F11B8132FC3047EA1A8EDEEAD32B8471990
# File hashes pinned in get-runtimes.ps1 (Intel XeSS SDK 3.0.2 component).
XESS_DLL_SHA=251659DD84A3E84DE67C886A4186E01F3ECA49B00641906FE38BB6B807E5D5B7
XESS_FG_SHA=EC5E0C65E075570C6EDE72618BB666D0BE0C2E10B2EA9762C0FE8CB8E375AB27
XESS_XELL_SHA=D2030DCD694FDA8F2EC7E044B13E6DB8F0B56D4BA9113A5EFAD334E3F3DED8C7
XESS_LIC_SHA=784BE42C39A4A4D03CF85D88E15E59D75828FCA773CE45B8DBFFFBD7EAF208DF
mkdir -p -- "$BIN/xess"
xess_present=0
if [[ -f $BIN/xess/libxess.dll && -f $BIN/xess/libxess_fg.dll && -f $BIN/xess/libxell.dll && -f $BIN/xess/LICENSE.txt ]] \
    && sha_is "$BIN/xess/libxess.dll"   "$XESS_DLL_SHA" \
    && sha_is "$BIN/xess/libxess_fg.dll" "$XESS_FG_SHA" \
    && sha_is "$BIN/xess/libxell.dll"   "$XESS_XELL_SHA" \
    && sha_is "$BIN/xess/LICENSE.txt"   "$XESS_LIC_SHA"; then
    echo "  already present and verified"
    xess_present=1
else
    [[ -f $BIN/xess/libxess.dll ]] && echo "  existing xess/ does not match the pinned hashes — replacing it"
fi
if (( xess_present == 0 )); then
    download "$XESS_ZIP" "$tmp/XeSS.zip" "$XESS_SHA"
    rm -rf -- "$tmp/xessx"; mkdir -p -- "$tmp/xessx"
    unzip -q -o "$tmp/XeSS.zip" 'bin/*' 'LICENSE.txt' -d "$tmp/xessx" || die "cannot extract XeSS SDK zip"
    sha_ok "$tmp/xessx/bin/libxess.dll"   "$XESS_DLL_SHA"
    sha_ok "$tmp/xessx/bin/libxess_fg.dll" "$XESS_FG_SHA"
    sha_ok "$tmp/xessx/bin/libxell.dll"   "$XESS_XELL_SHA"
    sha_ok "$tmp/xessx/LICENSE.txt"       "$XESS_LIC_SHA"
    cp -f -- "$tmp/xessx/bin/libxess.dll" "$tmp/xessx/bin/libxess_fg.dll" "$tmp/xessx/bin/libxell.dll" "$BIN/xess/"
    cp -f -- "$tmp/xessx/LICENSE.txt" "$BIN/xess/LICENSE.txt"
    echo "  installed into $BIN/xess"
fi

# --- 6. SDL3 (optional) ------------------------------------------------------
if ((WITH_SDL)); then
    echo "== SDL3 (controller support) =="
    # Archive hash pinned in get-runtimes.ps1 (ArchiveSha256).
    download "https://github.com/libsdl-org/SDL/releases/download/$SDL3_TAG/SDL3-3.4.20-win32-x64.zip" "$tmp/sdl3.zip" 368bed8b24e44ad9ea372990814f2343fcfb9e468abb7f8f4a3bc146c7304752
    rm -rf -- "$BIN/sdl3" "$tmp/x"; mkdir -p -- "$BIN/sdl3" "$tmp/x"
    unzip -q -o "$tmp/sdl3.zip" -d "$tmp/x"
    dll=$(find "$tmp/x" -name SDL3.dll | head -1)
    [[ -n $dll ]] || die "SDL3.dll not found in the SDL3 archive"
    lic=$(find "$tmp/x" -name LICENSE.txt | head -1)
    [[ -n $lic ]] || die "LICENSE.txt not found in the SDL3 archive"
    # DLL and license hashes pinned in get-runtimes.ps1 (New-RuntimeFile 'SDL3.dll' / 'sdl3-license.txt').
    # The license hash there is a 65-char typo; this is the real SHA-256 of LICENSE.txt in the pinned archive.
    sha_ok "$dll" 66844f10251cc1c10619ed5d8e4e3224f564900ee6d69ba87d63de782addae40
    sha_ok "$lic" 1c040b8271b37e5076359f8fd54240e371114112924d2df81ef87c7d6a1dfdfd
    cp -f -- "$dll" "$BIN/sdl3/SDL3.dll"
    cp -f -- "$lic" "$BIN/sdl3/sdl3-license.txt"
    echo "  installed $BIN/sdl3/SDL3.dll (archive, DLL and license hashes verified)"
fi

# --- 7. generate play-linux.sh ----------------------------------------------
echo "== Writing play-linux.sh =="
{
    printf '#!/usr/bin/env bash\nBIN=%q\nPREFIX=%q\nCOMPATDATA=%q\nDATA_DEFAULT=%q\nCACHE_DIR=%q\nPROTON_BIN=%q\nSDL3_FLAG=%d\nWINE_BIN=%q\n' \
        "$BIN" "$PREFIX" "$COMPATDATA" "$DATA" "$CACHE" "$PROTON_BIN" "$WITH_SDL" "$WINE_BIN"
    cat <<'EOF'
# Start the game with vodka-rndata under Wine (generated by vodka-rdna-linux-setup.sh)
# Usage: ./play-linux.sh /path/to/game-folder [series-x|series-s]
set -euo pipefail
GAME="${1:?usage: $(basename "$0") /path/to/folder-with-game_scarlett_master.exe [series-x|series-s]}"
CONSOLE="${2:-series-x}"
[[ $CONSOLE == series-x || $CONSOLE == series-s ]] || { echo "console must be series-x or series-s" >&2; exit 1; }
[[ -f $GAME/game_scarlett_master.exe ]] || { echo "No game_scarlett_master.exe in $GAME — pass the folder that contains it." >&2; exit 1; }
zp() { local p=${1#/}; printf 'Z:\\\\%s' "${p//\//\\\\}"; }

# Saves/settings: a 'data' folder beside the game exe wins (same rule as play.ps1)
DATA_DIR=$DATA_DEFAULT
[[ -d $GAME/data ]] && DATA_DIR="$GAME/data"
mkdir -p -- "$DATA_DIR" "$CACHE_DIR"

export WINEPREFIX="$PREFIX"
# Verified SDK compiler beside vodka.exe; D3D12/DXGI come from the runtime itself
export WINEDLLOVERRIDES='d3dcompiler_47=n'
export PROTON_USE_WINEDLLOVERRIDES='d3dcompiler_47=n'
export VKD3D_CONFIG="${VKD3D_CONFIG:-pipeline_library_app_cache}"
export LARP_SHADER_REPLACE=$(zp "$BIN/shader-replace")
export LARP_FSR_PATH=$(zp "$BIN/fsr")
[[ $SDL3_FLAG == 1 ]] && export LARP_SDL_PATH=$(zp "$BIN/sdl3")
export LARP_DATA_DIR=$(zp "$DATA_DIR")
export LARP_CACHE_DIR=$(zp "$CACHE_DIR")
export LARP_FRAME_RATE="${LARP_FRAME_RATE:-60}"
[[ -n ${LARP_RESOLUTION:-} ]] && export LARP_RESOLUTION
# Opt-in workaround, off by default (same as on Windows): the indirect-mesh
# guard clamps runaway draws. Enable per run if you hit a hang:
#   LARP_GUARD_MESH_INDIRECT=1 ./play-linux.sh ...
export LARP_GUARD_MESH_INDIRECT="${LARP_GUARD_MESH_INDIRECT:-0}"

GAME_EXE=$(zp "$GAME/game_scarlett_master.exe")
echo "Game:    $GAME_EXE"
echo "Console: $CONSOLE   (frame cap ${LARP_FRAME_RATE}${LARP_RESOLUTION:+, ${LARP_RESOLUTION}})"
echo "Saves:   $DATA_DIR"
echo "Cache:   $CACHE_DIR"
echo "First start compiles shaders and pipelines: 10 to 25 minutes at the start screen."
echo "If it closes during that first start, just run this again — what compiled is kept."
cd -- "$DATA_DIR"
if [[ ${RUNTIME:-ge} == wine ]]; then
    # fallback: system Wine 10+ (has built-in d3d12/dxgi; less tested for VODKA)
    [[ -n $WINE_BIN ]] || { echo "system wine not found (sudo pacman -S wine), or drop RUNTIME=wine" >&2; exit 1; }
    exec "$WINE_BIN" "$BIN/vodka.exe" run "$GAME_EXE" --execute --console "$CONSOLE"
fi
# GE-Proton outside Steam (umu-style): UMU_ID selects the non-Steam launch path (umu.exe)
# instead of steam.exe; STEAM_COMPAT_DATA_PATH is where Proton keeps its prefix.
[[ -x $PROTON_BIN ]] || { echo "GE-Proton not found at $PROTON_BIN — re-run vodka-rdna-linux-setup.sh" >&2; exit 1; }
export STEAM_COMPAT_DATA_PATH="$COMPATDATA"
# This Proton build reads the client install path unconditionally; any existing dir works.
STEAM_CLIENT_DIR="${STEAM_CLIENT_DIR:-$COMPATDATA/steam-client}"
mkdir -p -- "$STEAM_CLIENT_DIR"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$STEAM_CLIENT_DIR"
export UMU_ID="vodka-rndata"
exec "$PROTON_BIN" waitforexitandrun "$BIN/vodka.exe" run "$GAME_EXE" --execute --console "$CONSOLE"
EOF
} > "$BIN/play-linux.sh"
chmod +x -- "$BIN/play-linux.sh"

echo
echo "Setup complete."
echo "  Play:    $BIN/play-linux.sh /path/to/your/game-folder series-x"
echo "  Options: LARP_RESOLUTION=1920x1080 LARP_FRAME_RATE=60 ./play-linux.sh ..."
echo "  Config:  STEAM_COMPAT_DATA_PATH=$COMPATDATA UMU_ID=vodka-rndata $PROTON_BIN waitforexitandrun $BIN/vodka.exe config"
echo "  If something breaks, open an issue on VGLALALA/vodka-rdna with crashes.log"
echo "  from $DATA and say you are on Linux/Wine."
