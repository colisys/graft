"""Fail closed on incomplete runs. No external Python dependencies."""

import re
import statistics
import sys
from pathlib import Path

root = Path(sys.argv[1])
guest = (root / "guest.txt").read_text(errors="replace")
assert "UNMOUNT_OK" in guest and "Power down" in guest
assert "STATX_ATTR_DAX=1 mask=1 MAP_SHARED calibrated" in guest
assert "/dev/pmem0 on /mnt type ext4" in guest and "dax=always" in guest
_, tcp, dax = re.split(r"ARM=(?:tcp|dax)", guest)
for mode, arm in [("tcp", tcp), ("dax", dax)]:
    host = (root / f"{mode}-window.txt").read_text()
    assert re.search(r"renderer=virgl .*Intel.*4000", arm) and "FRAMES_RC=0" in arm
    if mode == "dax":
        assert "PROT_READ MAP_SHARED" in host
    for w, lit, red in [(256, 36064, 5877669), (512, 144368, 23521780)]:
        assert re.search(
            rf"window=\d+ width={w} scale=1\.0 screenCapturePreflight=1", host
        )
        image = f"image width={w} lit={lit} red_sum={red}"
        assert image in arm and image in host
        batches = re.findall(
            rf"width={w} seq=(\d+) render_to_ack_ms/frame=([\d.]+)", arm
        )
        captures = re.findall(rf"width={w} seq=(\d+)\.\.(\d+) captures=(\d+)", host)
        assert [int(seq) for seq, _ in batches] == list(range(38, 159, 30))
        assert [(int(lo), int(hi)) for lo, hi, _ in captures] == [
            (hi - 29, hi) for hi in range(38, 159, 30)
        ]
        assert all(int(attempts) >= 30 for _, _, attempts in captures)
        med = statistics.median(float(t) for _, t in batches)
        print(
            f"{mode} {w}: 158 frames, {158 * 4 * w * w} RGBA bytes, median {med:.4f} ms/frame"
        )
