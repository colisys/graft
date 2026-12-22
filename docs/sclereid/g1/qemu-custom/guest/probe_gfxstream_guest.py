import os
import pathlib
import sys
import time
import importlib.util
import subprocess

S = pathlib.Path(os.environ.get('G1_SCRATCHPAD', '/private/tmp/commandcode-501/-Users-apple-graft/3feed89f-dadd-42a6-858b-8ffe54687713/scratchpad'))
H = pathlib.Path('/Users/apple/graft/sclereid/docs/sclereid/m2')
sys.path.insert(0, str(H))
spec = importlib.util.spec_from_file_location('m2', H / 'sclereid-m2.py')
m2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m2)

PREFIX = pathlib.Path(os.environ.get('G1_PREFIX', '/private/tmp/g1-gfx-prefix'))
work = S / 'g1/work'
iso = S / 'downloads/alpine-standard-3.22.2-x86_64.iso'
payload = pathlib.Path(os.environ.get('G1_GFXSTREAM_PAYLOAD', '/private/tmp/commandcode-501/-Users-apple-graft/3feed89f-dadd-42a6-858b-8ffe54687713/scratchpad/g1/work/guest_gfxstream.tar'))
qemu = os.environ.get('SCLEREID_QEMU') or os.environ.get('GRAFT_QEMU') or '/private/tmp/g1-qemu-work/out/qemu-system-x86_64'
if not os.path.exists(qemu):
    qemu = 'qemu-system-x86_64'

env = os.environ.copy()
env.setdefault('DYLD_FRAMEWORK_PATH', str(PREFIX / 'Frameworks'))
env.setdefault('VK_ICD_FILENAMES', str(PREFIX / 'share/vulkan/icd.d/MoltenVK_icd.json'))
env.setdefault('VK_DRIVER_FILES', str(PREFIX / 'share/vulkan/icd.d/MoltenVK_icd.json'))

cmd = list(m2.vm_command(work, iso, block_payload=True))
cmd[0] = qemu
di = cmd.index('-display')
cmd[di + 1] = 'egl-headless'
cmd[cmd.index('-m') + 1] = '1024M,slots=1,maxmem=2G'
device = os.environ.get('G1_GFXSTREAM_DEVICE', 'virtio-gpu-rutabaga-pci,gfxstream-vulkan=on,blob=on,hostmem=256M,max_hostmem=512M')
cmd += ['-vga', 'none', '-device', device, '-drive', 'if=virtio,format=raw,readonly=on,file=' + str(payload)]
if os.environ.get('G1_QEMU_EXTRA'):
    cmd += os.environ['G1_QEMU_EXTRA'].split()
print('QEMU_CMD', ' '.join(cmd), flush=True)

with (work / 'region').open('wb+') as f:
    f.truncate(m2.REGION_BYTES)
    with m2.child(cmd, work, env=env) as vm:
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

        def step(c, mark, t=90):
            vm.stdin.write(c + b' && echo ' + mark + b'\n')
            print('STEP', mark.decode(), flush=True)
            console.until(mark + b'\r\n', t)
            console.until(b'localhost:~# ', 15)

        step(b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_gpu && mdev -s', b'MOD_OK', 60)
        vm.stdin.write(b'echo ===DRI===; ls -l /dev/dri; echo ===FEATURES===; cat /sys/class/drm/card0/device/features 2>/dev/null; echo ===DMESG===; dmesg | grep -iE "virtio_gpu|gfxstream|rutabaga|venus|virgl|drm" | tail -40; echo DIAG_DONE\n')
        while True:
            l = line(20)
            print('DIAG:', l, flush=True)
            if 'DIAG_DONE' in l:
                break
        step(b'modprobe virtio_blk && mdev -s && mkdir -m 700 /tmp/bridge && tar -xzf /dev/vda -C /tmp/bridge && ls -l /tmp/bridge/gfxstream_probe /tmp/bridge/libvulkan_gfxstream.so /tmp/bridge/gfxstream_icd.json', b'EXTRACT_OK', 120)
        envcmd = (
            b'export LD_LIBRARY_PATH=/tmp/bridge VK_ICD_FILENAMES=/tmp/bridge/gfxstream_icd.json '
            b'VK_DRIVER_FILES=/tmp/bridge/gfxstream_icd.json VK_LOADER_DEBUG=error MESA_DEBUG=all LIBGL_DEBUG=verbose; '
        )
        vm.stdin.write(b'(' + envcmd +
                       b'echo ===VULKANINFO_SUMMARY===; timeout 20 /tmp/bridge/vulkaninfo --summary 2>&1 | grep -E "driverName|driverInfo|deviceName|apiVersion|GPU[0-9]|Vulkan Instance" | head -40; echo VULKANINFO_RC=$?; '
                       b'echo ===GFXSTREAM_GUEST_PROBE===; timeout 30 /tmp/bridge/gfxstream_probe 2>&1; echo GFXSTREAM_PROBE_RC=$?; '
                       b'echo GFXSTREAM_GUEST_DONE)\n')
        end = time.time() + 60
        while time.time() < end:
            l = line(2)
            if l:
                print('OUT:', l, flush=True)
            if 'GFXSTREAM_GUEST_DONE' in l:
                break
            if vm.poll() is not None:
                print('VM_EXITED', vm.poll(), flush=True)
                break
        try:
            vm.stdin.write(b'poweroff -f\n')
            vm.wait(timeout=5)
        except Exception as e:
            print('poweroff err', e, flush=True)
