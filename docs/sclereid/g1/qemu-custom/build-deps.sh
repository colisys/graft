#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX=${G1_PREFIX:-/private/tmp/g1-gfx-prefix}
WORK=${G1_WORK:-/private/tmp/g1-deps}
FRAMEWORKS=${G1_FRAMEWORKS:-$PREFIX/Frameworks}
FRAMEWORK_SOURCE=${G1_FRAMEWORK_SOURCE:-$ROOT/frameworks}
VULKAN_INCLUDE=${VULKAN_INCLUDE:-$ROOT/include}
EPOXY_SRC=${EPOXY_SRC:-/private/tmp/utm-libepoxy}
VIRGL_SRC=${VIRGL_SRC:-/private/tmp/utm-virglrenderer}
GFXSTREAM_SRC=${GFXSTREAM_SRC:-/private/tmp/gfxstream-src}
GFXSTREAM_PREFIX=${GFXSTREAM_PREFIX:-$PREFIX}
RUTABAGA_SRC=${RUTABAGA_SRC:-/private/tmp/rutabaga-src}
EPOXY_BUILD=${EPOXY_BUILD:-$WORK/epoxy-build}
VIRGL_BUILD=${VIRGL_BUILD:-$WORK/virgl-build}
GFXSTREAM_BUILD=${GFXSTREAM_BUILD:-$WORK/gfxstream-build}
RUTABAGA_BUILD=${RUTABAGA_BUILD:-$WORK/rutabaga-build}

export PATH="$PATH:/opt/local/bin:/opt/local/sbin"
setup_meson() {
    _build=$1
    _src=$2
    shift 2
    if [ -f "$_build/build.ninja" ]; then
        meson setup --reconfigure "$_build" "$_src" "$@"
    else
        meson setup "$_build" "$_src" "$@"
    fi
}

[ -f "$VULKAN_INCLUDE/vulkan/vulkan.h" ] || { echo "Vulkan headers not found at $VULKAN_INCLUDE" >&2; exit 1; }
mkdir -p "$PREFIX/include" "$PREFIX/lib/pkgconfig" "$PREFIX/libexec" "$PREFIX/share/vulkan/icd.d" "$WORK"
if [ "${G1_REFRESH_FRAMEWORKS:-0}" = "1" ]; then
    rm -rf "$FRAMEWORKS"
fi
if [ ! -d "$FRAMEWORKS/EGL.framework" ] || [ ! -d "$FRAMEWORKS/GLESv2.framework" ] || \
   [ ! -d "$FRAMEWORKS/vulkan.1.framework" ] || [ ! -d "$FRAMEWORKS/MoltenVK.framework" ]; then
    [ -d "$FRAMEWORK_SOURCE" ] || { echo "Framework bundle not found at $FRAMEWORK_SOURCE" >&2; exit 1; }
    mkdir -p "$FRAMEWORKS"
    cp -Rp "$FRAMEWORK_SOURCE/." "$FRAMEWORKS/"
fi
cat > "$PREFIX/share/vulkan/icd.d/MoltenVK_icd.json" <<'EOF'
{
    "file_format_version" : "1.0.0",
    "ICD": {
        "library_path": "../../../Frameworks/MoltenVK.framework/Versions/Current/MoltenVK",
        "api_version" : "1.4.0",
        "is_portability_driver" : true
    }
}
EOF
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$GFXSTREAM_PREFIX/lib/pkgconfig:/opt/local/lib/pkgconfig:/opt/local/share/pkgconfig"

# Khronos EGL headers are required while building libepoxy and virglrenderer.
cp -R "$ROOT/include/EGL" "$ROOT/include/KHR" "$PREFIX/include/"
if [ ! -d "$EPOXY_SRC/.git" ]; then
    git clone https://github.com/utmapp/libepoxy.git "$EPOXY_SRC"
    git -C "$EPOXY_SRC" checkout -q bf98587477fe68d07b93319ece7b40a7d0e2eabe
fi
setup_meson "$EPOXY_BUILD" "$EPOXY_SRC" \
    --prefix="$PREFIX" --libdir=lib --default-library=shared \
    -Dtests=false -Dglx=no -Degl=yes \
    -Dc_args="-I$PREFIX/include -I/opt/local/include" \
    -Dcpp_args="-I$PREFIX/include -I/opt/local/include"
meson compile -C "$EPOXY_BUILD" -j "${JOBS:-8}"
meson install -C "$EPOXY_BUILD"

if [ ! -d "$VIRGL_SRC/.git" ]; then
    git clone https://github.com/utmapp/virglrenderer.git "$VIRGL_SRC"
    git -C "$VIRGL_SRC" checkout -q dd0652b13e589c4c124ea79123a3adcd85173f4f
fi
if ! grep -q 'Use a regular unlinked temp file' "$VIRGL_SRC/src/mesa/util/anon_file.c"; then
    (cd "$VIRGL_SRC" && patch -p1 < "$ROOT/patches/virglrenderer-1.3.0-darwin.patch")
fi

cat > "$PREFIX/lib/pkgconfig/vulkan.pc" <<EOF
prefix=$VULKAN_INCLUDE
includedir=$VULKAN_INCLUDE
Name: vulkan
Description: Bundled Vulkan loader and headers
Version: 1.4.337
Libs: $FRAMEWORKS/vulkan.1.framework/Versions/A/vulkan.1 -Wl,-rpath,$FRAMEWORKS
Cflags: -I$VULKAN_INCLUDE
EOF

setup_meson "$VIRGL_BUILD" "$VIRGL_SRC" \
    --prefix="$PREFIX" --libdir=lib --default-library=shared --buildtype=release \
    -Dplatforms=egl -Dvenus=true -Dneptune=true -Dvulkan-dload=false \
    -Drender-server-mode=process -Drender-server-worker=process \
    -Dcheck-gl-errors=false -Dtests=false -Dvtest=false
meson compile -C "$VIRGL_BUILD" -j "${JOBS:-8}"
meson install -C "$VIRGL_BUILD"

# gfxstream host backend (gles+vulkan+composer decoders; vulkan-only is not supported).
if [ ! -d "$GFXSTREAM_SRC/.git" ]; then
    git clone https://github.com/google/gfxstream.git "$GFXSTREAM_SRC"
    git -C "$GFXSTREAM_SRC" checkout -q d13e5bf96b75fd98e2c42a4c269cc86cde543bfb
fi
if ! grep -q 'getImageHandleType' "$GFXSTREAM_SRC/host/vulkan/external_memory.h"; then
    (cd "$GFXSTREAM_SRC" && patch -p1 < "$ROOT/patches/gfxstream-darwin.patch")
fi
setup_meson "$GFXSTREAM_BUILD" "$GFXSTREAM_SRC" \
    --prefix="$GFXSTREAM_PREFIX" --libdir=lib --default-library=shared \
    -Dgfxstream-build=host -Ddecoders=gles,vulkan,composer -Dlog-level=info
meson compile -C "$GFXSTREAM_BUILD" -j "${JOBS:-8}"
meson install -C "$GFXSTREAM_BUILD"
mkdir -p "$GFXSTREAM_PREFIX/lib"
ln -sf "$FRAMEWORKS/EGL.framework/Versions/A/EGL" "$GFXSTREAM_PREFIX/lib/libEGL.dylib"
ln -sf "$FRAMEWORKS/GLESv2.framework/Versions/A/GLESv2" "$GFXSTREAM_PREFIX/lib/libGLESv2.dylib"
ln -sf "$FRAMEWORKS/vulkan.1.framework/Versions/A/vulkan.1" "$GFXSTREAM_PREFIX/lib/libvulkan.dylib"
for name in EGL GLESv2 vulkan; do
    if [ "$GFXSTREAM_PREFIX" != "$PREFIX" ]; then
        case $name in
            EGL) target=EGL.framework/Versions/A/EGL ;;
            GLESv2) target=GLESv2.framework/Versions/A/GLESv2 ;;
            vulkan) target=vulkan.1.framework/Versions/A/vulkan.1 ;;
        esac
        ln -sf "$FRAMEWORKS/$target" "$PREFIX/lib/lib$name.dylib"
    fi
done

if [ ! -d "$RUTABAGA_SRC/.git" ]; then
    git clone https://github.com/magma-gpu/rutabaga_gfx.git "$RUTABAGA_SRC"
    git -C "$RUTABAGA_SRC" checkout -q 481477db08f02c1067011393c43551ee469a5eee
fi
setup_meson "$RUTABAGA_BUILD" "$RUTABAGA_SRC" \
    --prefix="$PREFIX" --libdir=lib --default-library=shared \
    -Dfeatures=gfxstream -Dffi=true
meson compile -C "$RUTABAGA_BUILD" -j "${JOBS:-8}"
meson install -C "$RUTABAGA_BUILD"

# Minimal GBM shim for QEMU's blob/vugbm path on Darwin.
clang -O2 -Wall -Wextra -fPIC -dynamiclib \
    -install_name "$PREFIX/lib/libgbm.dylib" \
    -I"$ROOT/gbm" "$ROOT/gbm/gbm.c" -o "$PREFIX/lib/libgbm.dylib"
cp "$ROOT/gbm/gbm.h" "$PREFIX/include/gbm.h"
cat > "$PREFIX/lib/pkgconfig/gbm.pc" <<EOF
prefix=$PREFIX
includedir=\${prefix}/include
libdir=\${prefix}/lib
Name: gbm
Description: Graft GBM shim for macOS (linear CPU/shared-memory buffers)
Version: 18.0.0
Libs: -L\${libdir} -Wl,-rpath,\${libdir} -lgbm
Cflags: -I\${includedir}
EOF

if [ "${G1_SKIP_GUEST_ICD:-0}" != "1" ]; then
    G1_GUEST_WORK=${G1_GUEST_WORK:-$WORK/guest-gfxstream} sh "$ROOT/build-guest-gfxstream.sh"
fi

echo "dependencies installed under $PREFIX (gfxstream: $GFXSTREAM_PREFIX)"
