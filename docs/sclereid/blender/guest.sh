#!/bin/sh
set -eu
url=$1
resume=$2
root=/mnt/blender
# Only the fresh single virtio disk created by guest.py is eligible.
set -- /sys/block/vd*
[ "$#" -eq 1 ] && [ "$1" = /sys/block/vda ]
[ "$(cat "$1/size")" = 25165824 ]
modprobe ext4
if [ "$resume" = 0 ]; then
dd if=/dev/vda of=/tmp/blank-disk-head bs=4096 count=1
dd if=/dev/zero of=/tmp/blank-reference bs=4096 count=1
cmp /tmp/blank-disk-head /tmp/blank-reference
apk add --no-network e2fsprogs
mkfs.ext4 -q /dev/vda
fi
mkdir -p "$root"
mount -t ext4 /dev/vda "$root"
if [ "$resume" = 0 ]; then
wget -qO /tmp/ubuntu.tar.gz "$url/ubuntu.tar.gz"
tar -xzf /tmp/ubuntu.tar.gz -C "$root"
fi
for fs in dev proc sys; do mount --bind "/$fs" "$root/$fs"; done
mount -t devpts devpts "$root/dev/pts"
cp /etc/resolv.conf "$root/etc/resolv.conf"
wget -qO "$root/root/scene.py" "$url/scene.py"
export url resume
chroot "$root" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
    LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive URL="$url" RESUME="$resume" /bin/bash <<'BASH'
set -eu
cat /etc/os-release
uname -m
getconf GNU_LIBC_VERSION
awk '/^flags/ {print; exit}' /proc/cpuinfo
# Package signatures are validated by apt with the Ubuntu archive keyring.
if [ "$RESUME" = 0 ]; then
apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=20 update
apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=20 install -y --no-install-recommends \
    ca-certificates curl xserver-xorg-core x11-utils x11-xserver-utils x11-apps mesa-utils \
    libgl1-mesa-dri libglx-mesa0 libegl-mesa0 libxkbcommon0 libxkbcommon-x11-0 \
    libxi6 libxfixes3 libxrender1 libxxf86vm1 libsm6 libwayland-client0 \
    libdecor-0-0 libpulse0 libjack-jackd2-0 xfonts-base xz-utils
fi
mkdir -p /run/user/0 /tmp/.X11-unix
chmod 700 /run/user/0
chmod 1777 /tmp/.X11-unix
export DISPLAY=:0 XDG_RUNTIME_DIR=/run/user/0
# Avoid the default modesetting/glamor startup stall; keep actual KMS scanout.
cat > /root/modesetting.conf <<'XORG'
Section "Device"
    Identifier "VirtIO"
    Driver "modesetting"
    Option "AccelMethod" "none"
EndSection
XORG
Xorg :0 -config /root/modesetting.conf -nolisten tcp -noreset -verbose 3 -logfile /root/Xorg.txt >/root/xserver.txt 2>&1 &
xpid=$!
stop_display() {
    kill "$xpid" 2>/dev/null || true
    wait "$xpid" 2>/dev/null || true
}
trap stop_display EXIT
ready() {
    for i in $(seq 1 8); do
        timeout -k 2 3 xdpyinfo >/dev/null 2>&1 && return 0
        sleep 1
    done
    return 1
}
if ready; then
    echo DISPLAY_SERVER=KMS_XORG
else
    cat /root/xserver.txt
    echo DISPLAY_SERVER=XVFB_FALLBACK
    apt-get -o Acquire::Retries=2 -o Acquire::http::Timeout=20 install -y --no-install-recommends xvfb
    export DISPLAY=:1
    Xvfb :1 -screen 0 1280x800x24 -nolisten tcp -noreset >/root/xvfb.txt 2>&1 &
    xpid=$!
    ready || cat /root/xvfb.txt
fi
cat /root/xserver.txt
timeout -k 2 6 xrandr || true
curl --max-time 15 -fsS -T /root/Xorg.txt "$URL/guest.Xorg.txt" || true
ls -l /dev/dri || true
timeout -k 2 20 env LIBGL_ALWAYS_SOFTWARE=1 glxinfo -B || true
for v in 5.3.1 4.5.17; do
    f=blender-$v-linux-x64.tar.xz
    cd /root
    curl -fsS "$URL/$f.pin" -o "$f.pin"
    [ -s "$f" ] || curl --retry 2 -fsSLO "$URL/$f"
    sha256sum -c "$f.pin"
    [ -x "blender-$v-linux-x64/blender" ] || tar -xf "$f"
    b=/root/blender-$v-linux-x64/blender
    ldd "$b" | awk '/not found/'
    set +e
    timeout -k 5 75 "$b" --version; echo "VERSION_RC $v $?"
    export LIBGL_ALWAYS_SOFTWARE=1 BENCH_EXTERNAL_CAPTURE=1
    export BLENDER_USER_RESOURCES=/root/profile-external-$v
    export BENCH_OUTPUT=/root/guest-$v.png BENCH_MODE=gui
    log=/root/gui-$v.txt
    rm -f "$BENCH_OUTPUT"
    echo "GUI_START $v external"
    timeout -k 5 200 "$b" --factory-startup --disable-autoexec --debug-gpu \
        --python-exit-code 22 --python /root/scene.py >"$log" 2>&1 &
    bpid=$!
    for i in $(seq 1 90); do
        grep -q XWD_CAPTURE_READY "$log" && break
        kill -0 "$bpid" 2>/dev/null || break
        sleep 2
    done
    cat "$log"
    timeout -k 2 5 xwininfo -root -tree || true
    timeout -k 2 10 xwd -root -silent -out "/root/guest-$v.xwd" && \
        curl -fsS -T "/root/guest-$v.xwd" "$URL/guest-$v.xwd"
    if [ -s "$BENCH_OUTPUT" ]; then curl -fsS -T "$BENCH_OUTPUT" "$URL/guest-$v.png"; fi
    kill "$bpid" 2>/dev/null || true
    wait "$bpid"; echo "GUI_RC $v external $?"
    unset BENCH_EXTERNAL_CAPTURE
    unset LIBGL_ALWAYS_SOFTWARE
    if [ "$v" = 4.5.17 ]; then
        BENCH_MODE=cpu BENCH_OUTPUT=/root/cpu-$v.png timeout -k 5 180 "$b" --background \
            --factory-startup --disable-autoexec --threads 2 --python-exit-code 22 --python /root/scene.py
        echo "CPU_RC $v $?"
        if [ -s /root/cpu-$v.png ]; then curl -fsS -T /root/cpu-$v.png "$URL/cpu-$v.png"; fi
    fi
    set -e
done
# Perform hardware identification last, separately from the software GUI.
timeout -k 3 25 env EGL_PLATFORM=surfaceless GALLIUM_DRIVER=virgl eglinfo -B || true
BASH
umount "$root/dev/pts" "$root/sys" "$root/proc" "$root/dev" "$root"
echo BLENDER_GUEST_DONE
