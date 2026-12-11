"""Verify, mount read-only and run the official Intel macOS 4.5.17 build."""

import hashlib
import os
import shlex
import subprocess
import sys
from pathlib import Path

run = Path(sys.argv[1]).resolve()
source = Path(__file__).resolve().parent
name = "blender-4.5.17-macos-x64.dmg"
dmg = run / name
(expected,) = [
    line.split()[0]
    for line in (run / "blender-4.5.17.sha256").read_text().splitlines()
    if line.split()[-1] == name
]
with dmg.open("rb") as stream:
    actual = hashlib.file_digest(stream, "sha256").hexdigest()
if actual != expected:
    raise ValueError(f"{name}: expected {expected}, got {actual}")
print(f"{name}: SHA256 verified {actual}", flush=True)
if len(sys.argv) == 3:
    # Use only a scratch extraction of the verified image; require its intact app signature.
    app = Path(sys.argv[2]).resolve()
    if not app.is_relative_to(run):
        raise ValueError("Extracted application must be inside the run directory")
else:
    mount = run / "dmg-mount"
    mount.mkdir(exist_ok=True)
    subprocess.run(
        [
            "hdiutil",
            "attach",
            "-readonly",
            "-nobrowse",
            "-mountpoint",
            str(mount),
            str(dmg),
        ],
        check=True,
        timeout=120,
    )
    try:
        app = run / "Blender.app"
        subprocess.run(["ditto", str(mount / "Blender.app"), str(app)], check=True)
    finally:
        subprocess.run(["hdiutil", "detach", str(mount)], check=True, timeout=120)
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
print("APP_CODESIGN_OK", flush=True)
binary = app / "Contents/MacOS/Blender"
for command in (
    ["sw_vers"],
    ["system_profiler", "SPDisplaysDataType"],
    ["file", str(binary)],
):
    result = subprocess.run(command, check=False)
    print(shlex.join(command), "rc=", result.returncode, flush=True)
base = [str(binary), "--factory-startup", "--disable-autoexec"]
env = {
    key: os.environ[key]
    for key in ("PATH", "LANG", "USER", "LOGNAME")
    if key in os.environ
}
home = run / "host-home"
temp = run / "host-tmp"
for directory in (home, temp):
    directory.mkdir(exist_ok=True)
env.update(
    HOME=str(home),
    CFFIXED_USER_HOME=str(home),
    TMPDIR=str(temp),
    BLENDER_USER_RESOURCES=str(run / "host-profile"),
)
for label, args, seconds in (
    ("version", ["--version"], 30),
    ("gui", ["--debug-gpu"], 90),
    ("gui-default", [], 150),
    ("cpu", ["--background", "--threads", "2"], 180),
):
    output = run / f"host-{label}.png"
    command = base + args
    if label != "version":
        command += ["--python-exit-code", "22", "--python", str(source / "scene.py")]
    print(shlex.join(command), flush=True)
    with (run / f"host-{label}.txt").open("wb") as raw:
        try:
            result = subprocess.run(
                command,
                cwd=run,
                check=False,
                env=dict(
                    env,
                    BENCH_MODE="gui" if label.startswith("gui") else label,
                    BENCH_OUTPUT=str(output),
                ),
                timeout=seconds,
                stdout=raw,
                stderr=subprocess.STDOUT,
            )
            print(f"HOST_{label.upper()}_RC={result.returncode}", flush=True)
        except subprocess.TimeoutExpired:
            # On an unsupported GPU the modal startup error may own the event loop.
            print(f"HOST_{label.upper()}_TIMEOUT={seconds}s", flush=True)
