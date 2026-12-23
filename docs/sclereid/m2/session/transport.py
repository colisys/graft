"""Run from m2 with python -B -m session.transport ISO WORK [--submit]."""
import argparse
import importlib.util
import json
import math
import shutil
from pathlib import Path
import struct
import subprocess as sp
import time
from .host import Channel, pb

here = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('m2', here.parent/'sclereid-m2.py')
m2 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m2)
clock = time.monotonic_ns
size = 640*360*4
marker = b'TRANSPORT-DAX-1!'


def quantiles(values):
    ordered = sorted(values)
    return [round(ordered[math.ceil(len(values)*p)-1]/1000, 2) for p in (.50,.95,.99,1)]


def measure(port, region, console, vm, binary, count, length, hz, window, report):
    vm.stdin.write(f'/tmp/bridge/probe {int(binary)} {count} {length} {hz} <&3 >&3 && echo PASS\n'.encode())
    stream = Channel(port,1,pb.ANIMATION) if binary else m2.Reader(port.fileno())
    def receive():
        return stream.until(b'\n',10)
    def ack(tick):
        if binary:
            stream.send('animationAck',tick=tick,slot=0)
        else:
            port.sendall(f'ACK {tick} 0\n'.encode())
    assert receive()==b'FRAME 640 360 0 0'
    pos = region.find(marker)
    assert pos>=0 and pos%4096==0 and region.find(marker,pos+1)<0
    base = pos+4096
    cycles, validation, image, apply, notice, intervals = [], [], [], [], [], []
    previous = None
    last = 0
    cpu = time.process_time_ns()
    start = sent = clock()
    ack(0)
    while True:
        line = receive()
        now = clock()
        if line==b'DONE': break
        tick = int(line.split()[3])
        assert line==f'FRAME 640 360 {tick} 0'.encode() and last<tick<=count
        cycles.append(now-sent)
        if length>0:
            assert region[pos:pos+len(marker)]==marker
            data = region[base:base+length]
            expected = struct.pack('<I',tick)+bytes([tick%251])*(length-4)
            if hz:
                expected = bytearray(expected)
                expected[slice(3, length, 4)] = b'\xff'*(length//4)
            assert data==expected
            validation.append(clock()-now)
        if hz:
            view = memoryview(data)
            while view:
                n = window.stdin.write(view)
                if not n: raise IOError('window pipe stalled')
                view = view[n:]
            ok, a, b = report.until(b'\n',10).split()
            submitted = clock()
            assert ok==b'FRAME_OK'
            image.append(float(a)*1e6)
            apply.append(float(b)*1e6)
            notice.append(submitted-now)
            if previous: intervals.append(submitted-previous)
            previous = submitted
        last = tick
        sent = clock()
        ack(last)
    cpu = time.process_time_ns()-cpu
    console.until(b'METRICS ',10)
    elapsed, guest, copy = map(int,console.until(b'\r\n',10).split())
    console.until(b'PASS\r\n',10)
    n = len(cycles)
    assert n and (hz or n==count)
    result = dict(n=n, skipped=count-n, host_ms=cpu/1e6, guest_ms=guest/1e6,
                  elapsed_ms=elapsed/1e6, host_wall_ms=(now-start)/1e6)
    if not hz: result['rtt_us' if length<=0 else 'ack_notice_us'] = quantiles(cycles)
    if length>0:
        result.update(validate_us=quantiles(validation), copy_ms=copy/1e6,
                      MiB_s=round(length*n*1e9/elapsed/2**20,2))
    if hz:
        result.update(fps=n*hz/count, image_us=quantiles(image), apply_us=quantiles(apply),
                      notice_report_us=quantiles(notice), interval_us=quantiles(intervals))
    return result


def main():
    if not __debug__: raise RuntimeError('run with Python assertions enabled')
    p = argparse.ArgumentParser()
    p.add_argument('iso',type=Path)
    p.add_argument('work',type=Path)
    p.add_argument('--submit',action='store_true')
    p.add_argument('--window',type=Path,help='reuse a prebuilt M2 window helper')
    args = p.parse_args()
    work = args.work.resolve()
    work.mkdir(parents=True,exist_ok=False)
    m2.verify(args.iso,m2.ISO_SHA)
    sp.run(['zig','cc','-target','x86_64-linux-musl','-dynamic','-O2','-Inanopb',
            'transport.c','guest.c','session.pb.c',*sorted((here/'nanopb').glob('*.c')),
            '-o',work/'probe'],cwd=here,check=True)
    sp.run(['bsdtar','-czf','guest.tar','--format','ustar','probe'],cwd=work,check=True)
    if args.submit and not args.window:
        sp.run(['swiftc','-O',here.parent/'sclereid-m2-window.swift','-o','window'],cwd=work,check=True)

    def bench(work, vm, port, region, console, **unused):
        vm.stdin.write(b'set -- /dev/vport*p1; exec 3<>"$1"; echo CONNECTED\n')
        console.until(b'CONNECTED\r\n',10)
        def trials(name, count, length, hz=0, window=None, report=None):
            for trial in range(1,4):
                for binary in ([0,1] if trial%2 else [1,0]):
                    result = measure(port,region,console,vm,binary,count,length,hz,window,report)
                    print(json.dumps(dict(case=name,trial=trial,wire='v2' if binary else 'text',**result)),flush=True)
        trials('idle',2000,0)
        trials('loaded',2000,-1)
        trials('full',500,size)
        trials('stripe',1000,640*36*4)
        if args.submit:
            if args.window:
                shutil.copy2(args.window,work/'window')
            with m2.child(['./window','--animate'],work) as window:
                report = m2.Reader(window.stdout.fileno())
                trials('submit',240,size,60,window,report)
                window.stdin.close()
                assert report.until(b'\n',10)==b'CLEANUP_OK' and window.wait(timeout=10)==0
        vm.stdin.write(b'exec 3>&-; umount /mnt && echo UNMOUNTED\n')
        console.until(b'UNMOUNTED\r\n',15)
        print('TRANSPORT_OK',flush=True)
    # Reuse the driver's entire HVF + provisioning path, substituting only the
    # post-boot callback. The guest archive is the probe, not GTK.
    class BootReader(m2.Reader):
        def until(self, marker, timeout):
            # Allow slow boot/provisioning on a shared development host.
            return super().until(marker, timeout * 4 if marker != b'\n' else timeout)
    m2.Reader = BootReader
    m2.popup_smoke = bench
    m2.run(work,args.iso.resolve(),False,1,4,False,popup=True)


if __name__=='__main__': main()
