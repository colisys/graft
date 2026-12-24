#!/usr/bin/env python3
"""Offline Qt Widgets input via real AppKit callbacks on the v2 KEYBOARD lane."""

import argparse
import base64
import mmap
import os
from pathlib import Path
import runpy
import socket
import tempfile
from types import SimpleNamespace

M = SimpleNamespace(**runpy.run_path(str(Path(__file__).with_name("sclereid-m2.py"))))
# Payloads shared by the client source below and the host assertions.
CROSS, THIRD, EARLY = "M2-交换", "M2-未读-Ω", "M2-early"
CLIENT = """import sys
receiver=len(sys.argv)>1
secondary=len(sys.argv)>2
first="M2-你好-λ"*300
second="R"*4096
cross="M2-交换"
third="M2-未读-Ω"
early="M2-early"
from PySide6.QtWidgets import QApplication,QLineEdit
from PySide6.QtCore import Qt,qVersion,QMimeData
from PySide6.QtGui import QDrag
app=QApplication([])
assert app.platformName() == 'wayland'
class Field(QLineEdit):
 closing=False
 def mousePressEvent(self,e):
  print('QT_PRESS',int(e.position().x()),int(e.position().y()),e.button().name,flush=True);super().mousePressEvent(e)
  if e.position().x() in (48,96,128):
   drag=QDrag(self);data=QMimeData();data.setText('m2-drag-交换');drag.setMimeData(data)
   print('QT_DRAG_RESULT',drag.exec(Qt.CopyAction).name,flush=True)
   if self.closing: app.quit()
 def mouseReleaseEvent(self,e):
  print('QT_RELEASE',int(e.position().x()),int(e.position().y()),e.button().name,flush=True);super().mouseReleaseEvent(e)
 def keyPressEvent(self,e):
  super().keyPressEvent(e)
  if e.key()==Qt.Key_F2: self.setMaximumSize(270,155);self.update()
  if e.key()==Qt.Key_A: print('QT_DOWN',e.text(),self.text(),self.hasFocus(),e.modifiers().name,flush=True)
 def keyReleaseEvent(self,e):
  super().keyReleaseEvent(e)
  if e.key()==Qt.Key_A:
   print('QT_UP',e.text(),self.text(),flush=True);app.clipboard().setText(first);open("/tmp/start-reader","w").close()
  if not receiver and e.key()==Qt.Key_B: app.clipboard().setText(second)
  if not receiver and e.key()==Qt.Key_D: app.clipboard().setText("Qt出")
  if not receiver and e.key()==Qt.Key_C: app.clipboard().setText(second+"!")
  if not receiver and e.key()==Qt.Key_Z: app.clipboard().setText(third)
  if receiver and e.key()==Qt.Key_X: app.clipboard().setText(cross)
  if receiver and not secondary and e.key()==Qt.Key_Y: open("/tmp/start-reader2","w").close()
  if e.key()==Qt.Key_V:
   data=app.clipboard().text()
   tag={first:"first",second:"second","":"empty","Mac入":"native",cross:"cross"}.get(data,"BAD")
   print("QT_READ",tag,len(data.encode()),flush=True)
 def dragEnterEvent(self,e):
  if receiver and e.mimeData().hasText(): e.acceptProposedAction();print("QT_DRAG_ENTER",flush=True)
 def dragMoveEvent(self,e):
  if receiver: e.acceptProposedAction()
 def dragLeaveEvent(self,e):
  print("QT_DRAG_LEAVE",flush=True);super().dragLeaveEvent(e)
 def dropEvent(self,e):
  text=e.mimeData().text();assert text=="m2-drag-交换";e.acceptProposedAction();print("QT_TEXT_DROP",len(text.encode()),flush=True)
 def closeEvent(self,e):
  self.closing=True;print('QT_CLOSE',flush=True);super().closeEvent(e)
w=Field();w.setAcceptDrops(receiver);w.setWindowFlags(Qt.Window|Qt.FramelessWindowHint);w.setMinimumSize(116,62);w.setMaximumSize(310,190);w.resize(160,80);w.show()
# The third client is never focused and holds no input serial: the bridge must
# refuse this publication instead of taking it from a background client.
if secondary: app.clipboard().setText(early);print('QT_READER2_START',flush=True)
print('QT_VERSION',qVersion(),flush=True);raise SystemExit(app.exec())
"""
assert all(p in CLIENT for p in (CROSS, THIRD, EARLY))


def prepare(work, iso, apks, qt, client):
    M.verify(iso, M.ISO_SHA)
    M.build(work, apks, False)
    (work / "bundle/field.py").write_text(client)
    M.sp.run(
        ["bsdtar", "-cf", work / "bridge.tar", "-C", work / "bundle", "."], check=True
    )
    packages = []
    for entry in (
        Path(__file__).with_name("sclereid-m2-qt.lock").read_text().splitlines()
    ):
        digest, _, name = entry.split()
        M.verify(qt / name, digest)
        packages.append(name)
    M.sp.run(["bsdtar", "-cf", work / "qt.tar", "-C", qt, *packages], check=True)
    cmd = M.vm_command(work, iso, block_payload=True)
    cmd[cmd.index("-m") + 1] = "4G,slots=1,maxmem=5G"
    for disk in ["bridge.tar", "qt.tar"]:
        cmd += ["-drive", "if=virtio,format=raw,readonly=on,file=" + disk]
    return cmd


def boot(work, vm, port):
    c = M.Reader(vm.stdout.fileno())
    c.until(b"localhost login:", 90)
    vm.stdin.write(b"root\n")
    c.until(b"localhost:~# ", 10)
    vm.stdin.write(b"stty -echo\n")
    c.until(b"localhost:~# ", 10)
    vm.stdin.write(
        b'modprobe virtio_pmem && modprobe nd_pmem && modprobe ext4 && modprobe virtio_console && modprobe virtio_blk && mdev -s && apk add --no-network e2fsprogs && mkfs.ext4 -F -b 4096 /dev/pmem0 && mount -o dax=always /dev/pmem0 /mnt && mkdir -m 700 /tmp/m2 /tmp/bridge /qt /pkgs && tar -xf /dev/vda -C /tmp/bridge && tar -xf /dev/vdb -C /pkgs && (set -e; for f in /pkgs/*.apk; do apk verify "$f"; gzip -dc "$f" | tar -xf - -C /qt; done) && mkdir -p /qt/tmp /qt/dev /qt/proc && for d in tmp dev proc; do mount --bind /$d /qt/$d || exit 1; done && echo QT_READY\n'
    )
    c.until(b"QT_READY\r\n", 120)
    old = os.getcwd()
    os.chdir(work)
    try:
        port.settimeout(20)
        port.connect("frames")
    finally:
        os.chdir(old)
    return c


MANUAL_CLIENT = """from PySide6.QtWidgets import QApplication, QLineEdit
from PySide6.QtCore import Qt, qVersion
app = QApplication([])
assert app.platformName() == 'wayland'
class Field(QLineEdit):
    def keyPressEvent(self, e):
        if e.key() == Qt.Key_F4:
            print('QT_MANUAL_QUIT', flush=True)
            self.close()
            return
        if e.key() == Qt.Key_F2:
            self.setMaximumSize(270, 155)
            self.update()
        if e.key() == Qt.Key_F3:
            # Above the DAX slot: exercise the host cap, not the app maximum.
            self.setMaximumSize(1600, 1200)
            self.update()
        super().keyPressEvent(e)
    def closeEvent(self, e):
        print('QT_CLOSE', flush=True)
        super().closeEvent(e)
w = Field()
w.setContextMenuPolicy(Qt.NoContextMenu)
w.setWindowFlags(Qt.Window | Qt.FramelessWindowHint)
w.setMinimumSize(116, 62)
w.setMaximumSize(310, 190)
w.setPlaceholderText('F2: cap  F4: quit')
w.resize(160, 80)
w.show()
print('QT_VERSION', qVersion(), flush=True)
raise SystemExit(app.exec())
"""


def run(work, iso, apks, qt, manual=False):
    cmd = prepare(work, iso, apks, qt, MANUAL_CLIENT if manual else CLIENT)
    with (work / "region").open("xb+") as f:
        f.truncate(M.REGION_BYTES)
        with (
            mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as region,
            M.child(cmd, work) as vm,
            socket.socket(socket.AF_UNIX) as port,
        ):
            c = boot(work, vm, port)
            vm.stdin.write(
                b'(export XDG_RUNTIME_DIR=/tmp/m2 WAYLAND_DISPLAY=m2; set -- /dev/vport*p1; exec 3<>"$1"; M2_PRIVATE_CLIPBOARD=1 M2_GTK_KEYBOARD=1 M2_ROOT_GEOMETRY=1 M2_OUTPUT_SCALE=1 XKB_CONFIG_ROOT=/qt/usr/share/X11/xkb LD_LIBRARY_PATH=/tmp/bridge /tmp/bridge/bridge shared-popup <&3 >&3 & server=$!; for i in 1 2 3 4 5; do test -S /tmp/m2/m2 && break; sleep 1; done; export QT_QPA_PLATFORM=wayland QT_WAYLAND_CLIENT_BUFFER_INTEGRATION=shm QT_WAYLAND_DISABLE_WINDOWDECORATION=1; '
                + (b'' if manual else b'(while test ! -f /tmp/start-reader; do sleep 0.1; done; chroot /qt /usr/bin/python3 /tmp/bridge/field.py reader; echo QT_READER_RC=$?) 3>&- & reader=$!; (while test ! -f /tmp/start-reader2; do sleep 0.1; done; chroot /qt /usr/bin/python3 /tmp/bridge/field.py reader target; echo QT_READER2_RC=$?) 3>&- & reader2=$!; ')
                + b'chroot /qt /usr/bin/python3 /tmp/bridge/field.py 3>&-; echo QT_RC=$?; '
                + (b'' if manual else b'wait "$reader"; wait "$reader2"; ')
                + b'wait "$server" && test ! -e /tmp/m2/m2 && test ! -e /tmp/m2/m2.lock && echo QT_CLEAN)\n'
            )
            guest = M.Channel(port, 1, M.pb.KEYBOARD)
            if manual:
                relay = runpy.run_path(str(Path(__file__).with_name("sclereid-m2-electron.py")))["manual_root"]
                with M.menu_host([work / "window", "--menu-input-host"], work) as win:
                    relay(guest, region, win, c, "QT")
                vm.stdin.write(b"poweroff\n")
                guest.expect_eof()
                if vm.wait(20) != 0:
                    raise RuntimeError("Qt VM shutdown failed")
                print("QT_MANUAL_EXIT_OK", flush=True)
                return
            try:
                with M.menu_host([work / "window", "--menu-input-host"], work) as win:
                    host = M.Reader(win.stdout.fileno())

                    def command(line, reply, data=b""):
                        if line:
                            buf = memoryview(line.encode() + b"\n" + data)
                            while buf:
                                buf = buf[win.stdin.write(buf) :]
                        while True:
                            msg = host.until(b"\n", 10).decode()
                            if msg == reply:
                                return msg
                            kind, target, op, a, b = msg.split()
                            assert (kind, target) == ("INPUT", "0")
                            if root_gone:
                                continue
                            args = (
                                "" if op == "F" else " 0" if op == "L" else f" {a} {b}"
                            )
                            guest.send_commands(f"I {sid} {op}{args}\n".encode())

                    op, sid = guest.until(b"\n", 25).decode().split()
                    assert op == "OPEN"
                    seq = 0
                    root_gone = False
                    latest_limits = None
                    def next_event():
                        nonlocal latest_limits
                        while True:
                            pkt = guest.until(b"\n", 15).decode().split()
                            if pkt[0] != "LIMITS": return pkt
                            if pkt[1] == sid:
                                latest_limits = tuple(map(int,pkt[2:]))
                                command("TREE_LIMITS " + " ".join(pkt[2:]), "TREE_LIMITS_OK")
                    while True:
                        pkt = next_event()
                        if pkt == ["CLOSED", sid]:
                            break
                        op, target, n, slot, w, h, scale, x, y, cw, ch, gen = pkt
                        seq += 1
                        assert (op, target, int(n), int(scale)) == (
                            "PIXELS",
                            sid,
                            seq,
                            1,
                        )
                        assert (int(w), int(h), int(x), int(y), int(cw), int(ch)) == (
                            160,
                            80,
                            0,
                            0,
                            160,
                            80,
                        )
                        marker = M.MARKER[:-1] + bytes([M.MARKER[-1] + int(slot)])
                        offset = region.find(marker)
                        assert offset >= 0 and offset % 4096 == 0
                        start = offset + len(marker)
                        frame = region[start : start + 160 * 80 * 4]
                        if seq == 1:
                            command("PARENT 160 80", "PARENT_OK", frame)
                        command(
                            f"TREE_FRAME 0 160 80 0 0 160 80 {gen}",
                            "TREE_FRAME_OK 0",
                            frame,
                        )
                        guest.send("surfaceAck", surface=sid, sequence=seq)
                        if seq == 1:
                            assert latest_limits == (116,62,310,190), latest_limits
                            # A real Qt key handler tightens the maximum after mapping.
                            guest.send_commands(f"I {sid} F\nI {sid} K 60 1\nI {sid} K 60 0\n".encode())
                            for gen_expected, (request,expected_size) in enumerate([
                                ("TREE_ZOOM",(270,155)), ("TREE_ZOOM",(160,80)),
                                ("TREE_RESIZE 0 140",(116,140)), ("TREE_RESIZE 200 0",(200,62)),
                                ("TREE_RESIZE 1000 1000",(270,155)), ("TREE_RESIZE 160 80",(160,80))],1):
                                while gen_expected==1 and latest_limits != (116,62,270,155):
                                    commit=next_event(); assert commit[:2]==["PIXELS",sid]
                                    guest.send("surfaceAck",surface=sid,sequence=commit[2])
                                command(request,request.replace("TREE_RESIZE","TREE_RESIZE_OK").replace("TREE_ZOOM","TREE_ZOOM_OK"))
                                while True:
                                    commit=next_event(); assert commit[:2]==["PIXELS",sid]
                                    _,_,sequence,slot,ww,hh,scale,x,y,cw,ch,generation=commit
                                    mark=M.MARKER[:-1]+bytes([M.MARKER[-1]+int(slot)]); off=region.find(mark)
                                    assert off>=0 and (scale,x,y,cw,ch)==('1','0','0',ww,hh)
                                    start=off+len(mark); data=region[start:start+int(ww)*int(hh)*4]
                                    command(f"TREE_FRAME 0 {ww} {hh} 0 0 {ww} {hh} {generation}","TREE_FRAME_OK 0",data)
                                    guest.send("surfaceAck",surface=sid,sequence=sequence)
                                    if int(generation)==gen_expected and (int(ww),int(hh))==expected_size: break
                                command("TREE_SIZE",f"TREE_SIZE_OK {ww} {hh}")
                                print("QT_BOUNDS_OK",request,ww,hh,flush=True)
                            command(
                                "TREE_CLICK 0 LEFT 24 18", "TREE_CLICK_OK 0 LEFT 24 18"
                            )
                            for key, down in [(56, 1), (0, 1), (0, 0), (56, 0)]:
                                command(
                                    f"TREE_KEY {key} {down}",
                                    f"TREE_KEY_OK {key} {down}",
                                )
                            evidence = c.until(b"QT_UP A A\r\n", 12).decode()
                            print(evidence + "QT_UP A A", flush=True)
                            lines = [
                                l.removeprefix("localhost:~# ")
                                for l in evidence.splitlines()
                            ]
                            expected = [
                                "QT_VERSION 6.8.3",
                                "QT_PRESS 24 18 LeftButton",
                                "QT_RELEASE 24 18 LeftButton",
                                "QT_DOWN A A True ShiftModifier",
                            ]
                            assert [l for l in lines if l.startswith("QT_")] == expected
                            size = len(("M2-你好-λ"*300).encode())
                            c.until(f"M2_SELECTION_READY bytes={size}\r\n".encode(), 10)
                            command(
                                "TREE_CLICK 0 LEFT 48 18", "TREE_CLICK_OK 0 LEFT 48 18"
                            )
                            drag_log = c.until(b"QT_DRAG_RESULT IgnoreAction\r\n", 12)
                            # Qt and the compositor write serial independently; a
                            # local IgnoreAction need not follow the bridge log.
                            cancelled = b"event=wl_data_device.start_drag disposition=cancelled\r\n"
                            if cancelled not in drag_log:
                                c.until(cancelled, 10)
                            print("QT_DND_CANCEL_OK", flush=True)
                            break
                    def packet():
                        fields = next_event()
                        if fields[0] == "PIXELS":
                            guest.send("surfaceAck", surface=fields[1], sequence=int(fields[2]))
                        return fields
                    while True:
                        fields = packet()
                        if fields[0] == "OPEN":
                            reader = fields[1]; assert reader != sid; break
                        assert fields[:2] == ["PIXELS",sid]
                    while packet()[:2] != ["PIXELS",reader]: pass
                    for press, x in ((81, 96), (82, 128)):
                        guest.send_commands(f"I {sid} F\nI {sid} M {x} 18\nI {sid} B 1 {press}\n".encode())
                        c.until(b"M2_DRAG_READY bytes=14\r\n",10)
                        guest.send_commands(f"I {reader} M 20 24\n".encode())
                        c.until(b"QT_DRAG_ENTER\r\n",10)
                        guest.send_commands(f"I {reader} M 23 24\n".encode())
                        c.until(b"M2_DRAG_ACCEPTED_COPY\r\n",10)
                        guest.send_commands(f"I {reader} M 160 24\n".encode())
                        c.until(b"QT_DRAG_LEAVE\r\n",10)
                        if press == 81:
                            guest.send_commands(f"I {reader} B 0 0\n".encode())
                            log = c.until(b"QT_DRAG_RESULT IgnoreAction\r\n",10)
                            assert b"M2_DRAG_DROP" not in log and b"QT_TEXT_DROP" not in log
                            print("QT_DND_OUTSIDE_CANCEL_OK",flush=True)
                    guest.send_commands(f"I {reader} M 20 24\n".encode())
                    c.until(b"QT_DRAG_ENTER\r\n",10)
                    guest.send_commands(f"I {reader} M 23 24\n".encode())
                    c.until(b"M2_DRAG_ACCEPTED_COPY\r\n",10)
                    guest.send_commands(f"I {reader} B 0 0\n".encode())
                    log=c.until(b"QT_TEXT_DROP 14\r\n",10)
                    assert b"M2_DRAG_DROP" in log and b"M2_DRAG_RECEIVE bytes=14" in log
                    if b"QT_DRAG_RESULT CopyAction" not in log: c.until(b"QT_DRAG_RESULT CopyAction\r\n",10)
                    print("QT_TWO_CLIENT_TEXT_DROP_OK bytes=14 action=COPY",flush=True)
                    def key(target, code):
                        guest.send_commands(f"I {target} F\nI {target} K {code} 1\nI {target} K {code} 0\n".encode())
                    def read(tag,n,target=None):
                        key(target or reader,47)
                        evidence = c.until(f"QT_READ {tag} {n}\r\n".encode(),10)
                        if n: assert f"M2_SELECTION_RECEIVE bytes={n}".encode() in evidence
                        else: assert b"M2_SELECTION_RECEIVE" not in evidence
                        print(f"QT_READ {tag} {n}",flush=True)
                    read("first",size)
                    key(sid,48); c.until(b"M2_SELECTION_READY bytes=4096\r\n",10)
                    read("second",4096)
                    key(sid,46); c.until(b"M2_SELECTION_REJECT\r\n",10)
                    read("empty",0)
                    key(sid,32); c.until(b"M2_SELECTION_READY bytes=5\r\n",10)
                    guest.send("clipboardRead",surface=sid)
                    while True:
                        fields=packet()
                        if fields[0]=="CLIPBOARD": break
                        assert fields[0]=="PIXELS"
                    assert fields==["CLIPBOARD",sid,"Qt出".encode().hex()]
                    payload=base64.b64encode(bytes.fromhex(fields[2])).decode()
                    command("BOARD_IMPORT "+payload,"BOARD_WRITE_OK")
                    command("BOARD_POLL","BOARD_UNCHANGED")
                    native=base64.b64encode("Mac入".encode()).decode()
                    command("BOARD_NATIVE "+native,"BOARD_WRITE_OK")
                    exported=command("BOARD_POLL","BOARD_TEXT "+native).split()[1]
                    guest.send("clipboardImport",surface=sid,text=base64.b64decode(exported))
                    read("native",6)
                    command("BOARD_POLL","BOARD_UNCHANGED")
                    print("QT_PRIVATE_PASTEBOARD_BIDIRECTIONAL_OK",flush=True)
                    # A second client, owning its own input serial, replaces the
                    # selection: the snapshot must switch to its bytes and stay
                    # readable from the other client.
                    key(reader,45); c.until(f"M2_SELECTION_READY bytes={len(CROSS.encode())}\r\n".encode(),10)
                    guest.send_commands(f"I {sid} F\n".encode())
                    guest.send("clipboardRead",surface=sid)
                    while True:
                        fields=packet()
                        if fields[0]=="CLIPBOARD": break
                        assert fields[0]=="PIXELS"
                    assert fields==["CLIPBOARD",sid,CROSS.encode().hex()]
                    read("cross",len(CROSS.encode()),target=sid)
                    print("QT_TWO_CLIENT_SELECTION_REPLACE_OK",flush=True)
                    key(sid,48); c.until(b"M2_SELECTION_READY bytes=4096\r\n",10)
                    key(reader,47); c.until(b"QT_READ second 4096\r\n",10)
                    # The owner republishes and is closed below, during the drag,
                    # without any target reading this payload: the unread
                    # snapshot must not outlive the owner.
                    key(sid,44); c.until(f"M2_SELECTION_READY bytes={len(THIRD.encode())}\r\n".encode(),10)
                    guest.send_commands(f"I {sid} F\nI {sid} M 96 18\nI {sid} B 1 83\n".encode())
                    c.until(b"M2_DRAG_READY bytes=14\r\n",10)
                    guest.send_commands(f"I {reader} M 20 24\n".encode())
                    c.until(b"QT_DRAG_ENTER\r\n",10)
                    guest.send("close",surface=sid)
                    while packet() != ["CLOSED",sid]: pass
                    exit_log=c.until(b"QT_RC=0\r\n",10); assert b"QT_CLOSE" in exit_log
                    if b"QT_DRAG_LEAVE\r\n" not in exit_log:
                        exit_log += c.until(b"QT_DRAG_LEAVE\r\n",10)
                    assert b"M2_DRAG_DROP" not in exit_log and b"QT_TEXT_DROP" not in exit_log
                    print("QT_DND_SOURCE_CLOSE_OK",flush=True)
                    # A third client starts unfocused and without an input serial,
                    # then tries to publish: the bridge must refuse it, and the
                    # clipboard must still be empty after the owner exited above.
                    key(reader,21)
                    started=c.until(b"QT_READER2_START\r\n",30)
                    version=c.until(b"QT_VERSION 6.8.3\r\n",10)
                    assert f"M2_SELECTION_READY bytes={len(EARLY.encode())}".encode() not in started+version
                    # That third client is the drop target; its death during the
                    # active drag must cancel the source without a drop.
                    while True:
                        fields=packet()
                        if fields[0]=="OPEN": drop_target=fields[1]; break
                        assert fields[:2]==["PIXELS",reader],fields
                    assert drop_target not in (sid,reader)
                    while packet()[:2]!=["PIXELS",drop_target]: pass
                    # Its window is mapped, so the bridge already handled every
                    # earlier request from it, including the refused publication.
                    read("empty",0)
                    guest.send_commands(f"I {reader} F\nI {reader} M 96 18\nI {reader} B 1 85\n".encode())
                    c.until(b"M2_DRAG_READY bytes=14\r\n",10)
                    guest.send_commands(f"I {drop_target} M 20 24\n".encode())
                    c.until(b"QT_DRAG_ENTER\r\n",10)
                    guest.send("close",surface=drop_target)
                    while packet() != ["CLOSED",drop_target]: pass
                    log=c.until(b"QT_DRAG_RESULT IgnoreAction\r\n",10)
                    if b"QT_READER2_RC=0\r\n" not in log:
                        log += c.until(b"QT_READER2_RC=0\r\n",10)
                    assert b"M2_DRAG_DROP" not in log and b"QT_TEXT_DROP" not in log
                    print("QT_DND_TARGET_CLOSE_OK",flush=True)
                    guest.send("close",surface=reader)
                    while packet() != ["CLOSED",reader]: pass
                    c.until(b"QT_READER_RC=0\r\n",10)
                    print("QT_TWO_CLIENT_SELECTION_OK",flush=True)
                    guest.send("stop")
                    assert guest.until(b"\n", 10) == b"DONE"
                    c.until(b"QT_CLEAN\r\n", 10)
                    root_gone = True
                    win.stdin.close()
                    command(None, "CLEANUP_OK")
                    assert win.wait(10) == 0
            except Exception:
                try:
                    print(c.until(b"localhost:~# ", 1).decode(errors="replace"))
                except TimeoutError:
                    print(c.buffer.decode(errors="replace"))
                raise
            vm.stdin.write(b"poweroff\n")
            assert not guest.expect_eof() and vm.wait(20) == 0
            print("QT_NATIVE_INPUT_OK")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("iso", type=Path)
    p.add_argument("--apks", type=Path, required=True)
    p.add_argument("--qt-apks", type=Path, required=True)
    p.add_argument("--manual", action="store_true", help="physical input only; F2 tightens bounds, F3 relaxes them, F4 quits")
    a = p.parse_args()
    with tempfile.TemporaryDirectory(
        prefix="qt-", dir=os.environ["COMMANDCODE_SCRATCHPAD"]
    ) as d:
        run(Path(d), a.iso.resolve(), a.apks.resolve(), a.qt_apks.resolve(), manual=a.manual)
