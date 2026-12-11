import http.server
import os
import selectors
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

cache = Path(sys.argv[1]).resolve()
src = Path(__file__).resolve().parents[2] / "scene"
with tempfile.TemporaryDirectory(dir=os.environ["COMMANDCODE_SCRATCHPAD"]) as tmp:
    root = Path(tmp) / "http"
    root.mkdir()
    repo = root / "x86_64"
    repo.mkdir()
    for f in cache.glob("v3.22_main_x86_64_*"):
        (repo / f.name.removeprefix("v3.22_main_x86_64_")).symlink_to(f)
    for name in ("scene.h", "gl.c"):
        (root / name).symlink_to(src / name)
    (root / "frame-client.c").symlink_to(
        Path(__file__).resolve().parents[1] / "frame-client.c"
    )
    (root / "dax-client.c").symlink_to(
        Path(__file__).resolve().with_name("dax-client.c")
    )
    private = Path(tmp) / "private"
    private.mkdir()
    region = private / "region"
    with region.open("xb") as f:
        f.truncate(32 << 20)
    handler = lambda *a, **kw: http.server.SimpleHTTPRequestHandler(
        *a, directory=root, **kw
    )
    with http.server.ThreadingHTTPServer(("localhost", 0), handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://10.0.2.2:{server.server_port}"
        cmd = [
            str(cache / "vm-launch/qemu"),
            "-machine",
            "q35,accel=hvf",
            "-cpu",
            "host",
            "-smp",
            "2",
            "-m",
            "2048M,slots=1,maxmem=3G",
            "-object",
            "memory-backend-file,id=r,size=32M,mem-path=region,share=on",
            "-device",
            "virtio-pmem-pci,memdev=r",
            "-kernel",
            str(cache / "vmlinuz"),
            "-initrd",
            str(cache / "initramfs"),
            "-cdrom",
            str(cache / "alpine-standard-3.22.2-x86_64.iso"),
            "-append",
            "console=ttyS0 modules=loop,squashfs,sd-mod,usb-storage",
            "-vga",
            "none",
            "-device",
            "virtio-vga-gl",
            "-spice",
            "unix=on,addr=guest.sock,disable-ticketing=on,gl=on",
            "-display",
            "none",
            "-monitor",
            "none",
            "-serial",
            "stdio",
            "-nic",
            "user,model=virtio-net-pci",
            "-no-reboot",
        ]
        print(cmd, flush=True)
        with subprocess.Popen(
            cmd,
            cwd=private,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        ) as vm:
            try:
                sel = selectors.DefaultSelector()
                sel.register(vm.stdout, selectors.EVENT_READ)

                def wait(marker, failure=None):
                    buf = b""
                    end = time.monotonic() + 360
                    while marker not in buf:
                        if not sel.select(max(0, end - time.monotonic())):
                            raise TimeoutError(marker)
                        data = os.read(vm.stdout.fileno(), 65536)
                        if not data:
                            raise EOFError(marker)
                        sys.stdout.buffer.write(data)
                        sys.stdout.flush()
                        buf = buf[-1024:] + data
                        if (
                            failure
                            and failure in buf
                            and b"\n" in buf.split(failure, 1)[1]
                            and marker not in buf
                        ):
                            raise RuntimeError(buf[-512:])

                def send(s):
                    vm.stdin.write((s + "\n").encode())
                    vm.stdin.flush()

                wait(b"login:")
                send("root")
                wait(b":~#")
                send("stty -echo")
                wait(b":~#")
                send(
                    'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && mdev -s && apk add --no-network e2fsprogs && set -- /dev/pmem* && test "$#:$1" = 1:/dev/pmem0 && test -b /dev/pmem0 && test "$(cat /sys/block/pmem0/size)" = 65536 && readlink -f /sys/block/pmem0/device && dd if=/dev/pmem0 of=/tmp/blank bs=1048576 count=32 && test "$(wc -c </tmp/blank)" -eq 33554432 && dd if=/dev/zero of=/tmp/zeros bs=1048576 count=32 && cmp /tmp/blank /tmp/zeros && rm /tmp/blank /tmp/zeros && mkfs.ext4 -b 4096 /dev/pmem0 && mount -t ext4 -o dax=always /dev/pmem0 /mnt && mount | grep "^/dev/pmem0 on /mnt .*dax=always" && echo MOUNT_OK || echo MOUNT_FAIL'
                )
                wait(b"MOUNT_OK", b"MOUNT_FAIL")
                send(
                    f"ip link set eth0 up && udhcpc -i eth0 -q && echo {url} >/etc/apk/repositories && apk --no-progress add gcc musl-dev linux-headers mesa-dev mesa-dri-gallium && echo READY"
                )
                wait(b"READY")
                send(
                    f'wget -q {url}/scene.h && wget -q {url}/gl.c && wget -q {url}/frame-client.c && sha256sum scene.h gl.c && gcc -O2 gl.c -lm -lEGL -lGLESv2 -o scene && sed "s/generate();GLuint/return 0;GLuint/" gl.c > identify.c && gcc -O2 identify.c -lm -lEGL -lGLESv2 -o identify && echo BUILT'
                )
                wait(b"BUILT")
                send(
                    'for p in drm surfaceless; do export EGL_PLATFORM=$p GALLIUM_DRIVER=virgl; r=$(./identify 2>&1); echo "$p $r"; case "$r" in *llvmpipe*|*softpipe*|*SwiftShader*) continue;; *virgl*Intel*4000*) echo $p > hw-platform; break;; esac; done; echo IDENTIFIED'
                )
                wait(b"IDENTIFIED")
                send("test -s hw-platform && echo HARDWARE_OK || echo NOT_HARDWARE")
                wait(b"HARDWARE_OK", b"NOT_HARDWARE")
                active = subprocess.run(
                    ["pgrep", "-x", "scene-window|scene-metal|scene-gl"],
                    capture_output=True,
                    check=False,
                )
                assert active.returncode == 1, active.stdout
                assert "image width=512" in (cache / "scene-window.log").read_text()
                send(
                    f'wget -q {url}/dax-client.c && mkdir tx && cp dax-client.c frame-client.c gl.c tx && (echo "#pragma once"; cat scene.h)>tx/scene.h && gcc -O2 tx/frame-client.c -lm -lEGL -lGLESv2 -o tcp && gcc -O2 tx/dax-client.c -lm -lEGL -lGLESv2 -o dax && echo CLIENTS_OK || echo BUILD_FAIL'
                )
                wait(b"CLIENTS_OK", b"BUILD_FAIL")
                for mode in ("tcp", "dax"):
                    logpath = Path(sys.argv[2]).resolve() / f"{mode}-window.txt"
                    with (
                        logpath.open("x") as log,
                        subprocess.Popen(
                            [str(Path(sys.argv[2]).resolve() / f"{mode}-server")],
                            stdout=log,
                            stderr=subprocess.STDOUT,
                            env={**os.environ, "REGION": str(region)},
                        ) as endpoint,
                    ):
                        try:
                            for _ in range(100):
                                text = logpath.read_text()
                                if "PORT=" in text:
                                    break
                                time.sleep(0.1)
                            port = int(text.split("PORT=")[1].splitlines()[0])
                            print(f"ARM={mode}", flush=True)
                            send(
                                f"EGL_PLATFORM=$(cat hw-platform) GALLIUM_DRIVER=virgl FRAME_PORT={port} ./{mode}; echo FRAMES_RC=$?"
                            )
                            wait(b"FRAMES_RC=0", b"FRAMES_RC=")
                            assert endpoint.wait(timeout=10) == 0
                        finally:
                            if endpoint.poll() is None:
                                endpoint.kill()
                send("umount /mnt && echo UNMOUNT_OK")
                wait(b"UNMOUNT_OK")
                send("poweroff")
                wait(b"Power down")
                vm.wait(timeout=20)
            finally:
                if vm.poll() is None:
                    vm.kill()
                server.shutdown()
