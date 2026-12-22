"""Bounded protobuf transport. The line view is local to the smoke harness."""
import os
import selectors
import struct
import threading
import time
from . import session_pb2 as pb

LIMIT = 1024
MIN_LIMIT = 128
PROFILE = 2


def exact(sock, size):
    data = bytearray()
    while len(data) < size:
        part = sock.recv(size - len(data))
        if not part:
            raise EOFError('truncated bootstrap packet')
        data.extend(part)
    return bytes(data)


def receive(sock):
    size, = struct.unpack('!I', exact(sock, 4))
    if not 0 < size <= LIMIT:
        raise ValueError(f'invalid session length: {size}')
    return pb.Session.FromString(exact(sock, size))


def frame(message, limit):
    body = message.SerializeToString()
    if not 0 < len(body) <= limit:
        raise ValueError('message exceeds negotiated limit')
    return struct.pack('!I', len(body)) + body


def negotiate(sock, generation, lane):
    packet = receive(sock)
    hello = packet.hello
    if (packet.generation or packet.WhichOneof('payload') != 'hello' or hello.major != 2
            or not 1 <= generation <= 65535 or hello.generation != generation
            or hello.lane != lane or lane not in EVENTS
            or hello.required_capabilities != PROFILE or hello.format != pb.BGRA8888
            or hello.max_message_bytes < MIN_LIMIT):
        raise ValueError('incompatible session Hello')
    limit = min(hello.max_message_bytes, LIMIT)
    ready = pb.Ready(major=2, generation=generation, selected_capabilities=PROFILE,
                     format=pb.BGRA8888, max_message_bytes=limit, lane=lane)
    sock.sendall(frame(pb.Session(ready=ready), LIMIT))
    return limit


LIFECYCLE = dict(open='OPEN', closed='CLOSED', unmap='UNMAP', pixels='PIXELS', done='DONE')
SHARED = dict(LIFECYCLE, popupOffset='POPUP')
POPUP = dict(LIFECYCLE, popupPlacement='POPUP')
EVENTS = {pb.SHARED: SHARED, pb.POPUP: POPUP, pb.KEYBOARD: dict(POPUP, sizeLimits='LIMITS', clipboardExport='CLIPBOARD', move='MOVE', rootPixels='PIXELS', capacity='CAPACITY'),
          pb.ONESHOT: dict(singleFrame='FRAME'), pb.ANIMATION: dict(animationFrame='FRAME', done='DONE'),
          pb.WESTON: dict(xdgFrame='XDG_FRAME', xdgGone='XDG_GONE', done='DONE')}
SEAT = dict(M='motion', K='key', L='blur', F='focus', C='close', R='resize',
            D='rightDown', U='rightUp', S='scroll', W='axis', P='pointerButton')


_COMMON = {'surfaceAck','stop','motion','key','blur','resize','close'}
_LEGACY = _COMMON | {'legacyButton','axis'}
COMMANDS = {
    pb.SHARED: _LEGACY,
    pb.POPUP: _LEGACY | {'rightDown','rightUp','workArea'},
    pb.KEYBOARD: _COMMON | {'clipboardRead','clipboardImport','rightDown','rightUp','workArea','focus','leftButton','pointerButton','scroll'},
    pb.ONESHOT: {'singleAck'},
    pb.ANIMATION: {'animationAck'},
    pb.WESTON: {'xdgAck','xdgSize','xdgClose'},
}


def command(text, lane, generation):
    # Translate local AppKit/test vocabulary; never serialize it as a field.
    verb, *args = text.split()
    if lane in (pb.SHARED, pb.POPUP, pb.KEYBOARD):
        if verb == 'I':
            sid, op, *rest = args
            kind = ('leftButton' if lane == pb.KEYBOARD else 'legacyButton') if op == 'B' else SEAT[op]
            if (lane != pb.KEYBOARD and op in 'PSF') or (lane == pb.KEYBOARD and op == 'W'):
                raise ValueError('invalid seat profile')
            if op in 'FLC':
                if any(int(v) for v in rest): raise ValueError('unexpected focus/close arguments')
                rest = []
            if op == 'B' and len(rest) == 1: rest.append('0')
            args = [sid, *rest]
        else: kind = {'ACK':'surfaceAck','STOP':'stop','W':'workArea'}[verb]
    elif lane == pb.WESTON: kind = {'XDG_ACK':'xdgAck','XDG_SIZE':'xdgSize','XDG_CLOSE':'xdgClose'}[verb]
    elif verb == 'ACK': kind = {pb.ONESHOT:'singleAck',pb.ANIMATION:'animationAck'}[lane]
    else: raise ValueError('invalid command')
    r = pb.Session(generation=generation)
    msg = getattr(r, kind)
    msg.SetInParent()
    for field, value in zip(msg.DESCRIPTOR.fields, args, strict=True):
        setattr(msg, field.name, int(value))
    return r


class Channel:
    def __init__(self, sock, generation, lane):
        self.sock, self.generation, self.lane = sock, generation, lane
        self.fd = sock.fileno()
        self.limit = negotiate(sock, generation, lane)
        self.pending = bytearray()  # binary, possibly partial
        self.buffer = b''           # decoded local transcript only
        self.lock = threading.Lock()

    def _write_batch(self, records):
        def encode(r):
            if r.generation != self.generation or r.WhichOneof('payload') not in COMMANDS[self.lane]:
                raise ValueError('invalid outgoing generation, direction or lane')
            return frame(r, self.limit)
        data = b''.join(encode(r) for r in records)
        with self.lock:
            self.sock.sendall(data)

    def send(self, kind, **fields):
        msg = pb.Session(generation=self.generation)
        payload = getattr(msg, kind)
        payload.SetInParent()
        for key, value in fields.items():
            if kind == "clipboardImport" and key == "text":
                if not isinstance(value, bytes) or len(value)>96 or b"\0" in value: raise ValueError("invalid clipboard text")
                value.decode("utf-8")
                setattr(payload,key,value)
            else: setattr(payload, key, int(value))
        self._write_batch([msg])

    def send_commands(self, data):
        # Local script vocabulary and AppKit input callbacks; lock whole batches.
        self._write_batch(command(line, self.lane, self.generation)
                          for line in data.decode('ascii').splitlines())

    def feed(self, chunk):
        self.pending.extend(chunk)
        lines = []
        while len(self.pending) >= 4:
            n, = struct.unpack_from('!I', self.pending)
            if not 0 < n <= self.limit: raise ValueError('invalid frame size')
            if len(self.pending) < 4+n: break
            r = pb.Session.FromString(bytes(self.pending[4:4+n]))
            del self.pending[:4+n]
            kind = r.WhichOneof('payload')
            if kind != 'error' and kind not in EVENTS[self.lane]: raise ValueError(f'unexpected guest event {kind}')
            if not 0 < r.generation <= self.generation: raise ValueError('invalid generation')
            if r.generation < self.generation: continue
            if kind == "error": raise ValueError(f"guest protocol error: {pb.Fault.Name(r.error.reason)}")
            m = getattr(r, kind)
            for field in ("surface", "parent"):
                if hasattr(m, field):
                    sid = getattr(m, field)
                    if sid >> 16 != self.generation or not sid & 65535:
                        raise ValueError("invalid event surface generation")
            if kind == 'clipboardExport':
                if len(m.text)>96 or b'\0' in m.text: raise ValueError('invalid clipboard text')
                m.text.decode('utf-8')
                lines.append(f'CLIPBOARD {m.surface} {m.text.hex()}\n'); continue
            lines.append(' '.join([EVENTS[self.lane][kind], *(str(getattr(m, f.name)) for f in m.DESCRIPTOR.fields)])+'\n')
        return ''.join(lines).encode('ascii')

    def read(self):
        try:
            chunk = os.read(self.fd, 8192)
        except BlockingIOError:
            return None
        if chunk: return self.feed(chunk) or None  # partial frame != EOF
        if self.pending: raise EOFError('partial protobuf frame at EOF')
        return b''

    def until(self, marker, timeout):
        assert marker == b'\n'
        deadline = time.monotonic()+timeout
        with selectors.DefaultSelector() as sel:
            sel.register(self.fd, selectors.EVENT_READ)
            while marker not in self.buffer:
                if not sel.select(max(0, deadline-time.monotonic())): raise TimeoutError('waiting for protobuf event')
                chunk = self.read()
                if chunk == b'': raise EOFError('protobuf channel closed')
                self.buffer += chunk or b''
        line, self.buffer = self.buffer.split(marker, 1)
        return line

    def expect_eof(self):
        if self.pending or self.buffer or self.sock.recv(1): raise ValueError('unexpected trailing frame data')
