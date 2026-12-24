#!/usr/bin/env python3
"""Prepare the offline Sclereid M2 environment in one command.

Downloads the pinned ISO and every locked APK, verifies SHA-256, creates a
Python virtual environment with the pinned protobuf runtime, and writes an
env.sh with all paths used by the M2 drivers. Safe to re-run; only missing or
corrupt files are downloaded.

Run from the repository root:
    python3 docs/sclereid/m2/sclereid-m2-setup.py
Then:
    . ~/.cache/sclereid-m2/env.sh
"""

import argparse
import ast
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
ISO_NAME = "alpine-standard-3.22.2-x86_64.iso"
ISO_URL = f"https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/{ISO_NAME}"
APK_BASE = "https://dl-cdn.alpinelinux.org/alpine/v3.22"
PROTOBUF = "protobuf==5.29.6"
CLANG_MODULE_CACHE = "CLANG_MODULE_CACHE_PATH"


def die(message):
    raise SystemExit(f"error: {message}")


def read_pinned():
    """Return (iso_sha, base packages) from sclereid-m2.py without importing it."""
    source = (HERE / "sclereid-m2.py").read_text()
    tree = ast.parse(source)
    iso_sha = None
    packages = None
    for node in tree.body:
        if not isinstance(node, ast.Assign) or len(node.targets) != 1:
            continue
        name = getattr(node.targets[0], "id", None)
        if name == "ISO_SHA":
            iso_sha = ast.literal_eval(node.value)
        elif name == "PACKAGES":
            packages = ast.literal_eval(node.value)
    if not iso_sha or not packages:
        die("could not read ISO_SHA/PACKAGES from sclereid-m2.py")
    return iso_sha, packages


def read_lock(name):
    entries = []
    for line in (HERE / name).read_text().splitlines():
        if not line.strip():
            continue
        digest, repo, package = line.split()
        entries.append((package, digest, repo))
    return entries


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(url, target, expected, attempts=3):
    if target.is_file() and sha256(target) == expected:
        return target, False
    target.parent.mkdir(parents=True, exist_ok=True)
    part = target.with_name(target.name + ".part")
    curl = shutil.which("curl")
    if not curl:
        die("curl is required to download packages")
    last = None
    for attempt in range(1, attempts + 1):
        try:
            result = subprocess.run(
                [curl, "-fsSL", "--retry", "2", "--connect-timeout", "30", "-o", str(part), url],
                capture_output=True, text=True,
            )
            if result.returncode != 0:
                raise RuntimeError(result.stderr.strip() or f"curl exited {result.returncode}")
            if sha256(part) != expected:
                raise ValueError(f"SHA-256 mismatch for {target.name}")
            part.replace(target)
            return target, True
        except Exception as error:  # network or digest failure; retry
            last = error
            part.unlink(missing_ok=True)
            if attempt < attempts:
                time.sleep(attempt)
    die(f"failed to fetch {url}: {last}")


def populate(targets, jobs):
    work = []
    for package, (digest, repo, target) in targets.items():
        url = f"{APK_BASE}/{repo}/x86_64/{package}"
        work.append((url, target, digest))
    fetched = 0
    total_bytes = 0
    with ThreadPoolExecutor(max_workers=jobs) as pool_exec:
        futures = {pool_exec.submit(download, *item): item[1] for item in work}
        done = 0
        for future in as_completed(futures):
            target, fresh = future.result()
            done += 1
            if fresh:
                fetched += 1
                total_bytes += target.stat().st_size
            if done % 25 == 0 or done == len(work):
                print(f"  packages {done}/{len(work)} ({fetched} downloaded)", flush=True)
    return fetched, total_bytes


def link_package(source, destination):
    if destination.exists() and os.path.samefile(source, destination):
        return
    if destination.exists() or destination.is_symlink():
        destination.unlink()
    try:
        os.link(source, destination)
    except OSError:
        shutil.copy2(source, destination)


def ensure_venv(venv):
    python = venv / "bin" / "python"
    if not python.exists():
        print("Creating Python virtual environment...", flush=True)
        subprocess.run([sys.executable, "-m", "venv", str(venv)], check=True)
    check = subprocess.run(
        [str(python), "-c", "import google.protobuf; print(google.protobuf.__version__)"],
        capture_output=True, text=True,
    )
    if check.returncode != 0 or check.stdout.strip() != PROTOBUF.split("==")[1]:
        print(f"Installing {PROTOBUF}...", flush=True)
        subprocess.run(
            [str(python), "-m", "pip", "install", "--disable-pip-version-check", "--quiet", PROTOBUF],
            check=True,
        )
    verify = subprocess.run(
        [str(python), "-c", "from session import session_pb2"],
        cwd=HERE, capture_output=True, text=True,
    )
    if verify.returncode != 0:
        die(f"protobuf runtime check failed: {verify.stderr.strip()}")
    return python


def check_tools():
    print("\nHost tools:", flush=True)
    ok = True

    def report(name, found, detail=""):
        nonlocal ok
        mark = "ok" if found else "MISSING"
        if not found:
            ok = False
        print(f"  {name}: {mark}{(' (' + detail + ')') if detail else ''}", flush=True)

    if platform.system() != "Darwin":
        report("macOS", False, f"this probe needs AppKit on macOS, found {platform.system()}")
    else:
        report("macOS", True, platform.mac_ver()[0])
    if platform.machine() != "x86_64":
        report("x86_64 host", False, f"found {platform.machine()}")
    else:
        report("x86_64 host", True)
        hv = subprocess.run(["sysctl", "-n", "kern.hv_support"], capture_output=True, text=True)
        report("HVF", hv.stdout.strip() == "1", f"kern.hv_support={hv.stdout.strip() or '?'}")

    qemu = os.environ.get("SCLEREID_QEMU") or os.environ.get("GRAFT_QEMU") or "qemu-system-x86_64"
    qemu_path = shutil.which(qemu)
    detail = ""
    if qemu_path:
        version = subprocess.run([qemu_path, "--version"], capture_output=True, text=True)
        detail = version.stdout.splitlines()[0] if version.stdout else ""
    report("QEMU", bool(qemu_path), detail + (f" -> {qemu_path}" if qemu_path else ""))
    for name, binary in (("Zig", "zig"), ("Swift", "swiftc"), ("bsdtar", "bsdtar"), ("curl", "curl")):
        path = shutil.which(binary)
        detail = path or ""
        if path and name == "Zig":
            detail += " " + subprocess.run([path, "version"], capture_output=True, text=True).stdout.strip()
        report(name, bool(path), detail)
    if not ok:
        print("  one or more required tools are missing; see docs/sclereid/m2/m2-manual.md", flush=True)


def ensure_electron_runtime(cache, iso, scratch):
    runtime = cache / "electron" / "runtime.ext4"
    if runtime.is_file():
        print(f"\nElectron runtime: cached ({runtime})", flush=True)
        return runtime
    print("\nElectron runtime: missing, building from Alpine edge (needs network)...", flush=True)
    scratch.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    env.setdefault("COMMANDCODE_SCRATCHPAD", str(scratch))
    env.setdefault("TMPDIR", str(scratch))
    result = subprocess.run(
        [sys.executable, "-B", str(HERE / "sclereid-m2-electron.py"),
         "--prepare-runtime", str(runtime), str(iso)],
        cwd=scratch, env=env, check=False,
    )
    if result.returncode != 0 or not runtime.is_file():
        die("Electron runtime preparation failed; see output above")
    print(f"  runtime ready: {runtime}", flush=True)
    return runtime


def write_env(cache, python, iso, sets, scratch):
    env = cache / "env.sh"
    lines = [
        f"export SCLEREID_M2_CACHE={sh(cache)}",
        f"export M2_ISO={sh(iso)}",
        f"export M2_APKS={sh(sets['base'])}",
        f"export M2_GTK_APKS={sh(sets['gtk'])}",
        f"export M2_GTK4_APKS={sh(sets['gtk4'])}",
        f"export M2_QT_APKS={sh(sets['qt'])}",
        f"export PYTHON={sh(python)}",
        f"export COMMANDCODE_SCRATCHPAD={sh(scratch)}",
        f"export TMPDIR={sh(scratch)}",
        f"export PYTHONPYCACHEPREFIX={sh(scratch / 'pycache')}",
        f"export ZIG_GLOBAL_CACHE_DIR={sh(scratch / 'zig-cache')}",
        f"export {CLANG_MODULE_CACHE}={sh(scratch / 'clang-cache')}",
        "unset M2_DESKTOP M2_WAYLAND_DEBUG M2_GTK_RESIZE_TEST M2_GTK_MOVE M2_GTK_SSD M2_GTK_DECORATED M2_GTK_HEADERBAR M2_GTK_SURFACE_V6 M2_POPUP_ORIGIN",
    ]
    runtime = cache / "electron" / "runtime.ext4"
    if runtime.is_file():
        lines.append(f"export M2_ELECTRON_RUNTIME={sh(runtime)}")
    env.write_text("\n".join(lines) + "\n")
    return env


def sh(path):
    return "'" + str(path).replace("'", "'\\''") + "'"


def main():
    default_cache = os.environ.get("SCLEREID_M2_CACHE") or Path.home() / ".cache" / "sclereid-m2"
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cache", type=Path, default=Path(default_cache),
                        help=f"persistent cache directory (default: {default_cache})")
    parser.add_argument("--jobs", type=int, default=8, help="parallel package downloads (default: 8)")
    parser.add_argument("--clean", action="store_true", help="discard cached downloads and start over")
    parser.add_argument(
        "--electron", action="store_true",
        help="also build the Electron runtime disk from Alpine edge (needs network, ~1.5 GiB)",
    )
    args = parser.parse_args()
    cache = args.cache.expanduser().resolve()
    if args.clean:
        shutil.rmtree(cache, ignore_errors=True)
    print(f"Sclereid M2 cache: {cache}", flush=True)

    iso_sha, base = read_pinned()
    locks = {
        "gtk": read_lock("sclereid-m2-gtk.lock"),
        "gtk4": read_lock("sclereid-m2-gtk4.lock"),
        "qt": read_lock("sclereid-m2-qt.lock"),
    }
    base_entries = [(name, digest, "main") for name, digest in base.items()]

    pool_entries = {}
    for package, digest, repo in base_entries + [entry for entries in locks.values() for entry in entries]:
        previous = pool_entries.get(package)
        if previous and previous != (digest, repo):
            die(f"conflicting lock entries for {package}: {previous} vs {(digest, repo)}")
        pool_entries[package] = (digest, repo)
    pool = cache / "apks" / "pool"
    pool_targets = {
        package: (digest, repo, pool / package)
        for package, (digest, repo) in pool_entries.items()
    }

    print(f"\nISO: {ISO_NAME}", flush=True)
    iso_dir = cache / "downloads"
    iso = iso_dir / ISO_NAME
    if not (iso.is_file() and sha256(iso) == iso_sha):
        print("  downloading (~283 MiB)...", flush=True)
    _, fresh = download(ISO_URL, iso, iso_sha)
    print(f"  {'downloaded' if fresh else 'cached'} and SHA-256 verified: {iso}", flush=True)

    print(f"\nAPK packages: {len(pool_entries)} unique", flush=True)
    fetched, size = populate(pool_targets, max(1, args.jobs))
    print(f"  {fetched} downloaded, {len(pool_entries) - fetched} cached ({size >> 20} MiB fetched)", flush=True)

    sets = {name: cache / "apks" / name for name in ("base", "gtk", "gtk4", "qt")}
    for directory in sets.values():
        directory.mkdir(parents=True, exist_ok=True)
    set_entries = {"base": base_entries}
    for name, entries in locks.items():
        set_entries[name] = base_entries + entries
    for name, entries in set_entries.items():
        directory = sets[name]
        wanted = {package for package, _, _ in entries}
        for package in wanted:
            digest, repo = pool_entries[package]
            source = pool / package
            if not source.is_file() or sha256(source) != digest:
                die(f"cached package failed verification: {source}")
            link_package(source, directory / package)
        for stale in directory.iterdir():
            if stale.name not in wanted and stale.is_file():
                stale.unlink()
    print("  prepared apk sets: base, gtk, gtk4, qt", flush=True)

    print("\nPython environment...", flush=True)
    python = ensure_venv(cache / "proto-env")
    print(f"  {PROTOBUF} ready: {python}", flush=True)

    scratch = cache / "run"
    scratch.mkdir(parents=True, exist_ok=True)
    if args.electron:
        ensure_electron_runtime(cache, iso, scratch)
    env = write_env(cache, python, iso, sets, scratch)

    check_tools()

    print(f"\nEnvironment file: {env}", flush=True)
    print("\nUse it from docs/sclereid/m2:", flush=True)
    print(f"  cd {HERE}", flush=True)
    print(f"  . {env}", flush=True)
    print('  "$PYTHON" -B -m unittest session.test_session', flush=True)
    print('  "$PYTHON" sclereid-m2.py --gtk-menu-input --manual --menu-depth 7 --output-scale 1 --apks "$M2_GTK_APKS" "$M2_ISO"', flush=True)
    print('  "$PYTHON" sclereid-m2-qt.py --manual --apks "$M2_APKS" --qt-apks "$M2_QT_APKS" "$M2_ISO"', flush=True)
    print('  "$PYTHON" sclereid-m2-dnd.py --native-dnd --apks "$M2_GTK_APKS" "$M2_ISO"', flush=True)
    print('  "$PYTHON" sclereid-m2.py --gtk4 slide --output-scale 1 --apks "$M2_GTK4_APKS" "$M2_ISO"', flush=True)
    runtime = cache / "electron" / "runtime.ext4"
    if runtime.is_file():
        print('  "$PYTHON" sclereid-m2-electron.py --manual --apks "$M2_APKS" --runtime "$M2_ELECTRON_RUNTIME" "$M2_ISO"', flush=True)
    else:
        print(f"  Electron runtime missing: re-run with --electron to build {runtime}", flush=True)
    print("\nSETUP_OK", flush=True)


if __name__ == "__main__":
    main()
