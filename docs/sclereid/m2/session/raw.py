"""KEYBOARD negative cases using independent libwayland-client processes."""
import socket

from .host import Channel, pb

# Evdev test keys shared with enum raw_case in sclereid-m2-raw.h.
SAVE, INVALID, STALE, UTF8, TIMEOUT, HOLD = range(2, 8)
DRAG_INVALID, DRAG_STALE, DRAG_UTF8, DRAG_TIMEOUT, DRAG_HOLD, COPY, SUFFIX = range(8, 15)


def smoke(work, vm, port, region, console):
    def shell(command):
        vm.stdin.write((command + '\n').encode())

    def seen(marker):
        console.until((marker + '\r\n').encode(), 10)

    shell('export M2_GTK_KEYBOARD=1 M2_RAW=1 XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2 '
          'LD_LIBRARY_PATH=/tmp/bridge XKB_CONFIG_ROOT=/tmp/bridge/xkb; '
          'set -- /dev/vport*p1; exec 3<>"$1"; '
          '(/tmp/bridge/bridge shared-popup <&3 >&3; test $? = 2 && touch /tmp/raw-lost) & server=$!')
    stream = Channel(port, 1, pb.KEYBOARD)

    def event(kind):
        fields = stream.until(b'\n', 10).decode().split()
        if fields[0] != kind:
            raise ValueError((kind, fields))
        return fields[1:]

    def launch(name):
        shell('while ! test -S /tmp/m2/m2; do sleep 0.1; done; '
              f'/tmp/bridge/bridge client-popup 3>&- & {name}=$!')
        sid, = event('OPEN')
        surface, sequence, *_ = event('PIXELS')
        if surface != sid:
            raise ValueError('wrong raw surface')
        stream.send('surfaceAck', surface=sid, sequence=sequence)
        return sid

    def kill(name, sid):
        shell(f'kill -9 "${name}"; wait "${name}"; test $? = 137 && echo RAW_KILLED_{name}')
        if event('CLOSED') != [sid]:
            raise ValueError('wrong raw disconnect')

    def seat(sid, *commands):
        stream.send_commands(''.join(f'I {sid} {cmd}\n' for cmd in commands).encode())

    def key(code):
        seat(source, 'F', f'K {code} 1', f'K {code} 0')

    def press(code):
        key(code)
        seat(source, 'M 5 5', 'B 1')

    def enter():
        seat(target, 'M 6 6')
        seen('M2_DRAG_ACCEPTED_COPY')

    source = launch('src')
    target = launch('dst')
    key(SAVE)
    seat(target, 'F')  # expire a real serial, then refocus before replay
    for code in (INVALID, STALE, UTF8, TIMEOUT):
        key(code)
        if code == UTF8:
            seen('M2_SELECTION_REJECT')
        seen(f'RAW_CANCEL {code}')
    key(HOLD)
    seen(f'RAW_HOLD {HOLD}')
    kill('src', source)
    seen('RAW_KILLED_src')
    seat(target, 'F')
    print('RAW_SELECTION_OK invalid stale invalid-utf8 timeout source-death', flush=True)

    source = launch('src')
    for code in (DRAG_INVALID, DRAG_STALE, DRAG_UTF8, DRAG_TIMEOUT):
        press(code)
        if code == DRAG_UTF8:
            seen(f'RAW_HOLD {code}')
            enter()
            seat(target, 'M 7 7')
            seen('RAW_NO_PREFIX')
            key(SUFFIX)
        seen(f'RAW_CANCEL {code}')
        seat(source, 'B 0')
    print('RAW_DRAG_REJECT_OK invalid stale invalid-utf8 no-prefix timeout', flush=True)

    press(DRAG_HOLD)
    seen(f'RAW_HOLD {DRAG_HOLD}')
    enter()
    kill('src', source)
    seen('RAW_LEAVE')
    source = launch('src')
    press(DRAG_HOLD)
    seen(f'RAW_HOLD {DRAG_HOLD}')
    enter()
    kill('dst', target)
    seen(f'RAW_CANCEL {DRAG_HOLD}')
    seat(source, 'B 0')
    print('RAW_DRAG_DEATH_OK source-leave target-cancel', flush=True)

    target = launch('dst')
    press(COPY)
    seen('M2_DRAG_READY bytes=9')
    enter()
    seat(target, 'M 100 100')
    seen('RAW_LEAVE')
    enter()
    seat(target, 'B 0')
    seen('RAW_DROP_EXACT')
    seen('RAW_FINISHED')
    print('RAW_REENTER_OK stale=0 copy=9 finished', flush=True)

    key(HOLD)
    seen(f'RAW_HOLD {HOLD}')
    press(DRAG_HOLD)
    seen(f'RAW_HOLD {DRAG_HOLD}')
    enter()
    port.shutdown(socket.SHUT_RDWR)
    port.close()
    shell('wait; exec 3>&-; test -f /tmp/raw-lost && '
          'test ! -e /tmp/m2/m2 && test ! -e /tmp/m2/m2.lock && echo RAW_CLEAN')
    seen('SHARED_HOST_LOST abandoned=0')
    seen('RAW_CLEAN')
    shell('poweroff')
    if vm.wait(timeout=20):
        raise RuntimeError('raw VM shutdown')
    print('RAW_PORT_LOSS_OK active selection + drag; clients and server exited', flush=True)
