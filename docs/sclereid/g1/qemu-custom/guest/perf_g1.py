import argparse
import importlib.util
import mmap
import os
import pathlib
import socket
import subprocess
import sys
import threading
import time

S = pathlib.Path(os.environ.get(
    'G1_SCRATCHPAD',
    '/private/tmp/commandcode-501/-Users-apple-graft/3feed89f-dadd-42a6-858b-8ffe54687713/scratchpad'))
H = pathlib.Path('/Users/apple/graft/sclereid/docs/sclereid/m2')
sys.path.insert(0, str(H))
spec = importlib.util.spec_from_file_location('m2', H / 'sclereid-m2.py')
m2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m2)
from session.host import Channel, pb

PREFIX = pathlib.Path(os.environ.get('G1_PREFIX', '/private/tmp/g1-gfx-prefix'))
WORK = S / 'g1/work'
ISO = S / 'downloads/alpine-standard-3.22.2-x86_64.iso'
QEMU = os.environ.get('SCLEREID_QEMU') or os.environ.get('GRAFT_QEMU') or '/private/tmp/g1-qemu-work/out/qemu-system-x86_64'
if not os.path.exists(QEMU):
    QEMU = 'qemu-system-x86_64'
BACKEND = os.environ.get('VUGPU_BACKEND') or '/private/tmp/g1-qemu-work/out/vhost-user-gpu'


def cpu_seconds(pid):
    if pid is None:
        return None
    try:
        out = subprocess.check_output(
            ['ps', '-o', 'cputime=', '-p', str(pid)],
            text=True, stderr=subprocess.DEVNULL).strip()
    except Exception:
        return None
    if not out:
        return None
    parts = out.split(':')
    try:
        if len(parts) == 2:
            return int(parts[0]) * 60 + float(parts[1])
        if len(parts) == 3:
            return int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
    except ValueError:
        return None
    return None


def percentile(values, p):
    if not values:
        return 0.0
    values = sorted(values)
    index = max(0, min(len(values) - 1, round(p * (len(values) - 1))))
    return values[index]


def host_cpu_summary(pids, before, after, wall):
    parts = []
    total = 0.0
    for name, pid in pids:
        start = before.get(pid)
        end = after.get(pid)
        if start is None or end is None:
            continue
        used = max(0.0, end - start)
        total += used
        parts.append(f'{name}_cpu_s={used:.3f} {name}_cpu_pct={100.0 * used / wall:.1f}')
    if parts:
        print('HOST_CPU', ' '.join(parts) + f' total_cpu_s={total:.3f} total_cpu_pct={100.0 * total / wall:.1f}',
              flush=True)


def guest_env(mode, work, iso, display, device, memory='1024M,slots=1,maxmem=2G', payload=None,
              extra=None, host_env=None, log_path=None):
    cmd = list(m2.vm_command(work, iso, block_payload=True))
    cmd[0] = QEMU
    di = cmd.index('-display')
    cmd[di + 1] = display
    cmd[cmd.index('-m') + 1] = memory
    if extra:
        cmd += extra
    if payload:
        cmd += ['-drive', 'if=virtio,format=raw,readonly=on,file=' + str(payload)]
    env = os.environ.copy()
    env['DYLD_FRAMEWORK_PATH'] = str(PREFIX / 'Frameworks')
    env.setdefault('VK_ICD_FILENAMES', str(PREFIX / 'share/vulkan/icd.d/MoltenVK_icd.json'))
    env.setdefault('VK_DRIVER_FILES', str(PREFIX / 'share/vulkan/icd.d/MoltenVK_icd.json'))
    if host_env:
        env.update(host_env)
    log = open(log_path, 'wb') if log_path else None
    return cmd, env, log


def wait_login(vm, console):
    console.until(b'localhost login:', 90)
    vm.stdin.write(b'root\n')
    console.until(b'localhost:~# ', 10)
    vm.stdin.write(b'stty -echo\n')
    console.until(b'localhost:~# ', 10)


def guest_step(vm, console, command, marker, timeout=120):
    vm.stdin.write(command + b' && echo ' + marker + b'\n')
    console.until(marker + b'\r\n', timeout)
    console.until(b'localhost:~# ', 15)


def line_reader(console, timeout=3):
    try:
        return console.until(b'\n', timeout).decode(errors='replace').rstrip()
    except Exception:
        return ''


def run_egl(mode, seconds, payload):
    work = WORK
    if mode == 'virgl':
        extra = ['-vga', 'none', '-device', 'virtio-gpu-gl-pci']
        display = 'egl-headless'
        sock_path = None
        backend = None
        backend_log = None
    else:
        sock_path = os.environ.get('VUGPU_SOCKET', '/tmp/g1-perf-vgpu.sock')
        ram_path = os.environ.get('VUGPU_RAM', '/private/tmp/g1-perf-vugpu-ram')
        backend_log_path = os.environ.get('VUGPU_BACKEND_LOG', '/private/tmp/g1-perf-vgpu-backend.log')
        if not os.path.exists(ram_path) or os.path.getsize(ram_path) != 1024 * 1024 * 1024:
            with open(ram_path, 'wb') as f:
                f.truncate(1024 * 1024 * 1024)
        extra = ['-object', f'memory-backend-file,id=ram,size=1024M,mem-path={ram_path},share=on',
                 '-vga', 'none', '-chardev', f'socket,id=vgpu,path={sock_path}',
                 '-device', 'vhost-user-gpu-pci,chardev=vgpu']
        display = 'none'
        try:
            os.unlink(sock_path)
        except FileNotFoundError:
            pass
        benv = os.environ.copy()
        benv['G_MESSAGES_DEBUG'] = 'all'
        benv['VIRGL_LOG_LEVEL'] = 'debug'
        backend_log = open(backend_log_path, 'wb')
        backend = subprocess.Popen(
            [BACKEND, '--virgl', f'--socket-path={sock_path}'],
            stdout=backend_log, stderr=subprocess.STDOUT, env=benv)
        for _ in range(100):
            if os.path.exists(sock_path):
                break
            time.sleep(0.05)

    cmd, env, qemu_log = guest_env(
        mode, work, ISO, display, '', payload=payload, extra=extra,
        log_path=f'/private/tmp/g1-perf-{mode}-qemu.log')
    if mode == 'vhost':
        # m2.vm_command already has -machine q35,accel=hvf; replace it instead of duplicating.
        idx = cmd.index('-machine')
        cmd = cmd[:idx] + ['-machine', 'q35,accel=hvf,memory-backend=ram'] + cmd[idx + 2:]
    print('QEMU_CMD', ' '.join(cmd), flush=True)
    try:
        with (work / 'region').open('wb+') as f:
            f.truncate(m2.REGION_BYTES)
            with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as region, m2.child(cmd, work, env=env, stderr=qemu_log) as vm:
                console = m2.Reader(vm.stdout.fileno(), None, 'guest')
                wait_login(vm, console)
                guest_step(vm, console,
                           b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_gpu && mdev -s && apk add --no-network e2fsprogs',
                           b'M2_MODULES_READY', 60)
                vm.stdin.write(b'echo ===FEATURES===; cat /sys/class/drm/card0/device/features 2>/dev/null; echo ===DMESG===; dmesg | grep -iE "virtio_gpu|virgl|drm" | tail -20; echo DIAG_DONE\n')
                while True:
                    l = line_reader(console, 10)
                    if l:
                        print('DIAG:', l, flush=True)
                    if 'DIAG_DONE' in l:
                        break
                guest_step(vm, console, b'mkfs.ext4 -F -b 4096 /dev/pmem0', b'M2_FORMATTED', 60)
                guest_step(vm, console, b'mount -t ext4 -o dax=always /dev/pmem0 /mnt', b'M2_MOUNTED', 60)
                guest_step(vm, console,
                           b'modprobe virtio_blk && mdev -s && mkdir -m 700 /tmp/bridge /tmp/m2 && tar -xzf /dev/vda -C /tmp/bridge',
                           b'GUEST_READY', 120)
                with socket.socket(socket.AF_UNIX) as port:
                    port.settimeout(10)
                    prev = os.getcwd()
                    os.chdir(work)
                    try:
                        port.connect('frames')
                    finally:
                        os.chdir(prev)
                    guest_cmd = (
                        b'(export XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2 LD_LIBRARY_PATH=/tmp/bridge M2_DMABUF=1 M2_OUTPUT_SCALE=1 '
                        b'LIBGL_DRIVERS_PATH=/tmp/bridge/dri GBM_BACKENDS_PATH=/tmp/bridge/gbm; '
                        b'set -- /dev/vport*p1; exec 3<>"$1"; /tmp/bridge/bridge shared-popup <&3 >&3 2>/tmp/bridge.log & server=$!; '
                        b'for i in 1 2 3 4 5 6; do test -S /tmp/m2/m2 && break; sleep 1; done; '
                        b'WAYLAND_DEBUG=client EGL_LOG_LEVEL=debug MESA_DEBUG=all LIBGL_DEBUG=verbose '
                        b'MESA_LOADER_DRIVER_OVERRIDE=virtio_gpu '
                        b'echo RENDER_START; '
                        + f'timeout {seconds} /tmp/bridge/weston-simple-egl >/tmp/egl.out 2>/tmp/egl.err; echo RENDER_DONE; echo EGL_RC=$?; '.encode() +
                        b'echo ===EGL_ERR===; cat /tmp/egl.err; echo ===BRIDGE_LOG===; cat /tmp/bridge.log; '
                        b'kill $server 2>/dev/null; wait $server 2>/dev/null; echo EGL_DONE)\n')
                    stop = threading.Event()
                    counts = {'PIXELS': 0, 'OPEN': 0, 'CLOSED': 0, 'OTHER': 0}
                    frame_times = []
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
                                parts = l.split()
                                if parts and parts[0] == 'PIXELS':
                                    counts['PIXELS'] += 1
                                    frame_times.append(time.monotonic())
                                    ch.send('surfaceAck', surface=int(parts[1]), sequence=int(parts[2]))
                                elif parts:
                                    counts[parts[0]] = counts.get(parts[0], 0) + 1
                        except Exception as e:
                            errs.append(repr(e))

                    pids = [('qemu', vm.pid)]
                    if backend is not None:
                        pids.append(('backend', backend.pid))
                    before = {pid: cpu_seconds(pid) for _, pid in pids}
                    render_before = None
                    render_after = None
                    render_t0 = None
                    render_wall = None
                    t = threading.Thread(target=pump, daemon=True)
                    t.start()
                    t0 = time.monotonic()
                    vm.stdin.write(guest_cmd)
                    end = time.monotonic() + 90
                    while time.monotonic() < end:
                        l = line_reader(console, 2)
                        if l:
                            if not l.startswith('M2_DMABUF DAX_'):
                                print('SER:', l, flush=True)
                            if 'RENDER_START' in l:
                                render_t0 = time.monotonic()
                                render_before = {pid: cpu_seconds(pid) for _, pid in pids}
                            if 'RENDER_DONE' in l:
                                render_wall = time.monotonic() - render_t0 if render_t0 else None
                                render_after = {pid: cpu_seconds(pid) for _, pid in pids}
                        if 'EGL_DONE' in l:
                            break
                    wall = time.monotonic() - t0
                    stop.set()
                    after = {pid: cpu_seconds(pid) for _, pid in pids}
                    print('COUNTS', counts, 'PUMP_ERRS', errs, flush=True)
                    intervals = [(b - a) * 1000.0 for a, b in zip(frame_times, frame_times[1:])]
                    elapsed = (frame_times[-1] - frame_times[0]) if len(frame_times) > 1 else wall
                    fps = (len(frame_times) - 1) / elapsed if len(frame_times) > 1 and elapsed > 0 else 0.0
                    cpu_wall = render_wall if render_wall and render_before and render_after else wall
                    cpu_before = render_before if render_before else before
                    cpu_after = render_after if render_after else after
                    print(f'EGL_PERF mode={mode} seconds={seconds} frames={counts["PIXELS"]} '
                          f'fps={fps:.2f} p50_ms={percentile(intervals, 0.50):.2f} '
                          f'p95_ms={percentile(intervals, 0.95):.2f} p99_ms={percentile(intervals, 0.99):.2f} '
                          f'max_ms={percentile(intervals, 1.0):.2f} wall_s={wall:.3f} render_wall_s={cpu_wall:.3f}', flush=True)
                    host_cpu_summary(pids, cpu_before, cpu_after, cpu_wall)
                    try:
                        vm.stdin.write(b'poweroff -f\n')
                        vm.wait(timeout=5)
                    except Exception as e:
                        print('poweroff err', e, flush=True)
                        vm.kill()
    finally:
        if qemu_log:
            qemu_log.close()
        if backend is not None:
            try:
                backend.terminate()
                backend.wait(timeout=5)
            except Exception as e:
                print('backend term err', e, flush=True)
        if backend_log is not None:
            backend_log.close()


def run_vulkan(mode, iters, payload):
    work = WORK
    if mode == 'venus':
        device = 'virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,max_hostmem=512M'
        icd = 'virtio_icd.x86_64.json'
        probe = '/tmp/bridge/venus_probe'
        marker = 'VENUS_BENCH_DONE'
        bench_key = 'VENUS_BENCH'
    else:
        device = 'virtio-gpu-rutabaga-pci,gfxstream-vulkan=on,blob=on,hostmem=256M,max_hostmem=512M'
        icd = 'gfxstream_icd.json'
        probe = '/tmp/bridge/gfxstream_probe'
        marker = 'GFXSTREAM_BENCH_DONE'
        bench_key = 'GFXSTREAM_GUEST_BENCH'
    extra = ['-vga', 'none', '-device', device]
    cmd, env, qemu_log = guest_env(mode, work, ISO, 'egl-headless', device, payload=payload,
                                   extra=extra, log_path=f'/private/tmp/g1-perf-{mode}-qemu.log')
    print('QEMU_CMD', ' '.join(cmd), flush=True)
    try:
        with (work / 'region').open('wb+') as f:
            f.truncate(m2.REGION_BYTES)
            with mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as region, m2.child(cmd, work, env=env, stderr=qemu_log) as vm:
                console = m2.Reader(vm.stdout.fileno(), None, 'guest')
                wait_login(vm, console)
                guest_step(vm, console,
                           b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_gpu && mdev -s',
                           b'MOD_OK', 60)
                vm.stdin.write(b'echo ===DRI===; ls -l /dev/dri; echo ===FEATURES===; cat /sys/class/drm/card0/device/features 2>/dev/null; echo ===DMESG===; dmesg | grep -iE "virtio_gpu|venus|virgl|gfxstream|rutabaga|drm" | tail -25; echo DIAG_DONE\n')
                while True:
                    l = line_reader(console, 10)
                    if l:
                        print('DIAG:', l, flush=True)
                    if 'DIAG_DONE' in l:
                        break
                guest_step(vm, console,
                           b'modprobe virtio_blk && mdev -s && mkdir -m 700 /tmp/bridge && tar -xzf /dev/vda -C /tmp/bridge',
                           b'EXTRACT_OK', 120)
                envcmd = (
                    b'export LD_LIBRARY_PATH=/tmp/bridge VK_ICD_FILENAMES=/tmp/bridge/' + icd.encode() +
                    b' VK_DRIVER_FILES=/tmp/bridge/' + icd.encode() +
                    b' VK_LOADER_DEBUG=error MESA_DEBUG=all LIBGL_DEBUG=verbose; ')
                guest_cmd = (b'(' + envcmd +
                             b'timeout 180 ' + probe.encode() + f' {iters}'.encode() +
                             b' 2>&1; echo BENCH_RC=$?; echo ' + marker.encode() + b')\n')
                pids = [('qemu', vm.pid)]
                before = {pid: cpu_seconds(pid) for _, pid in pids}
                t0 = time.monotonic()
                vm.stdin.write(guest_cmd)
                bench_line = ''
                end = time.monotonic() + 200
                while time.monotonic() < end:
                    l = line_reader(console, 2)
                    if l:
                        print('OUT:', l, flush=True)
                        if l.startswith(bench_key + ' '):
                            bench_line = l
                    if marker in l:
                        break
                wall = time.monotonic() - t0
                after = {pid: cpu_seconds(pid) for _, pid in pids}
                print(f'VULKAN_PERF mode={mode} iters={iters} wall_s={wall:.3f} line={bench_line or "MISSING"}', flush=True)
                host_cpu_summary([('qemu', vm.pid)], before, after, wall)
                try:
                    vm.stdin.write(b'poweroff -f\n')
                    vm.wait(timeout=5)
                except Exception as e:
                    print('poweroff err', e, flush=True)
                    vm.kill()
    finally:
        if qemu_log:
            qemu_log.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('mode', choices=['virgl', 'vhost', 'venus', 'gfxstream'])
    ap.add_argument('--seconds', type=int, default=8)
    ap.add_argument('--iters', type=int, default=1000)
    args = ap.parse_args()
    if args.mode in ('virgl', 'vhost'):
        run_egl(args.mode, args.seconds, WORK / 'guest_repo.tar')
    elif args.mode == 'venus':
        run_vulkan('venus', args.iters, WORK / 'guest_venus.tar')
    else:
        run_vulkan('gfxstream', args.iters, WORK / 'guest_gfxstream.tar')


if __name__ == '__main__':
    main()
