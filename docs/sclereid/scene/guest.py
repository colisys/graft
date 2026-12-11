import http.server
import os
from pathlib import Path
import selectors
import subprocess
import sys
import tempfile
import threading
import time

cache = Path(sys.argv[1]).resolve()
src = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(dir=os.environ['COMMANDCODE_SCRATCHPAD']) as tmp:
    root = Path(tmp)
    repo = root / 'x86_64'
    repo.mkdir()
    for f in cache.glob('v3.22_main_x86_64_*'):
        (repo / f.name.removeprefix('v3.22_main_x86_64_')).symlink_to(f)
    for name in ('scene.h', 'gl.c'):
        (root / name).symlink_to(src / name)
    handler = lambda *a, **kw: http.server.SimpleHTTPRequestHandler(*a, directory=root, **kw)
    with http.server.ThreadingHTTPServer(('localhost', 0), handler) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f'http://10.0.2.2:{server.server_port}'
        cmd = ['qemu-system-x86_64', '-machine', 'q35,accel=hvf', '-cpu', 'host', '-smp', '2', '-m', '2048', '-kernel', str(cache/'vmlinuz'), '-initrd', str(cache/'initramfs'), '-cdrom', str(cache/'alpine-standard-3.22.2-x86_64.iso'), '-append', 'console=ttyS0 modules=loop,squashfs,sd-mod,usb-storage', '-vga', 'none', '-device', 'virtio-gpu-pci', '-display', 'none', '-monitor', 'none', '-serial', 'stdio', '-nic', 'user,model=virtio-net-pci', '-no-reboot']
        print(cmd, flush=True)
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as vm:
            try:
                sel = selectors.DefaultSelector()
                sel.register(vm.stdout, selectors.EVENT_READ)
                def wait(marker):
                    buf = b''
                    end = time.monotonic() + 240
                    while marker not in buf:
                        if not sel.select(max(0, end-time.monotonic())): raise TimeoutError(marker)
                        data = os.read(vm.stdout.fileno(), 65536)
                        if not data: raise EOFError(marker)
                        sys.stdout.buffer.write(data); sys.stdout.flush()
                        buf = buf[-1024:] + data
                def send(s):
                    vm.stdin.write((s+'\n').encode()); vm.stdin.flush()
                wait(b'login:'); send('root'); wait(b':~#'); send('stty -echo'); wait(b':~#')
                send(f'ip link set eth0 up && udhcpc -i eth0 -q && echo {url} >/etc/apk/repositories && apk --no-progress add gcc musl-dev mesa-dev mesa-dri-gallium && echo READY')
                wait(b'READY'); send(f'wget -q {url}/scene.h && wget -q {url}/gl.c && gcc -O2 gl.c -lm -lEGL -lGLESv2 -o scene && uname -a && dmesg | tail -40 && EGL_PLATFORM=surfaceless LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe ./scene; echo RESULT=$?'); wait(b'RESULT=0'); send('poweroff'); wait(b'Power down'); vm.wait(timeout=20)
            finally:
                if vm.poll() is None: vm.kill()
                server.shutdown()
