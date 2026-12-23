"""Run from docs/sclereid/m2 with python -m unittest -v session.test_session."""
import os
from pathlib import Path
import socket
import struct
import subprocess
import tempfile
import unittest
from unittest.mock import Mock
from google.protobuf.message import DecodeError
from . import host, session_pb2 as pb

SRC = Path(__file__).resolve().parent
SID = (7 << 16) + 1


def hello(**changes):
    fields = dict(major=2, generation=7, required_capabilities=2, format=pb.BGRA8888,
                  max_message_bytes=1024, lane=pb.SHARED)
    return pb.Session(hello=pb.Hello(**(fields | changes)))


def ready(**changes):
    fields = dict(major=2, generation=7, selected_capabilities=2, format=pb.BGRA8888,
                  max_message_bytes=128, lane=pb.SHARED)
    return pb.Session(ready=pb.Ready(**(fields | changes)))


def frame(message):
    return host.frame(message, host.LIMIT)


class HostTests(unittest.TestCase):
    def test_every_wire_alternative_has_one_direction(self):
        forms={f.name for f in pb.Session.DESCRIPTOR.oneofs_by_name['payload'].fields}
        commands=set.union(*host.COMMANDS.values())
        events=set().union(*(d.keys() for d in host.EVENTS.values()))
        self.assertTrue(commands.isdisjoint(events))
        self.assertEqual(commands|events|{'hello','ready','error'},forms)

    def test_all_guest_events_by_lane(self):
        events = {
            'open': (pb.Open(surface=SID), f'OPEN {SID}'),
            'closed': (pb.Closed(surface=SID), f'CLOSED {SID}'),
            'unmap': (pb.Unmap(surface=SID), f'UNMAP {SID}'),
            'pixels': (pb.Pixels(surface=SID,sequence=9,slot=2,width=64,height=48,scale=2), f'PIXELS {SID} 9 2 64 48 2'),
            'rootPixels': (pb.RootPixels(surface=SID,sequence=9,slot=2,width=64,height=48,scale=2,x=3,y=4,content_width=25,content_height=16,configure_generation=7), f'PIXELS {SID} 9 2 64 48 2 3 4 25 16 7'),
            'popupOffset': (pb.PopupOffset(surface=SID+1,parent=SID,x=-5,y=2,delta_x=3,delta_y=-6), f'POPUP {SID+1} {SID} -5 2 3 -6'),
            'popupPlacement': (pb.PopupPlacement(surface=SID+1,parent=SID,x=-5,y=2,width=45,height=16), f'POPUP {SID+1} {SID} -5 2 45 16'),
            'move': (pb.Move(surface=SID,press_id=71), f'MOVE {SID} 71'),
            'capacity': (pb.Capacity(width=1280,height=720,scale=2), 'CAPACITY 1280 720 2'),
            'sizeLimits': (pb.SizeLimits(surface=SID,min_width=16,max_height=512), f'LIMITS {SID} 16 0 0 512'),
            'clipboardExport': (pb.ClipboardText(surface=SID,text=b'x'), f'CLIPBOARD {SID} 78'),
            'singleFrame': (pb.SingleFrame(width=64,height=48,scale=1), 'FRAME 64 48 1'),
            'animationFrame': (pb.AnimationFrame(width=64,height=48,tick=7,slot=2), 'FRAME 64 48 7 2'),
            'xdgFrame': (pb.XdgFrame(width=64,height=48,sequence=0), 'XDG_FRAME 64 48 0'),
            'xdgGone': (pb.XdgGone(), 'XDG_GONE'),
            'done': (pb.Done(), 'DONE'),
        }
        self.assertEqual(set(events), set().union(*host.EVENTS.values()))
        for lane, allowed in host.EVENTS.items():
            _, channel = self.channel(lane)
            for kind, (payload, expected) in events.items():
                with self.subTest(lane=lane,kind=kind):
                    packet = frame(pb.Session(generation=7, **{kind:payload}))
                    if kind not in allowed:
                        with self.assertRaisesRegex(ValueError,'unexpected guest event'):
                            channel.feed(packet)
                    else:
                        actual = b''.join(channel.feed(bytes([b])) for b in packet)
                        self.assertEqual(actual, (expected+'\n').encode())

    def test_split_bootstrap(self):
        sock = Mock()
        sock.recv.side_effect = [bytes([b]) for b in frame(hello(max_message_bytes=256))]
        self.assertEqual(host.negotiate(sock, 7, pb.SHARED), 256)
        sock.sendall.assert_called_once_with(frame(ready(max_message_bytes=256)))

    def channel(self, lane=pb.SHARED):
        a,b = socket.socketpair(); self.addCleanup(a.close); self.addCleanup(b.close)
        a.sendall(frame(hello(lane=lane,max_message_bytes=128)))
        c = host.Channel(b,7,lane)
        self.assertEqual(host.receive(a),ready(lane=lane))
        return a,c

    def test_atomic_batches_and_distinct_commands(self):
        for lane,text,expected in [
            (pb.ONESHOT,'ACK',pb.Session(singleAck=pb.SingleAck())),
            (pb.WESTON,'XDG_ACK 42',pb.Session(xdgAck=pb.XdgAck(sequence=42))),
            (pb.ANIMATION,'ACK 42 3',pb.Session(animationAck=pb.AnimationAck(tick=42,slot=3))),
            (pb.SHARED,'ACK 42 3',pb.Session(surfaceAck=pb.SurfaceAck(surface=42,sequence=3))),
            (pb.SHARED,'I 42 B 1 1',pb.Session(legacyButton=pb.LegacyButton(surface=42,down=1,button=1))),
            (pb.KEYBOARD,'I 42 B 1 1',pb.Session(leftButton=pb.LeftButton(surface=42,down=1,press_id=1))),
            (pb.KEYBOARD,'I 42 S -400 120',pb.Session(scroll=pb.Scroll(surface=42,dx120=-400,dy120=120))),
        ]:
            with self.subTest(text=text,lane=lane):
                a,c=self.channel(lane); expected.generation=7
                c.send_commands((text+'\n').encode()*2)
                self.assertEqual(host.receive(a),expected); self.assertEqual(host.receive(a),expected)

    def test_outgoing_role_and_batch_validation(self):
        a,c=self.channel()
        for kind in ('pixels','xdgAck','leftButton','hello','error'):
            with self.assertRaises(ValueError): c.send(kind)
        with self.assertRaises(ValueError): c.send_commands(b'STOP\nI 458753 D 1 2\n')
        a.setblocking(False)
        with self.assertRaises(BlockingIOError): a.recv(1)

    def test_private_clipboard_bounds_and_direction(self):
        a,c=self.channel(pb.KEYBOARD)
        data='来'.encode()*32
        c.send('clipboardImport',surface=SID,text=data)
        self.assertEqual(host.receive(a).clipboardImport.text,data)
        for bad in (data+b'X',b'xx\0',b'\xff'):
            with self.assertRaises(ValueError): c.send('clipboardImport',surface=SID,text=bad)
        fields=dict(surface=SID,text=data)
        self.assertEqual(c.feed(frame(pb.Session(generation=7,clipboardExport=pb.ClipboardText(**fields)))),
                         f'CLIPBOARD {SID} {data.hex()}\n'.encode())
        _,legacy=self.channel()
        with self.assertRaises(ValueError): legacy.send('clipboardRead',surface=SID)
        with self.assertRaises(ValueError): legacy.feed(frame(pb.Session(generation=7,clipboardExport=pb.ClipboardText(**fields))))

    def test_limits_are_keyboard_root_events_not_resize_commands(self):
        packet=frame(pb.Session(generation=7,sizeLimits=pb.SizeLimits(surface=SID,min_height=90,max_width=852)))
        _,c=self.channel(pb.KEYBOARD)
        self.assertEqual(c.feed(packet),f'LIMITS {SID} 0 90 852 0\n'.encode())
        _,other=self.channel(pb.SHARED)
        with self.assertRaises(ValueError): other.feed(packet)
        with self.assertRaises(ValueError): c.send('sizeLimits',surface=SID)

    def test_root_metadata_every_split_then_coalesced_lifecycle(self):
        _,c=self.channel(pb.KEYBOARD)
        q=frame(pb.Session(generation=7,rootPixels=pb.RootPixels(surface=SID,sequence=19,slot=3,width=896,height=720,scale=1,x=22,y=19,content_width=852,content_height=676,configure_generation=4)))
        r=frame(pb.Session(generation=7,closed=pb.Closed(surface=SID)))
        expected=f'PIXELS {SID} 19 3 896 720 1 22 19 852 676 4\nCLOSED {SID}\n'.encode()
        for i in range(len(q)+1): self.assertEqual(c.feed(q[:i])+c.feed(q[i:]+r),expected)
        self.assertEqual(b''.join(c.feed(bytes([b])) for b in q+r),expected)

    def test_popup_variants_are_not_interchangeable(self):
        offset = pb.Session(generation=7,popupOffset=pb.PopupOffset(
            surface=SID+1,parent=SID,x=-12,y=15,delta_x=-2,delta_y=3))
        placement = pb.Session(generation=7,popupPlacement=pb.PopupPlacement(
            surface=SID+1,parent=SID,x=-12,y=15,width=24,height=16))
        for lane,good,bad,tail in [(pb.SHARED,offset,placement,'-2 3'),
                                   (pb.POPUP,placement,offset,'24 16')]:
            _,c=self.channel(lane)
            self.assertEqual(c.feed(frame(good)),f'POPUP {SID+1} {SID} -12 15 {tail}\n'.encode())
            with self.assertRaises(ValueError): c.feed(frame(bad))

    def test_rejections(self):
        for data in [b'', b'\0'*4, struct.pack('!I',1025), struct.pack('!I',2)+b'x',
                     struct.pack('!I',1)+b'\xff', frame(ready()),
                     *(frame(hello(**c)) for c in [dict(major=1),dict(generation=8),dict(lane=pb.POPUP),
                     dict(required_capabilities=1),dict(format=0),dict(max_message_bytes=127)])]:
            a,b=socket.socketpair()
            with self.subTest(data=data),a,b:
                a.sendall(data); a.shutdown(socket.SHUT_WR)
                with self.assertRaises((EOFError,ValueError,DecodeError)): host.negotiate(b,7,pb.SHARED)

    def test_nonblocking_stale_direction_limit_and_partial_eof(self):
        a,c=self.channel(); c.sock.setblocking(False)
        self.assertIsNone(c.read())
        old=pb.Session(generation=6,done=pb.Done())
        self.assertEqual(c.feed(frame(old)),b'')
        for r in (pb.Session(generation=8,done=pb.Done()),pb.Session(done=pb.Done()),
                  pb.Session(generation=7,stop=pb.Stop()),pb.Session(generation=7,xdgGone=pb.XdgGone()),
                  pb.Session(generation=7,error=pb.Error(reason=pb.INVALID_STATE)),
                  pb.Session(generation=7,open=pb.Open(surface=65537))):
            with self.assertRaises(ValueError): c.feed(frame(r))
        for data in (b'\0',b'\0\0\0\x05\x18'):
            a,c=self.channel(); a.sendall(data); a.shutdown(socket.SHUT_WR)
            self.assertIsNone(c.read())
            with self.assertRaisesRegex(EOFError,'partial'): c.read()
        for prefix in (0,129):
            a,c=self.channel(); a.sendall(struct.pack('!I',prefix))
            with self.assertRaises(ValueError): c.read()


class NanopbTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp=tempfile.TemporaryDirectory(dir=os.getenv('COMMANDCODE_SCRATCHPAD')); cls.addClassCleanup(tmp.cleanup)
        cls.exe=Path(tmp.name)/'guest'; runtime=SRC/'nanopb'
        # Echo decoded commands only in this native interop test, never in the bridge.
        subprocess.run(['cc','-I',runtime,'-I',SRC,SRC/'guest.c',SRC/'session.pb.c',*sorted(runtime.glob('*.c')),
                        '-x','c','-','-o',cls.exe],check=True,input=b'''#include "wire.h"
#include <stdio.h>
#include <stdlib.h>
int main(int argc, char **argv) {
 if(argc!=2 || m2_session_start(7,atoi(argv[1]))) return 1;
 int byte; Record r={0}; while((byte=getchar())!=EOF) {
 int rc=m2_feed(byte,&r); if(rc<0 || (rc && m2_write(r))) return 2; }
 return m2_partial()?3:0;
}''')

    def native(self, data, lane=pb.SHARED):
        r=subprocess.run([self.exe,str(lane)],input=data,capture_output=True,timeout=5)
        bootstrap=frame(hello(lane=lane))
        self.assertTrue(r.stdout.startswith(bootstrap))
        return r.returncode,r.stdout[len(bootstrap):]

    def test_real_decoder_limits_direction_generation_and_eof(self):
        for change in [dict(major=1),dict(generation=8),dict(lane=pb.POPUP),dict(selected_capabilities=1),
                       dict(format=0),dict(max_message_bytes=1025),dict(max_message_bytes=127)]:
            self.assertEqual(self.native(frame(ready(**change))),(1,b''))
        for data in [b'',b'\0'*4,struct.pack('!I',1025),struct.pack('!I',5)+b'abc',frame(hello())]:
            self.assertEqual(self.native(data),(1,b''))
        for data,rc in [(b'\x00',3),(b'\0\0\0\x05\x18',3),(struct.pack('!I',129),2),
                        (frame(pb.Session(generation=7,done=pb.Done())),2),
                        (frame(pb.Session(generation=7,error=pb.Error(reason=pb.INVALID_STATE))),2),
                        (frame(pb.Session(generation=8,stop=pb.Stop())),2),
                        (frame(pb.Session(stop=pb.Stop())),2),
                        (frame(pb.Session(generation=6,stop=pb.Stop())),0)]:
            self.assertEqual(self.native(frame(ready())+data),(rc,b''))

    def test_python_to_native_wire_parity_all_commands(self):
        commands=[(pb.SHARED,t) for t in ('STOP','ACK 458753 34','I 458753 M -4 3','I 458753 L 0','I 458753 K 42 1',
            'I 458753 B 1 1','I 458753 W 1 -120','I 458753 R 852 676','I 458753 C 0')]
        commands += [(pb.KEYBOARD,t) for t in ('W 458753 -32 -5 1440 900','I 458753 B 1 35','I 458753 F','I 458753 P 274 0',
            'I 458753 S -240 360','I 458753 D -4 55','I 458753 U 4 5')]
        commands += [(pb.ONESHOT,'ACK'),(pb.ANIMATION,'ACK 105 3'),(pb.WESTON,'XDG_ACK 11'),(pb.WESTON,'XDG_SIZE 320 280'),(pb.WESTON,'XDG_CLOSE')]
        records=[host.command(t,l,7) for l,t in commands]
        records.append(pb.Session(generation=7,clipboardRead=pb.ClipboardRead(surface=SID)))
        records.append(pb.Session(generation=7,clipboardImport=pb.ClipboardText(surface=SID,text=b'x'*96)))
        oversize=frame(pb.Session(generation=7,clipboardImport=pb.ClipboardText(surface=SID,text=b'x'*97)))
        self.assertEqual(self.native(frame(ready(lane=pb.KEYBOARD))+oversize,pb.KEYBOARD),(2,b''))
        by_kind={r.WhichOneof('payload'):frame(r) for r in records}
        self.assertEqual(set(by_kind),set.union(*host.COMMANDS.values()))
        for lane,allowed in host.COMMANDS.items():
            bootstrap=frame(ready(lane=lane))
            frames=b''.join(by_kind[k] for k in sorted(allowed))
            with self.subTest(lane=lane):
                self.assertEqual(self.native(bootstrap+frames,lane),(0,frames))
            for kind in by_kind.keys()-allowed:
                with self.subTest(lane=lane,kind=kind):
                    self.assertEqual(self.native(bootstrap+by_kind[kind],lane),(2,b''))
