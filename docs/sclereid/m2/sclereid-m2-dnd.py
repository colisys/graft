#!/usr/bin/env python3
"""Opt-in AppKit ↔ one Alpine Wayland drag fixture (no clipboard)."""
import argparse
import base64
import os
from pathlib import Path
import runpy
import socket
import struct
import tempfile
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
M = SimpleNamespace(**runpy.run_path(str(HERE / 'sclereid-m2.py')))
PACKET = struct.Struct('!cHHB96s')
START = b'''(export XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2 LD_LIBRARY_PATH=/tmp/bridge; set -- /dev/vport*p1 /dev/vport*p2; exec 3<>"$1" 4<>"$2"; M2_NATIVE_DND=1 M2_GTK_KEYBOARD=1 XKB_CONFIG_ROOT=/tmp/bridge/xkb /tmp/bridge/bridge shared-popup <&3 >&3 & server=$!; exec 3>&- 4>&-; for i in 1 2 3 4 5; do test -S /tmp/m2/m2 && break; sleep 1; done; /tmp/bridge/dnd-client && wait "$server" && test ! -e /tmp/m2/m2 && test ! -e /tmp/m2/m2.lock && echo DND_CLEAN)\n'''


def prepare(work, args):
    iso = args.iso.resolve()
    print("Verifying ISO and building Wayland bridge…", flush=True)
    M.verify(iso, M.ISO_SHA)
    M.build(work, args.apks.resolve(), False, True, stage_gtk_only=True)
    bundle = work / 'bundle'
    M.sp.run(['zig', 'cc', '-target', 'x86_64-linux-musl', '-dynamic', '-O2', '-Wall', '-Wextra', '-Werror',
              '-I', work/'deps/usr/include', HERE/'sclereid-m2-dnd-client.c', bundle/'libwayland-client.so.0',
              '-o', bundle/'dnd-client'], cwd=work, check=True, timeout=600)
    M.sp.run(['bsdtar', '-czf', 'probe.tar', '--format', 'ustar', '-C', bundle, 'bridge', 'dnd-client', 'xkb',
              'libwayland-client.so.0', 'libwayland-server.so.0', 'libffi.so.8', 'libxkbcommon.so.0'], cwd=work, check=True)
    with (work/'probe.tar').open('ab') as f:
        f.write(bytes(-f.tell() % 512))
    with (work/'region').open('xb') as f:
        f.truncate(M.REGION_BYTES)
    print("Compiling panel…", flush=True)
    M.sp.run(['swiftc', HERE/'sclereid-m2-dnd.swift', '-o', work/'panel'], cwd=work, check=True, timeout=600)
    return M.vm_command(work, iso, ports=2, block_payload=True) + [
        '-drive', 'if=virtio,format=raw,readonly=on,file=probe.tar']


def boot(work, vm, port, side):
    console = M.Reader(vm.stdout.fileno())
    console.until(b'localhost login:', 180)
    vm.stdin.write(b'root\n')
    console.until(b'localhost:~# ', 10)
    vm.stdin.write(b'stty -echo\n')
    console.until(b'localhost:~# ', 10)
    old = os.getcwd()
    try:  # macOS sockaddr_un path limit
        os.chdir(work)
        for sock, name in [(port, 'frames'), (side, 'frames1')]:
            sock.settimeout(20)
            sock.connect(name)
    finally:
        os.chdir(old)
    vm.stdin.write(b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_blk && mdev -s && apk add --no-network e2fsprogs && mkfs.ext4 -F -b 4096 /dev/pmem0 && mount -o dax=always /dev/pmem0 /mnt && mkdir -m 700 /tmp/m2 /tmp/bridge && tar -xzf /dev/vda -C /tmp/bridge && echo DND_READY\n')
    console.until(b'DND_READY\r\n', 90)
    vm.stdin.write(START)
    return console


def run(work, args):
    cmd = prepare(work, args)
    print("Booting Alpine…", flush=True)
    with M.child(cmd, work) as vm, socket.socket(socket.AF_UNIX) as port, socket.socket(socket.AF_UNIX) as side:
        console = boot(work, vm, port, side)
        guest = M.Channel(port, 1, M.pb.KEYBOARD)

        def event(kind):
            while True:
                fields = guest.until(b'\n', 20).decode().split()
                if fields[0] == 'PIXELS':
                    guest.send('surfaceAck', surface=fields[1], sequence=fields[2])
                if fields[0] == kind:
                    return fields
                if fields[0] not in ('PIXELS', 'LIMITS'):
                    raise RuntimeError('unexpected guest event: '+fields[0])

        sid = event('OPEN')[1]
        event('PIXELS')
        guest.send('focus', surface=sid)
        side.settimeout(4)

        def reply():
            packet = bytearray()
            while len(packet) < PACKET.size:
                chunk = side.recv(PACKET.size-len(packet))
                if not chunk:
                    raise EOFError('probe disconnected')
                packet.extend(chunk)
            op, x, y, n, data = PACKET.unpack(packet)
            if x or y or n > 96 or any(data[n:]) or (op == b'T') != bool(n) or b'\0' in data[:n]:
                raise ValueError('invalid probe response')
            data[:n].decode('utf-8')
            return op if not n else b'T '+base64.b64encode(data[:n])

        if reply() != b'R':
            raise RuntimeError('probe not enabled')
        if args.check:
            for packet in [PACKET.pack(b'E', 1, 1, len(t), t) for t in (b'', b'\0', b'\xff', b'x'*97)] + [
                    PACKET.pack(b'E', 480, 0, 1, b'a'), PACKET.pack(b'D', 0, 0, 0, b''), PACKET.pack(b'C', 0, 0, 0, b'')]:
                side.sendall(packet)
                if reply() != b'N':
                    raise RuntimeError('bad drag accepted')
        print('DND_READY: one Wayland surface, COPY only', flush=True)
        outgoing = False
        with M.child([work/'panel', '--native-dnd'] + (['--check'] if args.check else []), work) as ui:
            while True:
                line = ui.stdout.readline(256)
                if not line:
                    break
                op, sx, sy, *payload = line.split()
                x, y = int(sx), int(sy)
                if op == b'B':
                    guest.send_commands(f'I {sid} M {x} {y}\nI {sid} B 1 1\n'.encode())
                    result = reply()
                    outgoing = result.startswith(b'T ')
                    if not outgoing:
                        guest.send_commands(f'I {sid} B 0 0\n'.encode())
                else:
                    text = base64.b64decode(payload[0], validate=True) if payload else b''
                    if len(text)>96 or op not in (b'E', b'M', b'D', b'C', b'X'):
                        raise ValueError('invalid panel request')
                    side.sendall(PACKET.pack(op, x, y, len(text), text))
                    result = reply()
                    if args.check and result == b'Y':
                        marker = {b'D': b'RECEIVED', b'C': b'FINISHED', b'M': b'MOTION',
                                  b'X': b'CANCELLED' if outgoing else b'LEAVE'}.get(op)
                        if marker:
                            console.until(b'CLIENT_'+marker+b'\r\n', 4)
                    if outgoing:
                        guest.send_commands(f'I {sid} B 0 0\n'.encode())
                        console.until(b'CLIENT_UP\r\n', 4)
                        outgoing = False
                ui.stdin.write(result+b'\n')
            if ui.wait(5):
                raise RuntimeError('AppKit probe failed')
        guest.send('close', surface=sid)
        event('CLOSED')
        guest.send('stop')
        event('DONE')
        console.until(b'DND_CLEAN\r\n', 10)
        vm.stdin.write(b'poweroff\n')
        guest.expect_eof()
        if vm.wait(20):
            raise RuntimeError('VM failed')
        print('DND_CHECK_OK' if args.check else 'DND_CLEAN_OK')


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--native-dnd', action='store_true', required=True)
    p.add_argument('--check', action='store_true')
    p.add_argument('--apks', type=Path, required=True)
    p.add_argument('iso', type=Path)
    args = p.parse_args()
    root = Path(os.environ['COMMANDCODE_SCRATCHPAD'])/'dnd'
    root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root) as d:
        run(Path(d), args)
