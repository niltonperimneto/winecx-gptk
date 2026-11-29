#!/bin/bash
# Build the experimental WineCX host without installing anything into Whisky.
set -euo pipefail
usage="usage: $0 SOURCE NEW_WORK_DIRECTORY [core|runtime]"
src=$(cd "${1:?$usage}" && pwd -P)
work=${2:?$usage}
mode=${3:-core}
script_dir=$(cd "$(dirname "$0")" && pwd -P)
wine_commit=5ae188742d84f628ce070f805368cdbbee7dbeb2

case "$mode" in core|runtime) ;; *) echo "$usage" >&2; exit 2 ;; esac
[[ $(git -C "$src" rev-parse HEAD) == "$wine_commit" && -z $(git -C "$src" status --porcelain) ]] || {
    echo "Expected a clean WineCX checkout at $wine_commit" >&2; exit 1; }
[[ $(uname -s) == Darwin && $(uname -m) == arm64 && $(sw_vers -productVersion | cut -d. -f1) -ge 27 ]] || {
    echo "Build the native Wine host on arm64 macOS 27 or later" >&2; exit 1; }
mingw=$(cd "${LLVM_MINGW:?set LLVM_MINGW to the ARM64EC-capable toolchain}" && pwd -P)
PATH="$mingw/bin:$(brew --prefix bison)/bin:$(brew --prefix flex)/bin:$PATH"
CPPFLAGS="-I$(brew --prefix vulkan-headers)/include ${CPPFLAGS:-}"
LDFLAGS="-L$(brew --prefix vulkan-loader)/lib ${LDFLAGS:-}"
export PATH CPPFLAGS LDFLAGS
export MACOSX_DEPLOYMENT_TARGET=27.0

if [[ $mode == runtime ]]; then
    : "${FEX_BUNDLE:?supply the bundle produced by build-fex-arm64.sh}"
    : "${WINE_APP_PROFILE:?supply the macOS cross-architecture provisioning profile}"
    : "${WINE_APP_IDENTITY:?supply the matching signing identity SHA-1}"
    FEX_BUNDLE=$(cd "$FEX_BUNDLE" && pwd -P)
    WINE_APP_PROFILE=$(realpath "$WINE_APP_PROFILE")
    if [[ -n ${KOSMICKRISP_BUNDLE:-} ]]; then KOSMICKRISP_BUNDLE=$(cd "$KOSMICKRISP_BUNDLE" && pwd -P); fi
fi

mkdir "$work"
work=$(cd "$work" && pwd -P)
mkdir "$work/build"
cd "$work/build"
configure_args=("--enable-archs=arm64ec,aarch64,i386" --disable-tests --without-x --with-vulkan --prefix=/opt/whiskywine)
if [[ $mode == core ]]; then configure_args+=(--without-freetype --without-gnutls); fi
"$src/configure" "${configure_args[@]}"
if [[ $mode == core ]]; then
    make -j"${JOBS:-8}" loader/all server/wineserver dlls/ntdll/ntdll.so dlls/win32u/win32u.so \
        dlls/winemac.drv/winemac.so dlls/mountmgr.sys/mountmgr.so dlls/winevulkan/winevulkan.so \
        dlls/mountmgr.sys/{aarch64,i386}-windows/mountmgr.sys dlls/ntdll/aarch64-windows/ntdll.dll \
        dlls/kernelbase/aarch64-windows/kernelbase.dll dlls/wined3d/{aarch64,arm64ec,i386}-windows/adapter_vk.o
    ./server/wineserver --version
    exit 0
fi

make -j"${JOBS:-8}" all
make install DESTDIR="$work/stage"
wine="$work/stage/opt/whiskywine"
unix="$wine/lib/wine/aarch64-unix"
# The stock bundle ID is org.winehq.wine. Use the ID granted by the owner's profile.
bash "$script_dir/make-wine-app.sh" "$unix/wine.app/Contents/MacOS/wine" "$work/wine.app" \
    "$WINE_APP_PROFILE" "$WINE_APP_IDENTITY"
mv "$unix/wine.app" "$work/unsigned-build.app"
mv "$work/wine.app" "$unix/wine.app"
# bin/wine loads ntdll to select and launch the entitled loader in 4K page mode.
for name in wine64 wineloader; do
    ln -sf wine "$wine/bin/$name"
done
bash "$script_dir/install-fex.sh" "$wine" "$FEX_BUNDLE"
if [[ -n ${KOSMICKRISP_BUNDLE:-} ]]; then
    bash "$script_dir/install-kosmickrisp.sh" "$wine" "$KOSMICKRISP_BUNDLE"
fi
mkdir "$work/runtime"
mv "$wine" "$work/runtime/Wine"
WINEPREFIX="$work/smoke/prefix" "$work/runtime/Wine/bin/wine" --version
LLVM_MINGW="$mingw" bash "$script_dir/smoke-fex.sh" "$work/runtime/Wine" "$work/smoke"
