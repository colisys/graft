import sys, os, pathlib, socket, mmap, time, threading, subprocess, importlib.util

S = pathlib.Path(os.environ.get('G1_SCRATCHPAD', '/private/tmp/commandcode-501/-Users-apple-graft/3feed89f-dadd-42a6-858b-8ffe54687713/scratchpad'))
H = pathlib.Path('/Users/apple/graft/sclereid/docs/sclereid/m2')
sys.path.insert(0, str(H))
spec = importlib.util.spec_from_file_location('m2', H / 'sclereid-m2.py')
m2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m2)
from session.host import Channel, pb

work = S / 'g1/work'
iso = S / 'downloads/alpine-standard-3.22.2-x86_64.iso'
qemu = os.environ.get('SCLEREID_QEMU') or os.environ.get('GRAFT_QEMU') or '/private/tmp/g1-qemu-work/out/qemu-system-x86_64'
if not os.path.exists(qemu):
    qemu = 'qemu-system-x86_64'
backend_path = os.environ.get('VUGPU_BACKEND') or '/private/tmp/g1-qemu-work/out/vhost-user-gpu'
sock_path = os.environ.get('VUGPU_SOCKET', '/tmp/g1-vgpu3d.sock')
ram_path = os.environ.get('VUGPU_RAM', '/private/tmp/g1-vugpu-ram')
backend_log_path = os.environ.get('VUGPU_BACKEND_LOG', '/private/tmp/g1-vugpu3d-backend.log')

PREFIX = pathlib.Path(os.environ.get('G1_PREFIX', '/private/tmp/g1-gfx-prefix'))
os.environ['DYLD_FRAMEWORK_PATH'] = str(PREFIX / 'Frameworks')
os.environ.setdefault('VK_ICD_FILENAMES', str(PREFIX / 'share/vulkan/icd.d/MoltenVK_icd.json'))
os.environ.setdefault('VK_DRIVER_FILES', str(PREFIX / 'share/vulkan/icd.d/MoltenVK_icd.json'))
if not os.path.exists(ram_path) or os.path.getsize(ram_path) != 1024 * 1024 * 1024:
    with open(ram_path, 'wb') as f:
        f.truncate(1024 * 1024 * 1024)

cmd = list(m2.vm_command(work, iso, block_payload=True))
cmd[0] = qemu
di = cmd.index('-display')
cmd[di + 1] = 'none'
cmd[cmd.index('-m') + 1] = '1024M,slots=1,maxmem=2G'
mi = cmd.index('-machine')
cmd[mi + 1] = cmd[mi + 1] + ',memory-backend=ram'
cmd += ['-object', f'memory-backend-file,id=ram,size=1024M,mem-path={ram_path},share=on']
cmd += ['-vga', 'none', '-chardev', f'socket,id=vgpu,path={sock_path}', '-device', 'vhost-user-gpu-pci,chardev=vgpu', '-drive', 'if=virtio,format=raw,readonly=on,file=guest_repo.tar']
print('QEMU_CMD', ' '.join(cmd), flush=True)

try:
    os.unlink(sock_path)
except FileNotFoundError:
    pass

backend_log = open(backend_log_path, 'wb')
benv = dict(os.environ)
benv['G_MESSAGES_DEBUG'] = 'all'
benv['VIRGL_LOG_LEVEL'] = 'debug'
backend = subprocess.Popen([backend_path, '--virgl', f'--socket-path={sock_path}'], stdout=backend_log, stderr=subprocess.STDOUT, env=benv)
for _ in range(100):
    if os.path.exists(sock_path):
        break
    time.sleep(0.05)

try:
    with (work / 'region').open('wb+') as f:
        f.truncate(m2.REGION_BYTES)
        with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as region, m2.child(cmd, work) as vm:
            console = m2.Reader(vm.stdout.fileno(), None, 'guest')

            def line(t=10):
                try:
                    return console.until(b'\n', t).decode(errors='replace').rstrip()
                except Exception as e:
                    print('SERIAL_TIMEOUT/EOF', repr(e), flush=True)
                    return ''

            def until(marker, t=90):
                return console.until(marker, t)

            until(b'localhost login:', 90)
            vm.stdin.write(b'root\n')
            until(b'localhost:~# ', 10)
            vm.stdin.write(b'stty -echo\n')
            until(b'localhost:~# ', 10)

            def step(c, mark, t=60):
                vm.stdin.write(c + b' && echo ' + mark + b'\n')
                print('STEP', mark.decode(), console.until(mark + b'\r\n', t).decode(errors='replace').strip(), flush=True)
                console.until(b'localhost:~# ', 10)

            step(b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_gpu && mdev -s && apk add --no-network e2fsprogs', b'M2_MODULES_READY', 60)
            vm.stdin.write(b'ls -l /dev/dri /sys/class/drm 2>&1; echo DRI_DONE\n')
            while True:
                l = line(30)
                print('SER:', l, flush=True)
                if 'DRI_DONE' in l:
                    break
            vm.stdin.write(b'dmesg | grep -iE "virtio|drm" ; echo DMESG_DONE\n')
            while True:
                l = line(10)
                print('DIAG:', l, flush=True)
                if 'DMESG_DONE' in l:
                    break
            vm.stdin.write(b'ls -l /sys/class/drm/card0/device/ 2>&1; for f in /sys/class/drm/card0/device/features /sys/class/drm/card0/device/virtio*/features; do test -r "$f" && echo "$f: $(cat $f)"; done; echo SYS_DONE\n')
            while True:
                l = line(10)
                print('DIAG:', l, flush=True)
                if 'SYS_DONE' in l:
                    break
            step(b'mkfs.ext4 -F -b 4096 /dev/pmem0', b'M2_FORMATTED', 60)
            step(b'mount -t ext4 -o dax=always /dev/pmem0 /mnt', b'M2_MOUNTED', 60)
            step(b'modprobe virtio_blk && mdev -s && mkdir -m 700 /tmp/bridge /tmp/m2 && tar -xzf /dev/vda -C /tmp/bridge', b'GUEST_READY', 120)
            with socket.socket(socket.AF_UNIX) as port:
                port.settimeout(10)
                prev = os.getcwd()
                os.chdir(work)
                try:
                    port.connect('frames')
                finally:
                    os.chdir(prev)
                env = (b'export XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2 LD_LIBRARY_PATH=/tmp/bridge M2_DMABUF=1 M2_OUTPUT_SCALE=1 '
                       b'LIBGL_DRIVERS_PATH=/tmp/bridge/dri GBM_BACKENDS_PATH=/tmp/bridge/gbm; ')
                guest_cmd = (b'(' + env + b'set -- /dev/vport*p1; exec 3<>"$1"; /tmp/bridge/bridge shared-popup <&3 >&3 2>/tmp/bridge.log & server=$!; '
                             b'for i in 1 2 3 4 5 6; do test -S /tmp/m2/m2 && break; sleep 1; done; '
                             b'echo WAYLAND_READY; '
                             b'WAYLAND_DEBUG=client EGL_LOG_LEVEL=debug MESA_DEBUG=all LIBGL_DEBUG=verbose '
                             b'MESA_LOADER_DRIVER_OVERRIDE=virtio_gpu '
                             b'timeout 6 /tmp/bridge/weston-simple-egl >/tmp/egl.out 2>/tmp/egl.err; echo EGL_RC=$?; '
                             b'echo ===EGL_ERR===; cat /tmp/egl.err; echo ===BRIDGE_LOG===; cat /tmp/bridge.log; '
                             b'kill $server 2>/dev/null; wait $server 2>/dev/null; echo EGL_DONE)\n')
                stop = threading.Event()
                counts = {'PIXELS': 0, 'OPEN': 0, 'CLOSED': 0, 'OTHER': 0}
                errs = []

                def pump():
                    try:
                        ch = Channel(port, 1, pb.POPUP)
                        while not stop.is_set():
                            try:
                                raw = ch.until(b'\n', 1)
                            except TimeoutError:
                                continue
                            except (EOFError, OSError):
                                break
                            l = raw.decode('ascii', 'replace')
                            print('FRAME:', l, flush=True)
                            parts = l.split()
                            if parts and parts[0] == 'PIXELS':
                                counts['PIXELS'] += 1
                                ch.send('surfaceAck', surface=int(parts[1]), sequence=int(parts[2]))
                            elif parts:
                                counts[parts[0]] = counts.get(parts[0], 0) + 1
                    except Exception as e:
                        errs.append(repr(e))

                t = threading.Thread(target=pump, daemon=True)
                t.start()
                vm.stdin.write(guest_cmd)
                end = time.time() + 75
                while time.time() < end:
                    try:
                        l = line(2)
                    except Exception:
                        break
                    if l:
                        print('SER:', l, flush=True)
                    if 'EGL_DONE' in l:
                        break
                stop.set()
                print('COUNTS', counts, 'PUMP_ERRS', errs, flush=True)
                try:
                    vm.stdin.write(b'poweroff\n')
                    vm.wait(timeout=15)
                except Exception as e:
                    print('poweroff err', e)
finally:
    try:
        backend.terminate()
        backend.wait(timeout=5)
    except Exception as e:
        print('backend term err', e)
    backend_log.close()
