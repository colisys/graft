#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX=${G1_PREFIX:-/private/tmp/g1-gfx-prefix}
GFXSTREAM_PREFIX=${GFXSTREAM_PREFIX:-$PREFIX}
WORK=${QEMU_WORK:-/private/tmp/g1-qemu-work}
SRC=${QEMU_SRC:-$WORK/qemu-11.1.3}
BUILD=${QEMU_BUILD:-$WORK/build}
OUT=${QEMU_OUT:-$WORK/out}
FRAMEWORKS=${G1_FRAMEWORKS:-$PREFIX/Frameworks}
TARBALL=${QEMU_TARBALL:-/opt/local/var/macports/distfiles/qemu/qemu-11.1.3.tar.xz}
PYTHON=${QEMU_PYTHON:-/opt/local/bin/python3.14}
JOBS=${JOBS:-8}
TARGETS=${QEMU_TARGETS:-x86_64-softmmu,aarch64-softmmu}

[ -x "$PYTHON" ] || PYTHON=$(command -v python3)

if [ "${QEMU_SKIP_DEPS:-0}" != "1" ]; then
    sh "$ROOT/build-deps.sh"
fi
[ -d "$FRAMEWORKS" ]

if [ ! -f "$SRC/ui/egl-helpers.c" ]; then
    [ -f "$TARBALL" ]
    mkdir -p "$WORK"
    tar xJf "$TARBALL" -C "$WORK"
fi

if ! grep -q 'qemu_egl_init_dpy_apple' "$SRC/ui/egl-helpers.c"; then
    (cd "$SRC" && patch -p1 < "$ROOT/qemu-11.1.3-darwin-gpu-vhost.patch")
fi

mkdir -p "$BUILD" "$OUT" "$PREFIX/include" "$PREFIX/lib"
if [ ! -f "$PREFIX/lib/libfdt.a" ] && [ -d "$SRC/roms/u-boot/scripts/dtc/libfdt" ]; then
    FDT_SRC="$SRC/roms/u-boot/scripts/dtc/libfdt"
    FDT_OBJ="$BUILD/fdt-obj"
    mkdir -p "$FDT_OBJ"
    cp "$FDT_SRC/fdt.h" "$FDT_SRC/libfdt.h" "$FDT_SRC/libfdt_env.h" "$FDT_SRC/libfdt_internal.h" "$PREFIX/include/"
    for f in fdt.c fdt_addresses.c fdt_empty_tree.c fdt_overlay.c fdt_ro.c fdt_rw.c fdt_strerror.c fdt_sw.c fdt_wip.c; do
        cc -O2 -I"$PREFIX/include" -c "$FDT_SRC/$f" -o "$FDT_OBJ/${f%.c}.o"
    done
    ar rcs "$PREFIX/lib/libfdt.a" "$FDT_OBJ"/*.o
fi
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:$GFXSTREAM_PREFIX/lib/pkgconfig:/opt/local/lib/pkgconfig:/opt/local/share/pkgconfig"
export CFLAGS="-I$PREFIX/include ${CFLAGS:-}"
export LDFLAGS="-L$PREFIX/lib -Wl,-rpath,$FRAMEWORKS -Wl,-rpath,$PREFIX/lib ${LDFLAGS:-}"
export PATH="/opt/local/bin:/opt/local/sbin:$PATH"

cd "$BUILD"
"$SRC/configure" \
    --target-list="$TARGETS" \
    --enable-opengl \
    --enable-virglrenderer \
    --enable-rutabaga-gfx \
    --enable-cocoa \
    --enable-gtk \
    --disable-vte \
    --enable-sdl \
    --enable-vhost-user \
    --disable-vhost-net \
    --enable-tools \
    --disable-curses \
    --disable-capstone \
    --enable-bzip2 \
    --enable-hvf \
    --disable-curl \
    --disable-attr \
    --disable-vde \
    --disable-jack \
    --disable-brlapi \
    --disable-cap-ng \
    --disable-spice-protocol \
    --disable-spice \
    --disable-libiscsi \
    --disable-rbd \
    --disable-smartcard \
    --disable-libusb \
    --disable-usb-redir \
    --disable-seccomp \
    --enable-slirp \
    --disable-linux-aio \
    --disable-rdma \
    --disable-libssh \
    --disable-vnc \
    --enable-gnutls \
    --disable-gcrypt \
    --disable-nettle \
    --disable-numa \
    --disable-xen \
    --disable-snappy \
    --disable-lzo \
    --disable-lzfse \
    --disable-png \
    --disable-zstd \
    --disable-dbus-display \
    --enable-bochs \
    --enable-cloop \
    --enable-dmg \
    --enable-qcow1 \
    --enable-qed \
    --enable-parallels \
    --enable-vdi \
    --enable-virtfs \
    --enable-vvfat \
    --enable-fdt=system \
    --disable-fuse \
    --disable-docs \
    --python="$PYTHON" \
    ${QEMU_CONFIGURE_EXTRA:-}

ninja -C "$BUILD" -j "$JOBS" qemu-system-x86_64 qemu-system-aarch64 contrib/vhost-user-gpu/vhost-user-gpu
cp "$BUILD/qemu-system-x86_64" "$BUILD/qemu-system-aarch64" "$BUILD/contrib/vhost-user-gpu/vhost-user-gpu" "$OUT/"
mkdir -p "$BUILD/lib64/vulkan" "$OUT/lib64/vulkan"
ln -sf "$FRAMEWORKS/vulkan.1.framework/Versions/A/vulkan.1" "$BUILD/lib64/vulkan/libvulkan.dylib"
ln -sf "$FRAMEWORKS/vulkan.1.framework/Versions/A/vulkan.1" "$OUT/lib64/vulkan/libvulkan.dylib"
shasum -a 256 "$OUT/qemu-system-x86_64" "$OUT/qemu-system-aarch64" "$OUT/vhost-user-gpu"
