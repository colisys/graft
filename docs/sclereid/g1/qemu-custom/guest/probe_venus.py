import sys, os, pathlib, time, importlib.util
S=pathlib.Path('/private/tmp/commandcode-501/-Users-apple-graft/3feed89f-dadd-42a6-858b-8ffe54687713/scratchpad')
H=pathlib.Path('/Users/apple/graft/sclereid/docs/sclereid/m2')
sys.path.insert(0,str(H))
spec=importlib.util.spec_from_file_location('m2',H/'sclereid-m2.py'); m2=importlib.util.module_from_spec(spec); spec.loader.exec_module(m2)
work=S/'g1/work'; iso=S/'downloads/alpine-standard-3.22.2-x86_64.iso'
PREFIX=pathlib.Path(os.environ.get('G1_PREFIX','/private/tmp/g1-gfx-prefix'))
os.environ.setdefault('DYLD_FRAMEWORK_PATH',str(PREFIX/'Frameworks'))
os.environ.setdefault('VK_ICD_FILENAMES',str(PREFIX/'share/vulkan/icd.d/MoltenVK_icd.json'))
os.environ.setdefault('VK_DRIVER_FILES',str(PREFIX/'share/vulkan/icd.d/MoltenVK_icd.json'))
mode=sys.argv[1] if len(sys.argv)>1 else 'venus'
cmd=m2.vm_command(work, iso, block_payload=True)
cmd=[x for x in cmd]
cmd[0] = os.environ.get('SCLEREID_QEMU') or os.environ.get('GRAFT_QEMU') or '/private/tmp/g1-qemu-work/out/qemu-system-x86_64'
if not os.path.exists(cmd[0]):
    cmd[0] = 'qemu-system-x86_64'
di=cmd.index('-display'); cmd[di+1]='egl-headless'
cmd[cmd.index('-m')+1]='1024M,slots=1,maxmem=2G'
device='virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,max_hostmem=512M' if mode.startswith('venus') else 'virtio-gpu-gl-pci'
cmd += ['-vga','none','-device',device,'-drive','if=virtio,format=raw,readonly=on,file=guest_venus.tar']
print('QEMU_CMD',' '.join(cmd),flush=True)
with (work/'region').open('wb+') as f:
    f.truncate(m2.REGION_BYTES)
    with m2.child(cmd, work) as vm:
        console=m2.Reader(vm.stdout.fileno(), None, 'guest')
        def line(t=10):
            try: return console.until(b'\n',t).decode(errors='replace').rstrip()
            except Exception as e: print('SERIAL_TIMEOUT/EOF',repr(e),flush=True); return ''
        def until(marker,t=90): return console.until(marker,t)
        until(b'localhost login:',90); vm.stdin.write(b'root\n'); until(b'localhost:~# ',10)
        vm.stdin.write(b'stty -echo\n'); until(b'localhost:~# ',10)
        def step(c,mark,t=90):
            vm.stdin.write(c+b' && echo '+mark+b'\n')
            print('STEP',mark.decode(),flush=True)
            console.until(mark+b'\r\n',t)
            console.until(b'localhost:~# ',15)
        step(b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_gpu && mdev -s',b'MOD_OK',60)
        vm.stdin.write(b'echo ===DRI===; ls -l /dev/dri; echo ===FEATURES===; cat /sys/class/drm/card0/device/features 2>/dev/null; echo ===DMESG===; dmesg | grep -iE "virtio_gpu|venus|virgl|drm" | tail -30; echo DIAG_DONE\n')
        while True:
            l=line(20); print('DIAG:',l,flush=True)
            if 'DIAG_DONE' in l: break
        step(b'modprobe virtio_blk && mdev -s && mkdir -m 700 /tmp/bridge && tar -xzf /dev/vda -C /tmp/bridge && ls -l /tmp/bridge/libvulkan_virtio.so /tmp/bridge/venus_probe',b'EXTRACT_OK',120)
        env=(b'export LD_LIBRARY_PATH=/tmp/bridge VK_ICD_FILENAMES=/tmp/bridge/virtio_icd.x86_64.json VK_DRIVER_FILES=/tmp/bridge/virtio_icd.x86_64.json '
             b'VK_LOADER_DEBUG=error MESA_DEBUG=all LIBGL_DEBUG=verbose; ')
        vm.stdin.write(b'(' + env + b'echo ===VULKANINFO===; timeout 20 /tmp/bridge/vulkaninfo --summary 2>&1; echo VKINFO_RC=$?; '
                       b'echo ===VENUS_PROBE===; timeout 25 /tmp/bridge/venus_probe 2>&1; echo VENUS_RC=$?; echo VENUS_DONE)\n')
        end=time.time()+90
        while time.time()<end:
            l=line(3)
            if l: print('OUT:',l,flush=True)
            if 'VENUS_DONE' in l: break
        try:
            vm.stdin.write(b'poweroff -f\n'); vm.wait(timeout=5)
        except Exception as e: print('poweroff err',e,flush=True)
