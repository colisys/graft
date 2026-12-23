"""Real GTK3 A/B on HVF. Run from m2: python3 -B -m session.replay ISO --apks DIR."""
import argparse
import difflib
import hashlib
import importlib.util
import os
from pathlib import Path
import re
import select
import subprocess as sp
import tempfile
import time

from .host import Channel, pb

HERE = Path(__file__).resolve().parents[1]
REV = '6dbcf20957b2c9540f9c7d2deae9405b8af83ede'
spec = importlib.util.spec_from_file_location('m2', HERE / 'sclereid-m2.py')
m2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m2)


def build(work, packages):
    old = work / 'old'
    old.mkdir()
    for suffix in ('guest.c', 'shared.h', 'xdg.h', 'dmabuf.h'):
        name = 'sclereid-m2-' + suffix
        (old / name).write_bytes(sp.check_output(['git', 'show', f'{REV}:docs/sclereid/m2/{name}'], cwd=HERE))
    m2.build(work, packages, False, True, stage_gtk_only=True)
    usr = work / 'deps/usr'
    libs = ['libwayland-client.so.0', 'libwayland-server.so.0', 'libffi.so.8', 'libxkbcommon.so.0']
    sp.run(['zig', 'cc', '-target', 'x86_64-linux-musl', '-dynamic', '-std=c11', '-O2',
            '-Wall', '-Wextra', '-Werror', '-I', usr / 'include', old / 'sclereid-m2-guest.c',
            *(usr / 'lib' / lib for lib in libs), '-o', work / 'bundle/legacy'], cwd=work, check=True)
    sp.run(['bsdtar', '-czf', 'gtk.tar', '--format', 'ustar', '-C', 'bundle', '.'], cwd=work, check=True)


def check(ok, context):
    if not ok:
        raise ValueError(context)


def trial(vm, port, region, console, binary):
    print('RUN', binary, flush=True)
    vm.stdin.write((
        '(export M2_GTK_KEYBOARD=1 M2_GTK_MENU_DEPTH=7 M2_OUTPUT_SCALE=1 M2_GTK_RESIZE_TRACE=1 '
        'XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2 LD_LIBRARY_PATH=/tmp/bridge '
        'XKB_CONFIG_ROOT=/tmp/bridge/xkb XDG_DATA_DIRS=/tmp/bridge/share; '
        'cd /tmp/bridge; set -- /dev/vport*p1; exec 3<>"$1"; '
        f'./{binary} shared-popup <&3 >&3 & server=$!; '
        'for i in 1 2 3 4 5; do test -S /tmp/m2/m2 && break; sleep 1; done; '
        './gtk-client 3>&- && echo CLIENT_OK && wait "$server" && '
        'test ! -e /tmp/m2/m2 && test ! -e /tmp/m2/m2.lock && echo CLEAN)\n'
    ).encode())
    legacy = binary == 'legacy'
    stream = m2.Reader(port.fileno()) if legacy else Channel(port, 1, pb.KEYBOARD)
    trace, serial = [], []
    slots, sequences, owners = {}, {}, {}

    def record(line):
        print(line, flush=True)
        trace.append(line)

    def send(line):
        record('> ' + line)
        (port.sendall if legacy else stream.send_commands)((line + '\n').encode())

    def event():
        try:
            line = stream.until(b'\n', 10).decode()
        except (TimeoutError, EOFError):
            while select.select([console.fd], [], [], 0)[0]:
                chunk = console.read()
                if not chunk:
                    break
                console.buffer += chunk
            print(console.buffer[-4096:])
            raise
        record('< ' + line)
        op, *args = line.split()
        if op == 'PIXELS':
            sid, seq, slot, w, h, scale = map(int, args)
            check(seq == sequences.get(sid, 0) + 1 and 0 <= slot < 8 and scale == 1, line)
            check(0 < w <= 640 and 0 < h <= 480 and sid in owners, line)
            check(slots.setdefault(sid, slot) == slot and len(set(slots.values())) == len(slots), slots)
            sequences[sid] = seq
            marker = m2.MARKER[:-1] + bytes([33 + slot])
            offset = region.find(marker)
            check(offset >= 0 and offset % 4096 == 0 and region.find(marker, offset+1) < 0, line)
            start = offset + len(marker)
            pixels = region[start:start+w*h*4]
            check(len(pixels) == w*h*4 and any(pixels[slice(3, None, 4)]), line)
            record('DAX ' + hashlib.sha256(pixels).hexdigest())
            send(f'ACK {sid} {seq}')
        elif op in ('OPEN', 'POPUP'):
            sid = int(args[0])
            parent = int(args[1]) if op == 'POPUP' else None
            check(sid not in sequences and sid not in owners and (parent is None or parent in owners), line)
            owners[sid] = parent
        elif op == 'CLOSED':
            sid = int(args[0])
            check(sid in owners and sid not in owners.values(), line)
            del owners[sid]
            del slots[sid]
        else:
            check(line == 'DONE', line)
        return line

    def settle():
        deadline = time.monotonic() + 10
        while stream.buffer or select.select([port], [], [], .45)[0]:
            check(time.monotonic() < deadline, 'continuous frames')
            event()

    def expect(prefix):
        deadline = time.monotonic() + 10
        while True:
            line = console.until(b'\n', max(0, deadline-time.monotonic())).decode(errors='replace').strip()
            print('#', line, flush=True)
            if line.startswith('GTK_'):
                serial.append(line)
            if line.startswith(prefix):
                return

    opened, sid = event().split()
    root = int(sid)
    check(opened == "OPEN" and root >> 16 == 1, root)

    def seat(*ops):
        for op in ops:
            send(f'I {root} {op}')

    def key(code):
        seat(f'K {code} 1', f'K {code} 0')
        settle()

    def child(parent):
        while not any(owners[s] == parent for s in slots):
            event()
        settle()
        sid, = [s for s in slots if owners[s] == parent]
        return sid

    while root not in slots:
        event()
    settle()
    send(f'W {root} -20 -10 1200 800')
    seat('F', 'M 32 16')
    settle()
    seat('B 1 11')
    settle()
    seat('B 0 11')
    settle()
    key(15)
    expect('GTK_FOCUS SECOND')
    seat('K 42 1')
    key(15)
    expect('GTK_FOCUS FIRST')
    seat('L 0')
    expect(f'GTK_KEY_INPUT {root} 42 0')
    settle()  # keep the blur paint observable before refocusing
    seat('F')
    settle()
    seat('M 24 80', 'P 274 1', 'P 274 0', 'S -120 240')
    expect('GTK_INPUT A scroll -0.1 0.2')
    settle()
    key(30)
    seat('R 160 112')
    event()
    settle()
    check(any(t.startswith(f'< PIXELS {root} ') and t.endswith(' 160 112 1') for t in trace), trace)
    for cancel in (True, False):
        seat('D 96 48', 'U 96 48')
        chain = [child(root)]
        key(108)
        expect('GTK_MENU SELECT BRANCH')
        for _ in range(6):
            key(106)
            chain.append(child(chain[-1]))
        if cancel:
            seat('M 32 20', 'B 1 12', 'B 0 12')
            expect(f'GTK_GRAB swallowed up {root}')
        else:
            key(105)
            for sid in reversed(chain[3:]):
                key(105)
                while sid in owners:
                    event()
            check(set(owners) == {root, *chain[:3]}, owners)
            key(106)
            parent = chain[2]
            for _ in range(4):
                key(106)
                parent = child(parent)
                check(parent not in chain, owners)
            key(28)
            expect('GTK_MENU ACTION')
        while len(owners) > 1:
            event()
        settle()
        check(list(owners) == [root], owners)
    seat('C 0 0')
    while root in owners:
        event()
    expect('CLIENT_OK')
    send('STOP')
    check(event() == 'DONE', trace)
    expect('CLEAN')
    return trace, serial


def validate(trace, serial):
    # Compositor and GTK diagnostics share stderr; check each emitter's order
    # independently of when the host drained that pipe relative to the DAX port.
    edges = []
    for line in trace:
        if line.startswith('> I '):
            op, *args = line.split()[3:]
            if op == 'K':
                edges.append(tuple(map(int, args)))
            elif op == 'L':
                edges.append((42, 0))  # blur synthesizes Shift up
    keys, grabs, inputs = [], [], []
    for line in serial:
        if line.startswith('GTK_KEY_SERIAL '):
            keys.append(tuple(map(int, re.findall(r'\d+', line))))
        elif line.startswith('GTK_KEY_INPUT '):
            inputs.append(tuple(map(int, line.split()[1:])))
        elif re.match(r'GTK_GRAB (ROOT|SUBMENU) begin ', line):
            grabs.append(tuple(map(int, re.findall(r'\d+', line))))
    check([k[:3] for k in keys] == inputs, keys)
    check([k[1:3] for k in keys] == edges, (edges, keys))
    numbers = [k[-1] for k in keys]
    check(numbers == sorted(set(numbers)) and numbers[0] > 0, numbers)
    popups = [tuple(map(int, t.split()[2:4])) for t in trace if t.startswith('< POPUP ')]
    check(len(popups) == 18 and [g[:2] for g in grabs] == popups, grabs)
    check(all(g[-1] > 0 for g in grabs), grabs)
    root = int(trace[0].split()[2])
    released = {(sid, number) for sid, code, down, number in keys if not down and code in (106, 108)}
    for _, parent, number in grabs:
        if parent != root:
            check((parent, number) in released, (parent, number))
    check([t for t in serial if t.startswith('GTK_FOCUS ')] ==
          ['GTK_FOCUS FIRST', 'GTK_FOCUS SECOND', 'GTK_FOCUS FIRST', 'GTK_FOCUS NONE'], serial)
    check([t for t in serial if t.startswith('GTK_INPUT A key ')] ==
          [f'GTK_INPUT A key {edge} {symbol}' for edge, symbol in
           [(8, 65289), (9, 65289), (8, 65505), (8, 65056), (9, 65056), (9, 65505), (8, 97), (9, 97)]], serial)
    mapped = [sid for sid, _ in popups]
    closed = [int(t.split()[2]) for t in trace if t.startswith('< CLOSED ')]
    # Cancel first tree; retreat second; close replacement branch and survivors.
    expected = []
    for branch in (mapped[:7], mapped[10:14], mapped[14:], mapped[7:10]):
        expected.extend(reversed(branch))
    check(closed == expected + [root], closed)
    check(serial.count('GTK_MENU ACTION') == 1 and serial.count('GTK_MENU OPEN') == 2, serial)
    check(not any('REJECT' in line for line in serial), serial)
    print('key serials:', numbers, 'grab serials:', [g[-1] for g in grabs])


def fixed(vm, port, region, console, binary):
    """Fixed two-frame ACK script, same real Wayland client on both servers."""
    print('FIXED', binary, flush=True)
    vm.stdin.write((
        '(export M2_OUTPUT_SCALE=1 XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2 LD_LIBRARY_PATH=/tmp/bridge; '
        'cd /tmp/bridge; set -- /dev/vport*p1; exec 3<>"$1"; '
        f'./{binary} shared-popup <&3 >&3 & server=$!; '
        'for i in 1 2 3 4 5; do test -S /tmp/m2/m2 && break; sleep 1; done; '
        './bridge client-popup 3>&- && wait "$server" && '
        'test ! -e /tmp/m2/m2 && test ! -e /tmp/m2/m2.lock && echo FIXED_OK)\n'
    ).encode())
    legacy = binary == 'legacy'
    stream = m2.Reader(port.fileno()) if legacy else Channel(port, 1, pb.POPUP)
    trace = []

    def take(prefix):
        line = stream.until(b'\n', 15).decode()
        print('<', line, flush=True)
        check(line.split()[:len(prefix.split())] == prefix.split(), line)
        trace.append('< ' + line)
        return line.split()

    def send(line):
        print('>', line, flush=True)
        trace.append('> ' + line)
        (port.sendall if legacy else stream.send_commands)((line + '\n').encode())

    def frame(sid, w, h):
        _, _, _, slot, width, height, scale = take(f'PIXELS {sid} 1')
        check((int(width), int(height), scale) == (w, h, '1'), trace)
        marker = m2.MARKER[:-1] + bytes([33 + int(slot)])
        offset = region.find(marker)
        check(offset >= 0 and offset % 4096 == 0 and region.find(marker, offset+1) < 0, trace)
        start = offset + len(marker)
        red, green, blue, white = map(bytes.fromhex, ('0000ffff', '00ff00ff', 'ff0000ff', 'ffffffff'))
        x, y = w // 2, h // 2
        check(region[start:start+w*h*4] == (red*x + green*(w-x))*y + (blue*x + white*(w-x))*(h-y), trace)
        send(f'ACK {sid} 1')

    _, parent = take('OPEN')
    frame(parent, 64, 48)
    _, popup, owner, _, _, w, h = take('POPUP')
    check(owner == parent and popup != parent, trace)
    frame(popup, int(w), int(h))
    for sid in (popup, parent):
        send(f'I {sid} C 0 0')
        take(f'CLOSED {sid}')
    send('STOP')
    take('DONE')
    console.until(b'FIXED_OK\r\n', 15)
    return trace


def observations(trace, serial):
    """Keep all control/lifecycle order; distinguish duplicate paints from changes."""
    validate(trace, serial)
    controls, frames, acks = [], {}, []
    for i, line in enumerate(trace):
        if line.startswith('< PIXELS '):
            _, _, sid, seq, slot, w, h, scale = line.split()
            check(trace[i+1].startswith('DAX ') and trace[i+2] == f'> ACK {sid} {seq}', trace[i:i+3])
            history = frames.setdefault(sid, [])
            paint = (slot, w, h, scale, trace[i+1])
            if not history or paint != history[-1]:
                history.append(paint)
        elif line.startswith('> ACK '):
            acks.append(line)
        elif not line.startswith('DAX '):
            controls.append(line)
    # GTK and compositor write independently. Preserve order within each source.
    app, compositor = [], []
    for line in serial:
        if line.startswith('GTK_BURST '):
            # Resize diagnostics contain the raw frame counter, checked above.
            fields = line.split()
            fields[3] = '<frame>'
            line = ' '.join(fields)
        if line.startswith(('GTK_INPUT ', 'GTK_FOCUS ', 'GTK_MENU ', 'GTK_WAYLAND_')):
            app.append(line)
        else:
            compositor.append(line)
    print('raw ACKs', len(acks), digest(acks))
    return dict(controls=controls, application=app, compositor=compositor,
                paints=[f'{sid} {paint}' for sid, history in frames.items() for paint in history])


def digest(rows):
    return hashlib.sha256('\n'.join(rows).encode()).hexdigest()


def compare_results(left, right):
    a, b = observations(*left), observations(*right)
    for label, rows in a.items():
        print(label, len(rows), len(b[label]), digest(rows))
        if rows != b[label]:
            print('\n'.join(difflib.unified_diff(rows, b[label], 'legacy', 'v2', lineterm='')))
    print('GTK_RAW_ACK_EQUAL', [t for t in left[0] if t.startswith('> ACK ')] ==
          [t for t in right[0] if t.startswith('> ACK ')])
    print('GTK_RAW_WIRE_DAX_EQUAL', left[0] == right[0])
    check(a == b, 'application replay mismatch')
    print('GTK_APPLICATION_OK')


def compare(work, vm, port, region, console, **kwargs):
    first, second = [fixed(vm, port, region, console, b) for b in ('legacy', 'bridge')]
    check(first == second, (first, second))
    print('FIXED_ACK_OK', flush=True)
    vm.stdin.write(b'mkdir -p ~/.config/gtk-3.0; '
                   b'printf "[Settings]\\ngtk-enable-animations=false\\n" > ~/.config/gtk-3.0/settings.ini; '
                   b'LD_LIBRARY_PATH=/tmp/bridge /tmp/bridge/update-mime-database /tmp/bridge/share/mime && echo MIME_OK\n')
    console.until(b'MIME_OK\r\n', 15)
    left, right = [trial(vm, port, region, console, b) for b in ('legacy', 'bridge')]
    vm.stdin.write(b'poweroff\n')
    check(not vm.wait(timeout=20), 'poweroff')
    compare_results(left, right)
    print('REPLAY_OK')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('iso', type=Path)
    parser.add_argument('--apks', type=Path)
    args = parser.parse_args()
    m2.verify(args.iso, m2.ISO_SHA)
    work = Path(tempfile.mkdtemp(dir=os.environ['TMPDIR']))
    print(work, flush=True)
    build(work, args.apks)
    m2.run(work, args.iso.resolve(), False, 1, 3, False, gtk_menu_input=True, menu_driver=compare)


if __name__ == '__main__':
    main()
