#!/usr/bin/env python3
"""Real Electron / Intel HVF acceptance. Needs logged-in AppKit, pinned M2 ISO,
Zig, Swift and Python protobuf. Supply --runtime for offline reuse; only a
fresh runtime install requires QEMU user networking and Alpine edge packages.
Run: python3 sclereid-m2-electron.py ALPINE.iso --apks M2_BUILD_APKS --runtime electron.ext4
Build a reusable runtime disk once: python3 sclereid-m2-electron.py --prepare-runtime electron.ext4 ALPINE.iso
All transient host artifacts are kept under COMMANDCODE_SCRATCHPAD.
"""

import argparse
import mmap
import os
import runpy
import selectors
import shutil
import socket
import tempfile
import threading
import time
from pathlib import Path
from types import SimpleNamespace

M = SimpleNamespace(**runpy.run_path(str(Path(__file__).with_name("sclereid-m2.py"))))
ELECTRON_VERSION = "43.9.1"
EDGE_REPO = "https://dl-cdn.alpinelinux.org/alpine/edge"
APP = """const {app,BrowserWindow}=require('electron');
app.whenReady().then(async()=>{
 const win=new BrowserWindow({frame:!manual,title:'Electron',width:240,height:160,minWidth:180,minHeight:144,useContentSize:true,autoHideMenuBar:true}); win.removeMenu();
 if (manual) {
   const title=()=>console.log('M2_TITLE '+Buffer.from(win.getTitle() || 'Electron').toString('hex'));
   win.on('page-title-updated',()=>setImmediate(()=>{if(!win.isDestroyed()) title()}));
   title();
 }
 const html=`<style>*{margin:0}body{background:#204060}i{position:fixed;width:12px;height:12px;background:#d02040}b{position:fixed;right:0;bottom:0;width:12px;height:12px;background:#308050}#pulse{position:fixed;left:100px;top:80px;width:10px;height:10px}</style><em id="pulse"></em><script>let n=0;function paint(){pulse.style.background=++n%2?"#123456":"#654321";requestAnimationFrame(paint)}paint()</script><i></i><b></b><button style="position:absolute;left:40px;top:40px;width:80px;height:32px" onclick="document.title='fixture-quit'">Quit</button>`;
 let timer,closing=false;
 win.on('close',()=>{closing=true;console.log('BROWSER_CLOSE')});
 win.on('closed',()=>{clearInterval(timer);console.log('BROWSER_CLOSED')});
 try{await win.loadURL('data:text/html,'+encodeURIComponent(html))}
 catch(error){if(!closing)throw error;return}
 if(closing)return;
 win.on('page-title-updated',(_,title)=>{if(title==='fixture-quit'){console.log('FIXTURE_QUIT');app.quit()}});
 console.log('ELECTRON_VERSION='+process.versions.electron);
 const inset=win.getSize()[1]-win.getContentSize()[1];console.log('CHROME='+inset);
 if (manual) {
   win.webContents.on('before-input-event', (event, input) => {
     if (input.type==='keyDown' && input.key==='F4') {
       event.preventDefault(); console.log('FIXTURE_QUIT'); app.quit();
     }
   });
 }
 let stage=0,busy=false,last='';
 timer=setInterval(async()=>{if(busy||closing)return;busy=true;
  try{const size=await win.webContents.executeJavaScript('[innerWidth,innerHeight,devicePixelRatio].join("x")');
  if(manual){if(size!==last){console.log('VIEW='+size);last=size}return}
  if(size===[`320x${280-inset}x1`,`360x${240-inset}x1`,'300x210x1'][stage]){
  console.log('VIEW='+size);stage++;if(stage===1)setTimeout(()=>{console.log('CALL=setSize');win.setSize(360,240)},800);
  if(stage===2)setTimeout(()=>{console.log('CALL=setContentSize');win.setContentSize(300,210)},800);
  if(stage===3)clearInterval(timer)}}catch(error){if(!closing)throw error}finally{busy=false}},100);
});app.on('window-all-closed',()=>app.quit());"""


def manual_root(guest, region, win, console, toolkit):
    """Single scale-one root, shared with the Qt driver. No generated input."""
    host = M.Reader(win.stdout.fileno())
    root = None
    seq = 0
    closed = False
    previous = None
    markers = set()
    exit_line = toolkit + '_RC=0'
    clean = 'QT_CLEAN' if toolkit == 'QT' else 'BRIDGE_CLEAN'
    required = ({'QT_MANUAL_QUIT', 'QT_CLOSE'} if toolkit == 'QT' else
                {'BROWSER_CLOSE', 'BROWSER_CLOSED'})

    def forward(line):
        kind, target, op, a, b = line.split()
        if (kind, target) != ('INPUT', '0') or root is None:
            raise ValueError(line)
        if closed:
            return
        if op not in ('M', 'K'):
            print(line, flush=True)
        guest.send_commands(f'I {root} {op} {a} {b}\n'.encode())

    def command(line, expected, data=b''):
        if line:
            buf = memoryview(line.encode() + b'\n' + data)
            while buf:
                written = win.stdin.write(buf)
                if not written:
                    raise EOFError('AppKit stdin')
                buf = buf[written:]
        deadline = time.monotonic() + 15
        while True:
            reply = host.until(b'\n', max(0, deadline-time.monotonic())).decode()
            if reply == expected:
                return
            forward(reply)

    def serial(timeout=0):
        line = console.until(b'\n', timeout).decode(errors='replace').strip().removeprefix('localhost:~# ')
        print('serial:', line, flush=True)
        if toolkit == 'ELECTRON' and not closed and line.startswith('M2_TITLE '):
            M.native_metadata(line, command)
        if line.startswith(toolkit + '_RC=') and line != exit_line:
            raise RuntimeError(line)
        if line in required or line == exit_line or line == clean:
            markers.add(line)

    # A stationary Qt widget may produce no frames at all. Poll input and
    # serial independently, including records read ahead during host replies.
    with selectors.DefaultSelector() as sel:
        readers = (host, guest, console)
        for reader in readers:
            sel.register(reader.fd, selectors.EVENT_READ, reader)
        deadline = time.monotonic() + 60
        while not closed or exit_line not in markers:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError('manual startup or shutdown')
            buffered = any(b'\n' in r.buffer for r in readers)
            for key, _ in sel.select(0 if buffered else min(remaining, 60)):
                reader = key.data
                chunk = reader.read()
                if chunk == b'':
                    raise EOFError('manual session interrupted')
                reader.buffer += chunk or b''
            if b'\n' in host.buffer:
                forward(host.until(b'\n', 0).decode())
            if b'\n' in console.buffer:
                serial()
                if exit_line in markers:
                    deadline = min(deadline, time.monotonic()+15)
            if b'\n' not in guest.buffer:
                continue
            pkt = guest.until(b'\n', 0).decode().split()
            if pkt[0] == 'OPEN' and root is None:
                _, root = pkt
            elif pkt[:2] == ['LIMITS', root]:
                print(*pkt, flush=True)
                command('TREE_LIMITS ' + ' '.join(pkt[2:]), 'TREE_LIMITS_OK')
            elif pkt[:2] == ['MOVE', root] and seq and not closed and len(pkt) == 3:
                press = int(pkt[2])
                if not 0 < press <= 0x7fffffff:
                    raise ValueError(pkt)
                command(f'TREE_BEGIN_MOVE {press}', f'TREE_BEGIN_MOVE_OK {press}')
            elif pkt == ['CLOSED', root]:
                print(*pkt, flush=True)
                closed = True
                deadline = time.monotonic() + 15
            elif pkt[:2] == ['PIXELS', root] and not closed:
                n, slot, w, h, scale = map(int, pkt[2:7])
                if n != seq+1 or scale != 1 or not 0 <= slot < 8 or w > 896 or h > 720:
                    raise ValueError(pkt)
                seq = n
                rect = M.root_content_rect(w, h, pkt[7:11])
                x, y, cw, ch = rect
                gen = int(pkt[11])
                marker = M.MARKER[:-1] + bytes([M.MARKER[-1]+slot])
                offset = region.find(marker)
                start = offset + len(marker)
                frame = region[start:start+w*h*4]
                if offset < 0 or offset % 4096 or len(frame) != w*h*4:
                    raise ValueError('invalid manual DAX frame')
                if seq == 1:
                    command(f'PARENT {cw} {ch}', 'PARENT_OK', M.initial_root_pixels(frame, w, h, rect))
                    if toolkit == 'ELECTRON':
                        command('TREE_NATIVE_CLOSE', 'TREE_NATIVE_CLOSE_OK')
                command(f'TREE_FRAME 0 {w} {h} {x} {y} {cw} {ch} {gen}', 'TREE_FRAME_OK 0', frame)
                guest.send('surfaceAck', surface=root, sequence=n)
                if previous != (w, h, rect, gen):
                    print(f'FRAME seq={n} gen={gen} buffer={w}x{h} geometry={cw}x{ch}', flush=True)
                    previous = w, h, rect, gen
                if seq == 1:
                    print(toolkit + '_MANUAL_READY: F4 to quit', flush=True)
                    if exit_line not in markers:
                        deadline = float('inf')
            else:
                raise ValueError(pkt)
    if not seq or not required <= markers:
        raise RuntimeError(f'Unexpected shutdown: missing {required - markers}')
    guest.send('stop')
    if guest.until(b'\n', 15) != b'DONE':
        raise ValueError('missing DONE')
    deadline = time.monotonic() + 15
    while clean not in markers:
        serial(max(0, deadline-time.monotonic()))
    win.stdin.close()
    command(None, 'CLEANUP_OK')
    if win.wait(10) != 0:
        raise RuntimeError('AppKit cleanup failed')
    print('DONE CLEANUP_OK', flush=True)


def prepare_runtime(work, iso, destination):
    """Boot the pinned ISO and build a reusable Alpine edge + Electron disk."""
    M.verify(iso, M.ISO_SHA)
    destination.parent.mkdir(parents=True, exist_ok=True)
    part = destination.with_name(destination.name + ".part")
    part.unlink(missing_ok=True)
    with part.open("xb") as disk:
        disk.truncate(1536 << 20)
    cmd = M.vm_command(work, iso, block_payload=True)
    cmd[cmd.index("-nic") + 1] = "user,model=virtio-net-pci"
    cmd[cmd.index("-m") + 1] = "4G,slots=1,maxmem=5G"
    cmd += ["-smp", "2", "-drive", "if=virtio,format=raw,file=" + str(part).replace(",", ",,")]
    ok = False
    with M.child(cmd, work) as vm:
        c = M.Reader(vm.stdout.fileno())
        c.until(b"localhost login:", 120)
        vm.stdin.write(b"root\n")
        c.until(b"localhost:~# ", 10)
        vm.stdin.write(b"stty -echo\n")
        c.until(b"localhost:~# ", 10)

        def step(sh, marker, timeout):
            vm.stdin.write((sh + " && echo " + marker + " || echo PROBE_STEP_FAILED\n").encode())
            deadline = time.monotonic() + timeout
            while True:
                line = c.until(b"\n", max(0, deadline - time.monotonic())).decode(errors="replace").strip()
                print(line, flush=True)
                if line.removeprefix("localhost:~# ") == marker:
                    c.until(b"localhost:~# ", 10)
                    return
                if line == "PROBE_STEP_FAILED":
                    raise RuntimeError(marker)

        step(
            "modprobe ext4 && modprobe virtio_blk && mdev -s && apk add --no-network e2fsprogs && mkfs.ext4 -F /dev/vda && mkdir -p /edge && mount /dev/vda /edge",
            "EDGE_MOUNTED",
            120,
        )
        step(
            "modprobe virtio_net && ip link set eth0 up && udhcpc -q -n -i eth0 && mkdir -p /edge/etc/apk/keys && cp /etc/apk/keys/* /edge/etc/apk/keys && for repo in main community testing; do echo " + EDGE_REPO + "/$repo; done >/tmp/repos && apk --root /edge --initdb --repositories-file /tmp/repos add alpine-base electron=" + ELECTRON_VERSION + "-r1 xkeyboard-config font-dejavu",
            "ELECTRON_INSTALLED",
            900,
        )
        step("sync && umount /edge", "EDGE_SYNCED", 60)
        vm.stdin.write(b"poweroff\n")
        if vm.wait(timeout=30) != 0:
            raise RuntimeError("runtime VM shutdown failed")
        ok = True
    if not ok:
        part.unlink(missing_ok=True)
        raise RuntimeError("runtime image was not synced")
    part.replace(destination)


def run(work, iso, packages, runtime, manual=False):
    M.verify(iso, M.ISO_SHA)
    M.build(work, packages, False)
    (work / "bundle/app.js").write_text(f"const manual={str(manual).lower()};\n" + APP)
    M.sp.run(
        ["bsdtar", "-czf", work / "guest.tar", "-C", work / "bundle", "."], check=True
    )
    cmd = M.vm_command(work, iso, block_payload=True)
    if runtime is None:
        cmd[cmd.index("-nic") + 1] = "user,model=virtio-net-pci"
    cmd[cmd.index("-m") + 1] = "4G,slots=1,maxmem=5G"
    cmd += ["-smp", "2", "-drive", "if=virtio,format=raw,readonly=on,file=guest.tar"]
    # A fresh ext4 disk holds the verified edge runtime for offline reruns.
    # Never mount a supplied cache writable: -snapshot redirects guest writes.
    cached = runtime is not None
    if not cached:
        runtime = work / "electron.ext4"
        with runtime.open("xb") as disk:
            disk.truncate(1536 << 20)
    cmd += [
        "-drive",
        "if=virtio,format=raw,file="
        + str(runtime).replace(",", ",,")
        + (",snapshot=on" if cached else ""),
    ]
    with (work / "guest.tar").open("ab") as f:
        f.write(bytes(-f.tell() % 512))
    with (work / "region").open("xb+") as f:
        f.truncate(M.REGION_BYTES)
        with (
            mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as region,
            M.child(cmd, work) as vm,
            socket.socket(socket.AF_UNIX) as port,
        ):
            c = M.Reader(vm.stdout.fileno())
            c.until(b"localhost login:", 90)
            vm.stdin.write(b"root\n")
            c.until(b"localhost:~# ", 10)
            vm.stdin.write(b"stty -echo\n")
            c.until(b"localhost:~# ", 10)

            def step(sh, marker, timeout):
                vm.stdin.write(
                    (
                        sh + " && echo " + marker + " || echo PROBE_STEP_FAILED\n"
                    ).encode()
                )
                deadline = time.monotonic() + timeout
                while True:
                    # Keep package errors, rather than timing out at an idle prompt.
                    line = (
                        c.until(b"\n", max(0, deadline - time.monotonic()))
                        .decode(errors="replace")
                        .strip()
                    )
                    print(line, flush=True)
                    if line.removeprefix("localhost:~# ") == marker:
                        c.until(b"localhost:~# ", 10)
                        return
                    if line == "PROBE_STEP_FAILED":
                        raise RuntimeError(marker)

            old = os.getcwd()
            os.chdir(work)
            try:
                port.settimeout(15)
                port.connect("frames")
            finally:
                os.chdir(old)
            step(
                "modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_blk && mdev -s && apk add --no-network e2fsprogs && mkfs.ext4 -F -b 4096 /dev/pmem0 && mount -t ext4 -o dax=always /dev/pmem0 /mnt && mkdir /tmp/bridge /tmp/m2 && tar -xzf /dev/vda -C /tmp/bridge",
                "BRIDGE_READY",
                90,
            )
            step(
                ("" if cached else "mkfs.ext4 -F /dev/vdb && ")
                + "mkdir /edge && mount /dev/vdb /edge",
                "EDGE_MOUNTED",
                45,
            )
            if not cached:
                step(
                    "modprobe virtio_net && ip link set eth0 up && udhcpc -q -n -i eth0 && mkdir -p /edge/etc/apk/keys && cp /etc/apk/keys/* /edge/etc/apk/keys && for repo in main community testing; do echo " + EDGE_REPO + "/$repo; done >/tmp/repos && apk --root /edge --initdb --repositories-file /tmp/repos add alpine-base electron=" + ELECTRON_VERSION + "-r1 xkeyboard-config font-dejavu",
                    "ELECTRON_INSTALLED",
                    360,
                )
                step("sync", "EDGE_SYNCED", 30)
            step(
                "for d in dev proc sys tmp; do mkdir -p /edge/$d && mount --bind /$d /edge/$d || exit 1; done && mkdir -p /edge/dev/shm && mount -t tmpfs -o mode=1777,size=128m tmpfs /edge/dev/shm && (chroot /edge id probe >/dev/null 2>&1 || chroot /edge adduser -D probe) && chroot /edge chown probe /tmp/m2 && chmod 700 /tmp/m2",
                "USER_READY",
                15,
            )
            vm.stdin.write(
                (b'(export WAYLAND_DEBUG=server; ' if os.environ.get("M2_WAYLAND_DEBUG") else b"( ")
                + b'export XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2; set -- /dev/vport*p1; exec 3<>"$1"; M2_OUTPUT_SCALE=1 M2_GTK_KEYBOARD=1 M2_ROOT_GEOMETRY=1 LD_LIBRARY_PATH=/tmp/bridge XKB_CONFIG_ROOT=/edge/usr/share/X11/xkb /tmp/bridge/bridge shared-popup <&3 >&3 & server=$!; for i in 1 2 3 4 5; do test -S /tmp/m2/m2 && break; sleep 1; done; '
                + (b'' if manual else b'M2_RESIZE_FIXTURE=1 LD_LIBRARY_PATH=/tmp/bridge /tmp/bridge/bridge client-popup && echo ZOOM_FIXTURE_OK || exit 1; ')
                + b'chroot /edge chown probe /tmp/m2/m2; chroot /edge su probe -s /bin/sh -c "id; ls -ld /tmp /tmp/m2 /tmp/m2/m2; electron --ozone-platform=wayland --disable-gpu --disable-features=WaylandTextInputV3 /tmp/bridge/app.js" 3>&-; echo ELECTRON_RC=$?; wait "$server" && test ! -e /tmp/m2/m2 && echo BRIDGE_CLEAN)\n'
            )
            if manual:
                guest = M.Channel(port, 1, M.pb.KEYBOARD)
                with M.menu_host([work / "window", "--menu-input-host"], work) as win:
                    manual_root(guest, region, win, c, 'ELECTRON')
                vm.stdin.write(b"poweroff\n")
                guest.expect_eof()
                if vm.wait(timeout=20) != 0:
                    raise RuntimeError("Electron VM shutdown failed")
                print("ELECTRON_MANUAL_EXIT_OK", flush=True)
                return
            # Drain serial alongside the frame port, so startup errors remain visible
            # even when a failed client never produces OPEN or PIXELS.
            transcript = []
            redraw_queued = threading.Event()
            final_view = threading.Event()
            clean = threading.Event()
            exited = threading.Event()

            def collect():
                try:
                    while True:
                        line = c.until(b"\n", 150).decode(errors="replace").strip()
                        transcript.append(line)
                        print("serial:", line, flush=True)
                        if line == "ZOOM_REDRAW_QUEUED":
                            redraw_queued.set()
                        if line == "VIEW=300x210x1":
                            final_view.set()
                        if line.startswith("ELECTRON_RC="):
                            exited.set()
                            if line != "ELECTRON_RC=0":
                                port.shutdown(socket.SHUT_RD)
                        if line == "BRIDGE_CLEAN":
                            clean.set()
                            return
                except (TimeoutError, EOFError, OSError):
                    return

            serial_thread = threading.Thread(target=collect, daemon=True)
            serial_thread.start()
            guest = M.Channel(port, 1, M.pb.KEYBOARD)
            with M.menu_host([work / "window", "--menu-input-host"], work) as fixture_window:
                regression(guest, region, redraw_queued, fixture_window)
            with M.menu_host([work / "window", "--menu-input-host"], work) as win:
                try:
                    exercise(guest, region, win, transcript, final_view, clean, exited)
                except (EOFError, OSError, TimeoutError, ValueError) as error:
                    status = next((line for line in transcript if line.startswith("ELECTRON_RC=")), None)
                    if status and status != "ELECTRON_RC=0":
                        raise RuntimeError(f"Electron failed: {status}") from error
                    raise
            serial_thread.join(timeout=5)
            if serial_thread.is_alive():
                raise TimeoutError("serial reader still active after bridge cleanup")
            vm.stdin.write(b"poweroff\n")
            guest.expect_eof()
            if vm.wait(timeout=20) != 0:
                raise RuntimeError("Electron VM shutdown failed")
            print("ELECTRON_M2_OK", flush=True)


def regression(guest, region, queued, win):
    op, sid = guest.until(b"\n", 10).decode().split()
    assert op == "OPEN"
    assert guest.until(b"\n", 10).decode() == f"LIMITS {sid} 120 0 0 676"
    host = M.Reader(win.stdout.fileno())
    def command(line, expected, data=b''):
        if line:
            buf=memoryview(line.encode()+b'\n'+data)
            while buf: buf=buf[win.stdin.write(buf):]
        while True:
            reply=host.until(b'\n',10).decode()
            if reply==expected: return
            if reply.startswith('INPUT 0 R '):
                w,h=map(int,reply.split()[-2:]); assert w>0 and h>0
                guest.send('resize',surface=sid,width=w,height=h)
            else: assert reply.split()[:3] in (['INPUT','0','F'],['INPUT','0','L'],['INPUT','0','M']),reply
    command('TREE_LIMITS 120 0 0 676','TREE_LIMITS_OK')
    answers=[(344,290,300,246,0), (344,290,322,271,1), (896,720,852,676,1),
             (344,290,300,246,2), (344,290,300,246,2), (454,374,410,330,3)]
    for seq, (w,h,cw,ch,gen) in enumerate(answers, 1):
        expected = f"PIXELS {sid} {seq} 0 {w} {h} 1 22 19 {cw} {ch} {gen}"
        if seq == 2: assert guest.until(b"\n", 10).decode() == f"LIMITS {sid} 0 90 852 0"
        actual = guest.until(b"\n", 10).decode()
        if actual != expected:
            raise ValueError((actual, expected))
        if seq == 2 and not queued.wait(10):
            raise TimeoutError("new attachment while old slot is owned")
        offset = region.find(M.MARKER)
        assert offset >= 0
        start = offset + len(M.MARKER)
        # Compare entire immutable payload, including the shadow margins.
        colors = [bytes.fromhex(c) for c in ("0000ffff", "00ff00ff", "ff0000ff", "ffffffff")]
        rows = [left*(w//2) + right*(w//2) for left,right in (colors[:2], colors[2:])]
        assert region[start:start+w*h*4] == rows[0]*(h//2) + rows[1]*(h//2)
        data = region[start:start+w*h*4]
        if seq == 1:
            command(f'PARENT {cw} {ch}','PARENT_OK',M.initial_root_pixels(data,w,h,(22,19,cw,ch)))
        if seq == 2: command('TREE_LIMITS 0 90 852 0','TREE_LIMITS_OK')
        command(f'TREE_FRAME 0 {w} {h} 22 19 {cw} {ch} {gen}','TREE_FRAME_OK 0',data)
        # First stale geometry and first disagreeing repaint cannot roll AppKit back.
        native=[(300,246),(852,676),(852,676),(210,150),(300,246),(410,330)][seq-1]
        command('TREE_SIZE',f'TREE_SIZE_OK {native[0]} {native[1]}')
        if seq in (1,3,5):
            a,b={1:(852,676),3:(210,150),5:(410,330)}[seq]
            command(f'TREE_RESIZE {a} {b}',f'TREE_RESIZE_OK {a} {b}')
        guest.send('surfaceAck', surface=sid, sequence=seq)
    assert guest.until(b"\n", 10).decode() == f"CLOSED {sid}"
    win.stdin.close(); command(None,"CLEANUP_OK")
    print("SETTLED_REJECTION_REVERSE_OK ZOOM_REDRAW_REGRESSION_OK", flush=True)


def exercise(guest, region, win, transcript, final_view, clean, exited):
    host = M.Reader(win.stdout.fileno())
    root = None
    seq = stage = 0
    burst = [(540, 336), (550, 345), (560, 354), (580, 368), (595, 389), (620, 450), (540, 336), (740, 540), (852, 676)]
    controls = []
    burst_index = 0
    burst_paints = set()
    saved = None
    replayed = False
    wires = []
    reached_limit = False
    root_gone = False
    quit_frame = None
    desktop = os.environ.get("M2_DESKTOP") in ("1", "quit")
    drag_step = 0 if os.environ.get("M2_DESKTOP") != "quit" else 2
    drag_deadline = None
    minimum = None
    clamp_steps = []
    clamp_index = 0
    deadline = time.monotonic() + 100

    def send(line):
        guest.send_commands((line + "\n").encode())
        if line.startswith(f"I {root} R "):
            wires.append(line)
            print("WIRE_TX", line, flush=True)

    def command(line, reply, data=b"", batch_trace=None, click_edges=None):
        if line:
            buf = memoryview(line.encode() + b"\n" + data)
            while buf:
                buf = buf[win.stdin.write(buf) :]
        command_deadline = time.monotonic() + 10
        while True:
            try:
                msg = host.until(b"\n", max(0, command_deadline - time.monotonic())).decode()
            except TimeoutError as error:
                if click_edges is not None:
                    raise TimeoutError(f"desktop Quit: expected AppKit down/up, got {click_edges}") from error
                raise
            print("host", msg, flush=True)
            if msg.startswith("DESKTOP_TARGET ") and reply == "DESKTOP_POST_OK":
                _, pid, number, *coords = msg.split()
                assert int(pid) == win.pid and len(coords) == 4
                M.sp.run(["swift", "-module-cache-path", os.environ["CLANG_MODULE_CACHE_PATH"],
                          Path(__file__).with_name("sclereid-m2-post.swift"), pid, number, *coords], check=True, timeout=10)
                return msg
            if msg == batch_trace:
                batch_trace = None
                continue
            if msg == reply:
                assert batch_trace is None, "missing native batch trace"
                if click_edges is None or click_edges == [1, 0]:
                    return msg
                # The frame stays owned. Keep forwarding host input even if
                # TREE_INSPECT replied before the posted button events arrived.
                reply = None
                continue
            kind, target, op, a, b = msg.split()
            if kind != "INPUT" or target != "0":
                raise ValueError(msg)
            if op == "C":
                raise RuntimeError("unexpected host close request")
            if root_gone:
                continue  # EOF may resign focus after the guest has gone.
            if op == "R":
                controls.append((op, a, b))
            args = "" if op == "F" else " 0" if op == "L" else f" {a} {b}"
            send(f"I {root} {op}{args}")
            if click_edges is not None and op == "B":
                click_edges.append(int(a))
                if click_edges != [1, 0][:len(click_edges)]:
                    raise ValueError(f"unexpected desktop Quit edges {click_edges}")
                if reply is None and click_edges == [1, 0]:
                    return

    while time.monotonic() < deadline:
        until = min(deadline, drag_deadline) if drag_deadline is not None else deadline
        try:
            packet = guest.until(b"\n", max(0, until - time.monotonic())).decode().split()
        except TimeoutError as error:
            if drag_deadline is not None:
                raise TimeoutError(f"desktop drag {drag_step}: no matching guest frame after seq={seq}") from error
            raise
        print("guest", *packet, flush=True)
        if packet[0] == "OPEN" and root is None:
            root = packet[1]
            continue
        if packet[:2] == ["LIMITS", root]:
            command("TREE_LIMITS " + " ".join(packet[2:]), "TREE_LIMITS_OK")
            minimum = tuple(map(int,packet[2:4]))
            continue
        if packet == ["CLOSED", root]:
            # Surface destruction is not process exit. Keep the native tree
            # mapped until the guest shell has reaped Electron.
            if not exited.wait(10):
                raise TimeoutError("root destroyed without Electron process exit")
            if "ELECTRON_RC=0" not in transcript or stage != 6 or "FIXTURE_QUIT" not in transcript:
                raise RuntimeError(f"unexpected Electron shutdown: {transcript[-6:]}")
            root_gone = True
            command("TREE_INSPECT", final_inspect)
            if quit_frame is None:
                raise ValueError("Electron exited without a held frame")
            held_seq, offset, held_marker, held_data = quit_frame
            if region[offset:offset+len(held_marker)+len(held_data)] != held_marker + held_data:
                raise ValueError("quit overwrote unacknowledged slot")
            send(f"ACK {root} {held_seq}")
            print(f"QUIT_HELD_FRAME_OK sid={root} seq={held_seq} bytes={len(held_data)}", flush=True)
            send("STOP")
            continue
        if packet == ["DONE"] and root_gone:
            break
        if packet[:2] != ["PIXELS", root]:
            raise ValueError(packet)
        n, slot, w, h, scale = map(int, packet[2:7])
        gen = int(packet[11])
        rect = M.root_content_rect(w, h, packet[7:11])
        x, y, cw, ch = rect
        if n != seq + 1 or scale != 1 or not 0 <= slot < 8:
            raise ValueError(packet)
        seq = n
        marker = M.MARKER[:-1] + bytes([M.MARKER[-1] + slot])
        offset = region.find(marker)
        start = offset + len(marker)
        if offset < 0 or offset % 4096 or region.find(marker, start) >= 0:
            raise ValueError("bad DAX marker")
        frame = region[start : start + w * h * 4]
        pixels = M.initial_root_pixels(frame, w, h, rect)
        if n == 1:
            command(f"PARENT {cw} {ch}", "PARENT_OK", pixels)
        command(f"TREE_FRAME 0 {w} {h} {x} {y} {cw} {ch} {gen}", "TREE_FRAME_OK 0", frame)
        def color(px, py, cw=cw, pixels=pixels):
            i = (py * cw + px) * 4
            return pixels[i : i + 4].hex()

        if stage == 0 and not clamp_steps:
            inset = ch - 160
        painted = (
            inset >= 0
            and color(4, inset + 4) == "4020d0ff"
            and color(cw - 5, ch - 5) == "508030ff"
        )
        def inspect():
            top = bytes.fromhex(color(4, 4))[:3][::-1].hex()
            command("TREE_INSPECT", f"TREE_INSPECT_OK {cw} {ch} {top} 308050")

        if painted and stage == 0:
            if not clamp_steps:
                assert minimum and minimum[0] >= 180 and minimum[1] >= 144, minimum
                requests = [(0,0), (314,0), (0,221), (401,305), (232,209)]
                clamp_steps = [(a,b,max(a,minimum[0]),max(b,minimum[1])) for a,b in requests]
            if clamp_index:
                expected = clamp_steps[clamp_index-1][2:]
                if (cw,ch) != expected or gen != len(wires):
                    send(f"ACK {root} {n}"); continue
                inspect()
                print("CLAMP_FRAME_OK", n, gen, expected, flush=True)
            if clamp_index < len(clamp_steps):
                a,b,aw,bh = clamp_steps[clamp_index]; clamp_index += 1
                prior = len(wires)
                command(f"TREE_RESIZE {a} {b}", f"TREE_RESIZE_OK {a} {b}")
                assert wires[prior:] == [f"I {root} R {aw} {bh}"], wires[prior:]
                send(f"ACK {root} {n}"); continue
        if painted and stage == 1:
            burst_paints.add(color(104, inset + 84))
        if stage == 1 and burst_index < len(burst):
            pulse = color(104, inset + 84) if painted else None
            at_a = (cw, ch) == burst[0] and pulse in {"563412ff", "214365ff"} and gen == len(wires)
            if burst_index == 1 and at_a:
                saved = (n, gen, w, h, rect, frame, pulse)
            if burst_index == 7 and at_a and pulse != saved[-1]:
                old_n, old_gen, old_w, old_h, old_rect, old_frame, old_pulse = saved
                assert old_n < n and old_gen < gen and (old_w, old_h, old_rect) == (w, h, rect)
                rgb = bytes.fromhex(pulse)[:3][::-1].hex()
                expected = f"TREE_PULSE_OK {cw}x{ch} latest={gen} pending=none rgb={rgb}"
                before = command(f"TREE_PULSE {inset + 84}", expected)
                command(f"TREE_FRAME 0 {w} {h} {x} {y} {cw} {ch} {old_gen}", "TREE_FRAME_OK 0", old_frame)
                after = command(f"TREE_PULSE {inset + 84}", expected)
                print(f"BURST_ABA_OK old_seq={old_n} old_gen={old_gen} old_bgra={old_pulse} "
                      f"new_seq={n} new_gen={gen} before=[{before}] after=[{after}]", flush=True)
                replayed = True
            # Only rendezvous at A (save/replay). Other batches advance on the
            # next real guest packet without waiting for its generation to catch up.
            if saved and (burst_index != 7 or replayed):
                batch = burst[burst_index:burst_index + 2]
                prior = len(wires)
                raw = ",".join(f"{a}x{b}" for a,b in batch)
                command("TREE_RESIZE_BURST " + " ".join(f"{a} {b}" for a,b in batch), "TREE_RESIZE_BURST_OK",
                        batch_trace=f"APPKIT_BATCH gen={prior+1} raw={raw}")
                a,b = batch[-1]
                assert wires[prior:] == [f"I {root} R {a} {b}"], wires[prior:]
                print(f"COALESCED_WIRE_OK guest_seq={n} guest_gen={gen} batch_gen={prior+1} raw={raw} "
                      f"count=1 tx=[{wires[-1]}]", flush=True)
                burst_index += len(batch)
        if drag_deadline is not None:
            target = zoom_size if drag_step == 1 else original_size
            if painted and (cw, ch) == target:
                drag_deadline = None
            elif time.monotonic() >= drag_deadline:
                raise TimeoutError(f"desktop drag {drag_step}: expected painted {target}, last {(cw, ch)} seq={n} gen={gen}")
        if desktop and painted and stage == 5 and drag_step < 2:
            expected = original_size if drag_step == 0 else zoom_size
            send(f"ACK {root} {n}")
            if (cw,ch) == expected:
                inspect()
                target = zoom_size if drag_step == 0 else original_size
                print("DESKTOP_DRAG_FROM", expected, "TO", target, flush=True)
                command(f"DESKTOP_RESIZE {target[0]} {target[1]}", "DESKTOP_POST_OK")
                drag_step += 1
                drag_deadline = time.monotonic() + 8
            continue
        if painted and stage == 5 and (cw, ch) == original_size:
            quit_frame = (n, offset, marker, frame)  # Release only after Electron exit.
        else:
            send(f"ACK {root} {n}")
        if painted and stage == 1 and not reached_limit and (cw, ch) == burst[-1]:
            assert (w, h) == (896, 720), packet
            reached_limit = True
            print("BURST_LIMIT", w, h, rect, flush=True)
            inspect()
            command("TREE_RESIZE 320 280", "TREE_RESIZE_OK 320 280")
        if painted and stage in (4, 5) and (cw, ch) == (zoom_size if stage == 4 else original_size):
            inspect()
            if stage == 5:
                # Same size ABA: a delayed old-generation frame must not
                # replace the restored root, even after pendingSize cleared.
                stale = bytes.fromhex("aa55ffff") * (w*h)
                command(f"TREE_FRAME 0 {w} {h} {x} {y} {cw} {ch} {gen-1}", "TREE_FRAME_OK 0", stale)
                inspect()
            if stage == 4:
                command("TREE_ZOOM", "TREE_ZOOM_OK")
            else:
                command("TREE_MINIMIZE", "TREE_MINIMIZE_OK")
                command("TREE_DEMINIMIZE", "TREE_DEMINIMIZE_OK")
                final_inspect = f"TREE_INSPECT_OK {cw} {ch} {bytes.fromhex(color(4, 4))[:3][::-1].hex()} 308050"
                inspect()
                command("TREE_ROOT_STYLE", "TREE_ROOT_STYLE_OK")
                click = f"0 LEFT 60 {inset + 55}"
                if desktop:
                    command(f"DESKTOP_CLICK 60 {inset + 55}", "DESKTOP_POST_OK")
                    command("TREE_INSPECT", final_inspect, click_edges=[])
                    print("DESKTOP_QUIT_BUTTON_DOWN_UP_OK", flush=True)
                else:
                    command("TREE_CLICK " + click, "TREE_CLICK_OK " + click)
            stage += 1
            continue
        if stage >= 4:
            continue
        if painted and stage < 4 and (
            stage == 0
            or (cw, ch)
            == [(0, 0), (320, 280), (360, 240), (300, 210 + inset), (0, 0)][stage]
        ):
            if x <= 0 or y <= 0 or (cw, ch) == (w, h):
                raise ValueError("no decorated-buffer crop")
            print("CROP", stage, w, h, rect, flush=True)
            inspect()
            if stage == 0:
                corner = {color(px, py) for py in range(ch - 12, ch) for px in range(cw - 12, cw)}
                print("GUEST_CORNER_BGRA", sorted(corner), flush=True)
                if corner != {"508030ff"}:
                    raise ValueError("fixture lower-right marker is not solid green")
            stage += 1
            if stage == 1:
                rw, rh = burst[0]
                command(f"TREE_RESIZE {rw} {rh}", f"TREE_RESIZE_OK {rw} {rh}")
                burst_index = 1

            if stage == 4:
                # Let renderer timer observe the final DOM viewport before operating the native controls.
                if not final_view.wait(5):
                    raise TimeoutError("renderer final viewport")
                original_size = (cw, ch)
                command("TREE_ZOOM", "TREE_ZOOM_OK")
                op, a, b = controls[-1]
                zoom_size = (int(a), int(b))
                assert op == "R" and cw < zoom_size[0] <= 852 and ch < zoom_size[1] <= 676
    else:
        raise TimeoutError("Electron window sequence")
    expected = [("R",str(w),str(h)) for w,h in [*(step[2:] for step in clamp_steps), burst[0], *burst[2::2], (320,280), zoom_size, original_size]]
    if not replayed or not reached_limit or (controls[:len(expected)] if desktop else controls) != expected:
        raise ValueError(controls)
    if not {"563412ff", "214365ff"}.issubset(burst_paints):
        raise ValueError(f"missing alternating redraw pixels: {burst_paints}")
    if not clean.wait(30):
        raise TimeoutError("bridge cleanup")
    evidence = transcript
    for marker in [
        f"ELECTRON_VERSION={ELECTRON_VERSION}",
        f"VIEW=320x{280 - inset}x1",
        "CALL=setSize",
        f"VIEW=360x{240 - inset}x1",
        "CALL=setContentSize",
        "VIEW=300x210x1",
        "FIXTURE_QUIT",
        f"CHROME={inset}",
        "BROWSER_CLOSE",
        "BROWSER_CLOSED",
        "ELECTRON_RC=0",
    ]:
        if marker not in evidence:
            raise ValueError("missing " + marker)
    win.stdin.close()
    command(None, "CLEANUP_OK")
    if win.wait(10) != 0:
        raise RuntimeError("host cleanup failed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("iso", type=Path)
    parser.add_argument("--apks", type=Path)
    parser.add_argument(
        "--runtime",
        type=Path,
        help="offline reuse of electron.ext4 from a previous EDGE_SYNCED run",
    )
    parser.add_argument("--manual", action="store_true", help="physical input only; click Quit or press F4 to exit")
    parser.add_argument(
        "--prepare-runtime",
        type=Path,
        metavar="DISK",
        help="build a reusable Alpine edge + Electron runtime disk (requires network) and exit",
    )
    args = parser.parse_args()
    if args.manual and os.environ.get("M2_DESKTOP") in ("1", "quit"):
        parser.error("unset M2_DESKTOP for --manual")
    if os.environ.get("M2_DESKTOP") in ("1", "quit"):
        M.sp.run(["swift", "-module-cache-path", os.environ.get("CLANG_MODULE_CACHE_PATH", os.environ["COMMANDCODE_SCRATCHPAD"]+"/clang-cache"),
                  Path(__file__).with_name("sclereid-m2-post.swift"), "--preflight"],check=True)
    work = Path(
        tempfile.mkdtemp(prefix="electron-", dir=os.environ["COMMANDCODE_SCRATCHPAD"])
    )
    print(work, flush=True)
    os.environ.setdefault("ZIG_GLOBAL_CACHE_DIR", str(work / "zig-cache"))
    os.environ.setdefault("CLANG_MODULE_CACHE_PATH", str(work / "clang-cache"))
    if args.prepare_runtime:
        prepare_runtime(work, args.iso.resolve(), args.prepare_runtime.expanduser().resolve())
        print(f"RUNTIME_OK {args.prepare_runtime.expanduser().resolve()}", flush=True)
        raise SystemExit(0)
    run(
        work,
        args.iso.resolve(),
        args.apks.resolve() if args.apks else None,
        args.runtime.resolve(strict=True) if args.runtime else None,
        manual=args.manual,
    )
