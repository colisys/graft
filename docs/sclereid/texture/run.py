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
src = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(dir=os.environ["COMMANDCODE_SCRATCHPAD"]) as tmp:
    root = Path(tmp)
    private = root / "private"
    private.mkdir(mode=0o700)
    public = root / "http"
    public.mkdir()
    repo = public / "x86_64"
    repo.mkdir()
    for f in cache.glob("v3.22_main_x86_64_*"):
        (repo / f.name.removeprefix("v3.22_main_x86_64_")).symlink_to(f)
    for name in ("guest.c",):
        (public / name).symlink_to(src / name)
    handler = lambda *a, **kw: http.server.SimpleHTTPRequestHandler(
        *a, directory=public, **kw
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
            "2048",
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
            "unix=on,addr=g.sock,disable-ticketing=on,gl=on",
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
                viewer_log = (private / "viewer.log").open("wb")
                viewer = subprocess.Popen(
                    [str(cache / "texture-viewer")],
                    cwd=private,
                    stdout=viewer_log,
                    stderr=subprocess.STDOUT,
                )
                send("root")
                wait(b":~#")
                send("stty -echo")
                wait(b":~#")
                send(
                    f"ip link set eth0 up && udhcpc -i eth0 -q && echo {url} >/etc/apk/repositories && apk --no-progress add gcc musl-dev mesa-dev mesa-dri-gallium libdrm-dev && echo READY"
                )
                wait(b"READY")
                send(
                    f"wget -q {url}/guest.c && gcc -Wall guest.c -I/usr/include/libdrm -ldrm -lgbm -lEGL -lGLESv2 -o guest && ./guest; echo PROBE_DONE=$?"
                )
                wait(b"PROBE_DONE=0", b"PROBE_DONE=")
                send("poweroff")
                wait(b"Power down")
                vm.wait(timeout=20)
            finally:
                if vm.poll() is None:
                    vm.kill()
                if "viewer" in locals():
                    viewer.terminate()
                    viewer.wait()
                    viewer_log.close()
                    sys.stdout.buffer.write(
                        b"\n" + (private / "viewer.log").read_bytes()
                    )
                server.shutdown()
