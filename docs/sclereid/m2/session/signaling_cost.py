"""Local encoding measurement; not transport RTT, CPU load or FPS."""
from statistics import median
from timeit import repeat
from . import host, session_pb2 as pb


def measure():
    records = [
        ('PIXELS 65537 42 1 640 480 1', 'pixels', (65537,42,1,640,480,1)),
        ('PIXELS 65537 42 1 896 720 1 22 19 852 676 4', 'rootPixels', (65537,42,1,896,720,1,22,19,852,676,4)),
        ('ACK 65537 42','surfaceAck',(65537,42)),
        ('I 65537 K 42 1','key',(65537,42,1)),
        ('ACK 42 1','animationAck',(42,1)),
        ('ACK','singleAck',()),
    ]
    print('record  former_LF_bytes  v2_framed_bytes  median_encode_us')
    for text, kind, values in records:
        r=pb.Session(generation=1); m=getattr(r,kind); m.SetInParent()
        for f,v in zip(m.DESCRIPTOR.fields,values,strict=True): setattr(m,f.name,v)
        encode=lambda: host.frame(r,host.LIMIT)
        us=median(repeat(encode,number=50000,repeat=5))*20
        print(kind,len(text)+1,len(encode()),f'{us:.3f}')


if __name__ == '__main__': measure()
