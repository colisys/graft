#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
WORK=${G1_GUEST_WORK:-/private/tmp/g1-guest-gfxstream}
MESA_VERSION=${MESA_VERSION:-26.3.2}
MESA_TARBALL=${MESA_TARBALL:-$WORK/mesa-$MESA_VERSION.tar.xz}
MESA_SRC=${MESA_SRC:-$WORK/mesa-$MESA_VERSION}
BUILD=${MESA_BUILD:-$WORK/mesa-build}
SYSROOT=${G1_MUSL_SYSROOT:-$WORK/musl-sysroot}
OUT=${G1_GUEST_ICD_OUT:-$ROOT/guest/icd}
JOBS=${JOBS:-8}
ZIG=${ZIG:-$(command -v zig || true)}
MESON=${MESON:-$(command -v meson || true)}
PKG_CONFIG=${PKG_CONFIG:-$(command -v pkg-config || true)}
ALPINE_BASE=${ALPINE_BASE:-https://dl-cdn.alpinelinux.org/alpine/edge/main/x86_64}
LIBDRM_VER=${LIBDRM_VER:-2.4.134-r0}
VULKAN_LOADER_VER=${VULKAN_LOADER_VER:-1.4.372-r0}

export PATH="$PATH:/opt/local/bin:/opt/local/sbin"
[ -n "$ZIG" ] && [ -x "$ZIG" ] || { echo "zig not found" >&2; exit 1; }
[ -n "$MESON" ] && [ -x "$MESON" ] || { echo "meson not found" >&2; exit 1; }
[ -n "$PKG_CONFIG" ] && [ -x "$PKG_CONFIG" ] || { echo "pkg-config not found" >&2; exit 1; }
command -v llvm-strip-mp-20 >/dev/null 2>&1 || command -v llvm-strip >/dev/null 2>&1 || true

mkdir -p "$WORK" "$OUT"

if [ ! -d "$MESA_SRC/src/gfxstream" ]; then
    if [ ! -f "$MESA_TARBALL" ]; then
        curl -fsSL "https://archive.mesa3d.org/mesa-$MESA_VERSION.tar.xz" -o "$MESA_TARBALL"
    fi
    tar -xJf "$MESA_TARBALL" -C "$(dirname "$MESA_SRC")"
fi

if ! grep -q -- "-Wl,--version-script=" "$MESA_SRC/src/vulkan/meson.build"; then
    (cd "$MESA_SRC" && patch -p1 < "$ROOT/patches/mesa-$MESA_VERSION-zig-version-script.patch")
fi

if [ ! -f "$SYSROOT/usr/include/xf86drm.h" ] || [ ! -e "$SYSROOT/usr/lib/libdrm.so.2" ]; then
    mkdir -p "$SYSROOT"
    [ -f "$WORK/libdrm-$LIBDRM_VER.apk" ] || curl -fsSL "$ALPINE_BASE/libdrm-$LIBDRM_VER.apk" -o "$WORK/libdrm-$LIBDRM_VER.apk"
    [ -f "$WORK/libdrm-dev-$LIBDRM_VER.apk" ] || curl -fsSL "$ALPINE_BASE/libdrm-dev-$LIBDRM_VER.apk" -o "$WORK/libdrm-dev-$LIBDRM_VER.apk"
    tar -xzf "$WORK/libdrm-$LIBDRM_VER.apk" -C "$SYSROOT" --exclude=.SIGN\* --exclude=.PKGINFO
    tar -xzf "$WORK/libdrm-dev-$LIBDRM_VER.apk" -C "$SYSROOT" --exclude=.SIGN\* --exclude=.PKGINFO
    [ -e "$SYSROOT/usr/lib/libdrm.so" ] || ln -sf libdrm.so.2 "$SYSROOT/usr/lib/libdrm.so"
fi

if [ ! -e "$SYSROOT/usr/lib/libvulkan.so.1" ]; then
    mkdir -p "$SYSROOT"
    [ -f "$WORK/vulkan-loader-$VULKAN_LOADER_VER.apk" ] || curl -fsSL "$ALPINE_BASE/vulkan-loader-$VULKAN_LOADER_VER.apk" -o "$WORK/vulkan-loader-$VULKAN_LOADER_VER.apk"
    tar -xzf "$WORK/vulkan-loader-$VULKAN_LOADER_VER.apk" -C "$SYSROOT" --exclude=.SIGN\* --exclude=.PKGINFO
    [ -e "$SYSROOT/usr/lib/libvulkan.so" ] || ln -sf libvulkan.so.1 "$SYSROOT/usr/lib/libvulkan.so"
fi

CROSS="$WORK/zig-musl-cross.txt"
cat > "$CROSS" <<EOF
[binaries]
c = ['$ZIG', 'cc', '-target', 'x86_64-linux-musl']
cpp = ['$ZIG', 'c++', '-target', 'x86_64-linux-musl']
ar = ['$ZIG', 'ar']
strip = ['$ZIG', 'strip']
pkg-config = '$PKG_CONFIG'
pkgconfig = '$PKG_CONFIG'

[host_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'

[properties]
sys_root = '$SYSROOT'
pkg_config_libdir = '$SYSROOT/usr/lib/pkgconfig'

[built-in options]
c_args = ['-I$SYSROOT/usr/include']
cpp_args = ['-I$SYSROOT/usr/include']
c_link_args = ['-L$SYSROOT/usr/lib']
cpp_link_args = ['-L$SYSROOT/usr/lib']
EOF

if [ -f "$BUILD/build.ninja" ]; then
    "$MESON" setup --reconfigure "$BUILD" "$MESA_SRC" --cross-file "$CROSS" \
        --prefix=/usr --libdir=lib --buildtype=release \
        -Dvulkan-drivers=gfxstream -Dgallium-drivers= -Dplatforms= \
        -Degl=disabled -Dgbm=disabled -Dglx=disabled -Dopengl=false \
        -Dgles1=disabled -Dgles2=disabled -Dllvm=disabled -Dshared-glapi=disabled \
        -Dbuild-tests=false -Dtools= -Dvalgrind=disabled -Dlibunwind=disabled \
        -Dzlib=disabled -Dzstd=disabled -Dexpat=disabled -Ddisplay-info=disabled \
        -Dxmlconfig=disabled -Dshader-cache=disabled -Dvirtgpu_kumquat=false \
        -Dvulkan-icd-dir=/usr/share/vulkan/icd.d
else
    "$MESON" setup "$BUILD" "$MESA_SRC" --cross-file "$CROSS" \
        --prefix=/usr --libdir=lib --buildtype=release \
        -Dvulkan-drivers=gfxstream -Dgallium-drivers= -Dplatforms= \
        -Degl=disabled -Dgbm=disabled -Dglx=disabled -Dopengl=false \
        -Dgles1=disabled -Dgles2=disabled -Dllvm=disabled -Dshared-glapi=disabled \
        -Dbuild-tests=false -Dtools= -Dvalgrind=disabled -Dlibunwind=disabled \
        -Dzlib=disabled -Dzstd=disabled -Dexpat=disabled -Ddisplay-info=disabled \
        -Dxmlconfig=disabled -Dshader-cache=disabled -Dvirtgpu_kumquat=false \
        -Dvulkan-icd-dir=/usr/share/vulkan/icd.d
fi

"$MESON" compile -C "$BUILD" -j "$JOBS"

LIB="$BUILD/src/gfxstream/guest/vulkan/libvulkan_gfxstream.so"
[ -f "$LIB" ] || { echo "gfxstream guest ICD not built" >&2; exit 1; }
cp "$LIB" "$OUT/libvulkan_gfxstream.so"
if command -v llvm-strip-mp-20 >/dev/null 2>&1; then
    llvm-strip-mp-20 --strip-debug "$OUT/libvulkan_gfxstream.so"
elif command -v llvm-strip >/dev/null 2>&1; then
    llvm-strip --strip-debug "$OUT/libvulkan_gfxstream.so"
fi

cat > "$OUT/gfxstream_icd.json" <<'EOF'
{
    "file_format_version": "1.0.1",
    "ICD": {
        "library_arch": "64",
        "library_path": "/tmp/bridge/libvulkan_gfxstream.so",
        "api_version": "1.1.363"
    }
}
EOF

"$ZIG" cc -target x86_64-linux-musl -O2 -I"$MESA_SRC/include" \
    "$ROOT/guest/gfxstream_guest_probe.c" -L"$SYSROOT/usr/lib" -l:libvulkan.so.1 \
    -o "$OUT/gfxstream_probe"
ls -l "$OUT/libvulkan_gfxstream.so" "$OUT/gfxstream_icd.json" "$OUT/gfxstream_probe"
