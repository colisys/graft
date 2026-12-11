"""Boot the existing UTM/HVF Alpine kernel with an isolated Ubuntu userspace."""

import functools
import hashlib
import http.server
import os
import selectors
import shlex
import subprocess
import sys
import threading
import time
from pathlib import Path

cache, run = (Path(arg).resolve() for arg in sys.argv[1:])
resume = os.environ.get("BENCH_REUSE_GUEST_DISK") == "1"
source = Path(__file__).resolve().parent
root = run / "http"
root.mkdir(exist_ok=True)
for name, path in {
    "ubuntu.tar.gz": run / "ubuntu-base-24.04.5-base-amd64.tar.gz",
    "guest.sh": source / "guest.sh",
    "scene.py": source / "scene.py",
}.items():
    link = root / name
    if not link.is_symlink():
        link.symlink_to(path)
    elif link.resolve() != path.resolve():
        raise ValueError(f"Unexpected symlink target: {link}")

# Publish only inputs matching the pins copied from the upstream checksum manifests.
for manifest in ("blender.sha256", "ubuntu.sha256"):
    for line in (source / "evidence" / manifest).read_text().splitlines():
        expected, name = line.split()
        if name.endswith(".dmg"):
            continue
        artifact = run / name
        with artifact.open("rb") as stream:
            actual = hashlib.file_digest(stream, "sha256").hexdigest()
        if actual != expected:
            raise ValueError(f"{name}: expected {expected}, got {actual}")
        print(f"SHA256_OK {actual} {name}", flush=True)
        if name.endswith(".tar.xz"):
            link = root / name
            if not link.is_symlink():
                link.symlink_to(artifact)
            elif link.resolve() != artifact:
                raise ValueError(f"Unexpected symlink target: {link}")
            (root / f"{name}.pin").write_text(f"{expected}  {name}\n")


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_PUT(self):
        name = self.path.lstrip("/")
        if name not in (
            "guest-4.5.17.png",
            "guest-5.3.1.png",
            "cpu-4.5.17.png",
            "guest-4.5.17.xwd",
            "guest-5.3.1.xwd",
            "guest.Xorg.txt",
        ):
            self.send_error(404)
            return
        size = int(self.headers["Content-Length"])
        if not 0 < size <= 12 * 1024**2:
            self.send_error(413)
            return
        (run / name).write_bytes(self.rfile.read(size))
        self.send_response(201)
        self.end_headers()


with http.server.ThreadingHTTPServer(
    ("127.0.0.1", 0), functools.partial(Handler, directory=root)
) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    disk = run / "ubuntu.img"
    # Refuse reuse: the guest formats this newly created disk only.
    if not resume:
        with disk.open("xb") as f:
            f.truncate(12 * 1024**3)
    elif disk.stat().st_size != 12 * 1024**3:
        raise ValueError("Not the 12 GiB replay image")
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
        "4096",
        "-kernel",
        str(cache / "vmlinuz"),
        "-initrd",
        str(cache / "initramfs"),
        "-cdrom",
        str(cache / "alpine-standard-3.22.2-x86_64.iso"),
        "-append",
        "console=ttyS0 modules=loop,squashfs,sd-mod,usb-storage",
        "-drive",
        f"file={disk},format=raw,if=virtio",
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
    print(shlex.join(cmd), flush=True)
    with (
        subprocess.Popen(
            cmd,
            cwd=run,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        ) as vm,
        selectors.DefaultSelector() as sel,
    ):
        sel.register(vm.stdout, selectors.EVENT_READ)

        def wait(marker, seconds=300):
            end = time.monotonic() + seconds
            tail = b""
            while marker not in tail:
                if not sel.select(max(0, end - time.monotonic())):
                    raise TimeoutError(marker)
                chunk = os.read(vm.stdout.fileno(), 65536)
                if not chunk:
                    raise EOFError(marker)
                sys.stdout.buffer.write(chunk)
                sys.stdout.flush()
                tail = tail[-1024:] + chunk

        def send(text):
            vm.stdin.write((text + "\n").encode())
            vm.stdin.flush()

        try:
            wait(b"login:")
            send("root")
            wait(b":~#")
            send("stty -echo")
            wait(b":~#")
            send(
                f"ip link set eth0 up && udhcpc -i eth0 -q && wget -O /root/blender.sh {url}/guest.sh && "
                f"sh /root/blender.sh {url} {int(resume)}; echo BOOTSTRAP_RC=$?"
            )
            wait(b"BOOTSTRAP_RC=", 2400)
            send("poweroff")
            wait(b"Power down")
            vm.wait(timeout=20)
        finally:
            if vm.poll() is None:
                vm.kill()
