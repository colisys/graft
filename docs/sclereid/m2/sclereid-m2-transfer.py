#!/usr/bin/env python3
"""Manual AppKit text transfer panel backed by one real Qt Wayland client."""
import argparse
import base64
import os
from pathlib import Path
import runpy
import socket
import tempfile
from types import SimpleNamespace

HERE = Path(__file__).resolve().parent
qt = SimpleNamespace(**runpy.run_path(str(HERE / 'sclereid-m2-qt.py')))
M = qt.M
CLIENT = '''from PySide6.QtWidgets import QApplication,QLineEdit
from PySide6.QtCore import Qt
app=QApplication([])
assert app.platformName() == 'wayland'
class Field(QLineEdit):
 def keyPressEvent(self,e): pass
 def keyReleaseEvent(self,e):
  if e.key()==Qt.Key_V:
   self.setText(app.clipboard().text()); print('PASTED',flush=True)
  if e.key()==Qt.Key_C:
   app.clipboard().setText(self.text()); print('COPIED',flush=True)
w=Field('Hello from Alpine Qt'); w.setWindowFlags(Qt.Window|Qt.FramelessWindowHint); w.setFixedSize(160,80); w.show()
app.exec()
'''
START = b'''(export XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2; set -- /dev/vport*p1; exec 3<>"$1"; M2_PRIVATE_CLIPBOARD=1 M2_GTK_KEYBOARD=1 M2_ROOT_GEOMETRY=1 M2_OUTPUT_SCALE=1 XKB_CONFIG_ROOT=/qt/usr/share/X11/xkb LD_LIBRARY_PATH=/tmp/bridge /tmp/bridge/bridge shared-popup <&3 >&3 & server=$!; for i in 1 2 3 4 5; do test -S /tmp/m2/m2 && break; sleep 1; done; export QT_QPA_PLATFORM=wayland QT_WAYLAND_CLIENT_BUFFER_INTEGRATION=shm QT_WAYLAND_DISABLE_WINDOWDECORATION=1; chroot /qt /usr/bin/python3 /tmp/bridge/field.py 3>&- && wait "$server" && test ! -e /tmp/m2/m2 && test ! -e /tmp/m2/m2.lock && echo DEMO_CLEAN)\n'''


def run(work, args):
    cmd = qt.prepare(work, args.iso.resolve(), args.apks.resolve(), args.qt_apks.resolve(), CLIENT)
    panel = work / 'panel'
    M.sp.run(['swiftc', HERE/'sclereid-m2-transfer.swift', '-o', panel], check=True)
    with (work/'region').open('xb') as f:
        f.truncate(M.REGION_BYTES)
    with M.child(cmd, work) as vm, socket.socket(socket.AF_UNIX) as port:
        console = qt.boot(work, vm, port)
        vm.stdin.write(START)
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
        guest.send_commands(f'I {sid} F\n'.encode())

        def key(code):
            guest.send_commands(f'I {sid} K {code} 1\nI {sid} K {code} 0\n'.encode())

        def transfer(data=None):
            if data is not None:
                guest.send('clipboardImport', surface=sid, text=data)
                key(47)  # Qt reads QClipboard into the field
                console.until(b'PASTED\r\n', 10)
            key(46)  # Qt publishes the field; wait for guest fd capture
            console.until(b'M2_SELECTION_READY bytes=', 10)
            guest.send('clipboardRead', surface=sid)
            record = event('CLIPBOARD')
            assert record[1] == sid
            result = bytes.fromhex(record[2])
            if data is not None and result != data:
                raise RuntimeError('Qt clipboard round trip mismatch')
            return result

        assert transfer() == b'Hello from Alpine Qt'
        if args.check:
            for data in ('Drop 交换 λ'.encode(), b'x'*96):
                transfer(data)
            M.sp.run([panel, '--check'], check=True)
        else:
            with M.child([panel], work) as ui:
                ready = M.Reader(ui.stdout.fileno())
                if ready.until(b'\n', 10) != b'READY':
                    raise RuntimeError('AppKit panel did not start')
                print('READY: Sclereid text transfer — close the panel to stop.', flush=True)
                for line in ui.stdout:
                    request = line.rstrip(b'\n').split()
                    if request == [b'FETCH']:
                        result = transfer()
                    elif len(request) == 2 and request[0] == b'IMPORT':
                        result = transfer(base64.b64decode(request[1], validate=True))
                    else:
                        raise ValueError('invalid panel request')
                    ui.stdin.write(base64.b64encode(result)+b'\n')
                assert ui.wait(5) == 0
        guest.send('close', surface=sid)
        event('CLOSED')
        guest.send('stop')
        event('DONE')
        console.until(b'DEMO_CLEAN\r\n', 10)
        vm.stdin.write(b'poweroff\n')
        assert not guest.expect_eof() and vm.wait(20) == 0
        print('TRANSFER_CLEAN_OK', flush=True)


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('iso', type=Path)
    p.add_argument('--apks', type=Path, required=True)
    p.add_argument('--qt-apks', type=Path, required=True)
    p.add_argument('--check', action='store_true')
    args = p.parse_args()
    with tempfile.TemporaryDirectory(prefix='transfer-', dir=os.environ['COMMANDCODE_SCRATCHPAD']) as d:
        run(Path(d), args)
