"""Extract relevant verbatim lines and reject boot-console-only success."""

import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_bytes().decode(errors="replace")
lines = [
    line
    for line in text.splitlines()
    if re.search(
        r"^(VIEW |PROBE | fd available=|PROBE_DONE=)|\[drm\] (features|number of|cap set)|reboot: Power down|Assertion failed|guest.c:.*error:",
        line,
    )
]
previous = None
for line in lines:
    if line != previous:
        print(line)
    previous = line
checks = [
    r"^PROBE renderer=virgl .*Intel",
    r"^PROBE AddFB=0$",
    r"VIEW renderer=Intel HD Graphics 4000 OpenGL Engine$",
    r"VIEW CGLImport=0 FBO=8cd5 validation_pixel=170,170,170 glError=0$",
    r"^PROBE SetCrtc=0 .*marker=17,83,191$",
    r"^VIEW offered=.* lookup=1$",
    r"VIEW CGLImport=0 FBO=8cd5 validation_pixel=17,83,191 glError=0$",
    r"^PROBE_DONE=0$",
    r"reboot: Power down",
]
missing = [p for p in checks if not re.search(p, "\n".join(lines), re.MULTILINE)]
if missing:
    sys.exit(f"Missing evidence: {missing}")
