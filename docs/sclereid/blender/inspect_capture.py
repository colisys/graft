"""Inspect Blender's RGB/RGBA PNG and native 32bpp XWD captures using stdlib."""

import gzip
import struct
import sys
import zlib
from pathlib import Path


def png(data):
    width, height, depth, color, _, _, interlace = struct.unpack(
        ">IIBBBBB", data[16:29]
    )
    assert depth == 8 and color in (2, 6) and interlace == 0
    pos, blocks = 8, []
    while pos < len(data):
        length, kind = struct.unpack_from(">I4s", data, pos)
        if kind == b"IDAT":
            blocks.append(data[pos + 8 : pos + 8 + length])
        pos += length + 12
    channels = 3 if color == 2 else 4
    stride = channels * width + 1
    raw = zlib.decompress(b"".join(blocks))
    assert len(raw) == stride * height
    previous = bytearray(stride - 1)
    for offset in range(0, len(raw), stride):
        kind = raw[offset]
        row = bytearray(raw[offset + 1 : offset + stride])
        if kind:
            for x, value in enumerate(row):
                a = row[x - channels] if x >= channels else 0
                b = previous[x]
                c = previous[x - channels] if x >= channels else 0
                if kind == 1:
                    delta = a
                elif kind == 2:
                    delta = b
                elif kind == 3:
                    delta = (a + b) // 2
                else:
                    assert kind == 4
                    p = a + b - c
                    delta = min((a, b, c), key=lambda n: abs(p - n))
                row[x] = (value + delta) & 255
        previous = row
        yield from (tuple(row[i : i + 3]) for i in range(0, len(row), channels))


def xwd(data):
    head = struct.unpack_from(">25I", data)
    assert head[1:4] == (7, 2, 24) and head[11] == 32
    assert head[14:17] == (0xFF0000, 0xFF00, 0xFF)
    assert head[12] == head[4] * 4
    start = head[0] + 12 * head[19]
    assert len(data) - start == head[4] * head[5] * 4
    for pos in range(start, len(data), 4):
        if head[7] == 0:
            b, g, r = data[pos : pos + 3]
        else:
            _, r, g, b = data[pos : pos + 4]
        yield r, g, b


def read_pixels(path):
    raw = path.read_bytes()
    if path.suffix == ".gz":
        raw = gzip.decompress(raw)
    return png(raw) if raw.startswith(b"\x89PNG\r\n\x1a\n") else xwd(raw)


for arg in sys.argv[1:]:
    path = Path(arg)
    pixels = list(read_pixels(path))
    colors = set(pixels)
    print(
        f"{path.name}: pixels={len(pixels)} distinct_rgb={len(colors)} "
        f"black={pixels.count((0, 0, 0))} red_dominant="
        f"{sum(r > 1.3 * g and r > 1.3 * b and r > 65 for r, g, b in pixels)} "
        f"{'uniform_rgb=' + str(pixels[0]) if len(colors) == 1 else ''}".rstrip()
    )
