# Guest API readback (Intel Mac / Alpine x86_64)

Only the host verifier knows the expected byte strings. The guest probes print what the APIs returned: GLES scissored clears into a 2×2 EGL pbuffer, bottom row first; Vulkan transfer clears of two 2×1 optimal-image layers, copied to a tightly packed coherent staging buffer. No window system, compositor, host rendering RPC, or physical GPU is required for the software controls.

From this directory, set `iso` to the Alpine standard 3.22.2 x86_64 ISO. These replay commands use the same machine and guest programs; read-only fw_cfg replaces the original checksum-checked HTTP transfer of the three source files. `script` records the interactive serial console on macOS.

```sh
test "$(shasum -a 256 "$iso" | awk '{print $1}')" = f6a265f0696d328c8f87814a0d6bfa362d1434e500cb80a48796b1c9d204cee0 || exit 1
w=$(mktemp -d "${COMMANDCODE_SCRATCHPAD:-${TMPDIR%/}}/pixels.XXXXXX")
for f in vmlinuz initramfs; do bsdtar -xOf "$iso" boot/$f-lts > "$w/$f" || exit 1; done
COPYFILE_DISABLE=1 tar czf "$w/probes.tgz" egl.c vk.c guest.sh
script -q "$w/serial.log" qemu-system-x86_64 -machine q35,accel=hvf -cpu host -smp 2 -m 2048 \
  -kernel "$w/vmlinuz" -initrd "$w/initramfs" -cdrom "$iso" \
  -append 'console=ttyS0 modules=loop,squashfs,sd-mod,usb-storage' \
  -vga none -device virtio-gpu-pci -display none -monitor none -serial stdio \
  -nic user,model=virtio-net-pci -no-reboot -fw_cfg name=opt/pixels,file="$w/probes.tgz"
```

At `localhost login:` enter `root`. The actual run used a host-loopback relay of the official v3.22/main HTTPS repository via QEMU user networking; APK signature verification was left on. With direct guest HTTPS access:

```sh
ip link set eth0 up; udhcpc -i eth0 -q
printf '%s\n' https://dl-cdn.alpinelinux.org/alpine/v3.22/main >/etc/apk/repositories
apk add gcc musl-dev mesa-dev mesa-dri-gallium mesa-vulkan-swrast mesa-vulkan-intel vulkan-loader-dev vulkan-headers
modprobe qemu_fw_cfg
tar xzf /sys/firmware/qemu_fw_cfg/by_name/opt/pixels/raw
sh guest.sh
poweroff
```

On the host: `python3 verify.py "$w/serial.log"`. Hardware runs use only the virtio DRI entry point / virgl on the render node and only explicitly selected non-lavapipe Vulkan manifests. Their status codes are separate from software pixel verification. Device nodes or successful HVF CPU acceleration do not prove GPU acceleration.
