"""Verify paired endpoint and guest logs. Run without -O."""
import re
import statistics as st
import sys
from pathlib import Path

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).with_name('evidence')
guest = (root / 'guest.txt').read_text(errors='replace')
assert guest.count('PROBE renderer=virgl (ANGLE (Intel Inc., Intel HD Graphics 4000') == 2
assert guest.count('FRAMES_RC=0') == 2 and 'Power down' in guest and 'UNMOUNT_OK' in guest
assert 'STATX_ATTR_DAX=1 mask=1 MAP_SHARED calibrated' in guest
seq = list(range(1,17))
for arm in ('dax','kms'):
    host = (root / f'{arm}-window.txt').read_text()
    assert re.search(r'window=\d+ scale=1.0',host)
    frames = re.findall(r'captured seq=(\d+) lit=36064 red_sum=5877669 tries=(\d+) absolute_error=(\d+)',host)
    assert [int(f[0]) for f in frames] == seq and all(int(f[2]) < 2*256*256*4 for f in frames)
    hashes = re.findall(r'digest seq=(\d+) rgba=([0-9a-f]{16}) capture=([0-9a-f]{16})',host)
    assert [int(f[0]) for f in hashes] == seq and all(len({h[i] for h in hashes})==16 for i in (1,2))
    if arm=='dax':
        reference=hashes
        assert 'PROT_READ MAP_SHARED' in host
    else:
        assert hashes == reference and 'Metal=Intel HD Graphics 4000' in host
        assert host.count('Metal completed crop=1280x800 flip=1') == 16
    timings=re.findall(rf'arm={arm} seq=(\d+) viewport=256 scanout=1280x800 render_to_ack_ms=([\d.]+)',guest)
    assert [int(f[0]) for f in timings] == seq
    times=[float(f[1]) for f in timings[4:]]
    print(f'{arm}: verified=16 captures={sum(int(f[1]) for f in frames)} warmup=4 measured=12 mean_ms={st.mean(times):.3f} median_ms={st.median(times):.3f} range_ms={min(times):.3f}..{max(times):.3f}')
print('PASS: paired full RGBA and WindowServer capture fingerprints match for all 16 distinct frames')
