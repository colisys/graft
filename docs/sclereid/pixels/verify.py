"""Check the two software-control readbacks in a captured guest console log."""
import re
import sys
from pathlib import Path

log = Path(sys.argv[1]).read_bytes().replace(b'\r', b'')
for api, colors in [('GLES', ['ff0000', '00ff00', '0000ff', 'ffffff']),
                    ('VK', ['ff00ff', 'ff00ff', '00ffff', '00ffff'])]:
    rows = re.findall(rb'^' + api.encode() + rb'_RGBA=([0-9a-f]+)$', log, re.M)
    expected = ''.join(c + 'ff' for c in colors).encode()
    if not rows or any(row != expected for row in rows):
        sys.exit(f'{api}: missing or incorrect readback: {rows!r}')
    print(f'{api}: 16/16 bytes match {expected.decode()}')
