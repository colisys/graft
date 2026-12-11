#!/bin/sh
set -eu
cc -Wall -Wextra egl.c -o egl -lEGL -lGLESv2 -lgbm
cc -Wall -Wextra vk.c -o vk -lvulkan
uname -r; apk list --installed mesa-dri-gallium mesa-vulkan-swrast vulkan-loader
ls -l /dev/dri; dmesg | sed -n '/\[drm\].*\(virgl\|cap sets\)/p'
LIBGL_ALWAYS_SOFTWARE=1 ./egl
set -- /usr/share/vulkan/icd.d/lvp_icd*.json; test -f "$1"
VK_DRIVER_FILES="$1" ./vk
mkdir -p /tmp/virtio-only
ln -sf /usr/lib/dri/virtio_gpu_dri.so /tmp/virtio-only/virtio_gpu_dri.so
test -e /tmp/virtio-only/virtio_gpu_dri.so
rc=0; LIBGL_DRIVERS_PATH=/tmp/virtio-only MESA_LOADER_DRIVER_OVERRIDE=virtio_gpu GALLIUM_DRIVER=virgl ./egl gbm || rc=$?; echo "EGL_VIRGL_RC=$rc"
ls /usr/share/vulkan/icd.d
# Test real hardware ICDs only; never search the default directory or include lvp.
files=''; for f in /usr/share/vulkan/icd.d/*.json; do case "${f##*/}" in intel*|virtio*|venus*) files="${files:+$files:}$f";; esac; done
test -n "$files"; echo "hardware ICDs: $files"
rc=0; VK_DRIVER_FILES="$files" ./vk hardware || rc=$?; echo "VK_HARDWARE_RC=$rc"
