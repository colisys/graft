# M2.5 — application replay, historical LF vs session v2

## Reproduce

Run from `docs/sclereid/m2` in a full checkout on an Intel Mac with HVF, `qemu-system-x86_64` (virtio-pmem), Zig, bsdtar, Python 3.11+ and curl. Use fresh scratch space. No AppKit window or access to the host clipboard is needed.

```sh
set -eo pipefail
r="$COMMANDCODE_SCRATCHPAD/replay"; mkdir -p "$r"
export TMPDIR="$r" ZIG_GLOBAL_CACHE_DIR="$r/zig" ZIG_LOCAL_CACHE_DIR="$r/local"
python3 -m pip install --no-cache-dir --target "$r/deps" protobuf==5.29.6
export PYTHONPATH="$r/deps"
curl -fLsS https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/alpine-standard-3.22.2-x86_64.iso -o "$r/base.iso"
python3 -B -m session.replay "$r/base.iso" | tee "$r/log"
```

Alternatively pass `--apks "$r/apks"` for a flat local cache of the names in `../sclereid-m2.py:PACKAGES` and `../sclereid-m2-gtk.lock`. The existing driver verifies SHA-256 for the ISO and every APK. The first line names a fresh private work directory. Keep the log: `>` is host intent (including every ACK), `<` is a guest event, `DAX` hashes the actual BGRA bytes read before release and `#` is guest console output. Require `FIXED_ACK_OK`, `GTK_APPLICATION_OK` and `REPLAY_OK` for the two oracles below. Check `GTK_RAW_ACK_EQUAL` separately for strict GTK parity.

`replay.py:build` uses `git show 6dbcf20957b2c9540f9c7d2deae9405b8af83ede:docs/sclereid/m2/sclereid-m2-{guest.c,shared.h,xdg.h,dmabuf.h}` individually. No historical host, checkout, code translation or guest patch. Both executables link against the same current pinned libraries, including libffi; the client is one identical `sclereid-m2-gtk.c` binary. Both run sequentially as fresh processes in an isolated, NIC-less VM. The legacy executable exists only in the scratch test payload; the v2 server always negotiates (POPUP for the fixed script, KEYBOARD for GTK). The historical reader/writer is confined to this A/B test. The test uses the intersection (scale 1, generation 1, no root geometry extensions), not a production fallback.

## Oracle

* `trial` drives the same host actions against the historical port and `session.host.Channel`. GTK animations off; drain after each step (450 ms idle, bounded reads). An idle interval is **not** a pass condition: require GTK focus changes, synthetic held-key release, scroll, resized pixels, every mapped menu level, exact survivors, fresh replacements, activation, close, client exit, STOP/DONE, server exit and socket/lock removal. The VM's read-only archive is distinct from the freshly allocated scratch pmem region.
* Each PIXELS needs a live owner, consecutive per-surface sequence from 1, stable and exclusive slot, unit scale, bounded dimensions, unique page-aligned marker and nonempty alpha. SHA-256 covers all four bytes per pixel before sending that exact surface/sequence ACK. Compare ordered host+guest records, not just frame totals. The `fixed` oracle requires **exact** ACK and full transcript equality for the same real Wayland `bridge client-popup` binary on both compositors, with an independent four-quadrant BGRA pattern check. GTK uses the same ACK policy for every actual frame; do not ACK an unpublished sequence. Its raw ACK equality and full port+DAX equality are **reported separately**, not required for `GTK_APPLICATION_OK`.
* `observations` compares GTK non-frame port traffic in order (including input interleaved with lifecycle), GTK client order, compositor order (including exact numeric key and grab serials), and each surface’s ordered `(slot,width,height,scale,pixel SHA-256)` transitions. It collapses only consecutive identical paints per surface, not distinct changes or returns to a previous image. It excludes the raw frame number from resize diagnostic lines; all frame IDs remain checked on the port. No attempt to infer an order between two processes writing stderr. This does not establish identical repaint scheduling or inter-surface presentation order.
* `validate` checks key edge order against the stimulus including blur release, compares delivered surface/code/edge against the compositor serial diagnostics, and matches accepted popup grabs to the mapped child/parent sequence. Console and port are independent transports: do not infer cross-stream timestamps. These are synthetic seat events, not native AppKit, physical input, scanout or performance measurements.

## Local evidence — 2026-12-23, Intel macOS

`kern.hv_support=1`; `/opt/local/bin/qemu-system-x86_64` 11.1.4 advertised HVF and virtio-pmem-pci and had the Hypervisor entitlement. No ISO/APK cache found inside the project; fetched and verified Alpine Standard 3.22.2 x86_64 (`f6a265f0696d328c8f87814a0d6bfa362d1434e500cb80a48796b1c9d204cee0`) and all locked APKs in the replay scratch folder. Zig 0.17.1, Python 3.14.7, protobuf 5.29.6, GTK 3.24.50-r0, Wayland 1.23.1-r3. Host code at e44d642 plus worktree changes (including concurrent v2 guest direction/lane checks); hashes identify the exact tested payload, not a promise of bit-reproducible builds across paths.

```
705d89fa1628fd6aba5277d67b6da754eb1e6c1d05cfeecc057849b0bc4309a3  legacy
7563d4269a2f0e3aee47c02113ba880aba89223c55aef8bd39e179fde7ebe2d5  bridge
f15e71c96a7c195fa97eca1c5efcd29551fddf19514c5b7ba1c77d9a5ae8b9b7  gtk-client
```

Cold Zig exceeded 120 s and a preliminary boot exceeded 90 s while loading hardware drivers, before the protocol started. Replay-only staging allows 600 s for cross-compilation, 300 s for login and 150 s for extraction; regular smoke defaults unchanged. For driver iterations the verified paired archive was reused in fresh scratch directories (new VM and pmem each run).

### Results

**Fixed script: exact match.** Both sides produced this same order (`FIXED_ACK_OK`); pattern matched every byte of both surfaces before release:

```text
< OPEN 65537
< PIXELS 65537 1 0 64 48 1
> ACK 65537 1
< POPUP 65538 65537 -12 15 24 16
< PIXELS 65538 1 1 24 16 1
> ACK 65538 1
> I 65538 C 0 0
< CLOSED 65538
> I 65537 C 0 0
< CLOSED 65537
> STOP
< DONE
```

**GTK: application match, not raw frame-stream identity.** Two early independent VM pairs initially failed a strict whole-log diff. Rechecking those logs with `compare_results` produced these same counts and SHA-256s on all four sides (UTF-8 rows joined by LF, no terminal LF):

```text
controls    117 1f64c9f65b3e9fe76d8e391e944e9f91946c33256d1d44b7e1a657d29434f405
application 125 9fd5de67a20a097bf5ca98f1f4588eb6688e0474be01dd7477e0d52abc43d5c2
compositor  199 3242895a3966093e7266054e7494d7632a870de929e46f1828881249d1d28138
paints       52 5df39bccc5e86590b368cfa449854dd06e104a8693170c326e4c9a6ef3487375
```

* Root 65539, 128×96 → 160×112. Explicit focus, motion and left press/release; Tab, Shift+Tab, blur with Shift down (synthesized release serial 13), refocus, middle down/up, scroll (-120,+240) → GTK (-0.1,+0.2), `a` → keyval 97. GTK widget focus FIRST → SECOND → FIRST → NONE. Signed work area (-20,-10,1200,800). Right press/release, Down and Right navigation; full tree 65541–47 cancelled by outside left press, seven deepest-first popup_done notifications, release swallowed. Second tree 65549–55, Left retreat to 65549–51, Right reopen with fresh 65556–59 under 65551. Return activated exactly once. Deepest-first close, root close, client and compositor clean. No grab rejection. Nonfatal Fontconfig missing-default warning; compact menu uses drawing areas.
* 58 key edges, strictly increasing serials and equal targets, codes and states. All 18 accepted grab serials in order: `25 31 36 41 46 51 56 | 65 71 76 81 86 91 96 | 121 126 131 136`. Each submenu referenced a key-release serial on its parent. Root grab serials are from compositor acceptance logs, not independently captured raw pointer packets. Final Return down/up: 142/143.
* Raw GTK ACK counts LF/v2: **105/106**, then **106/104**. Each had 92 popup frames; root frames 13/14 and 14/12 respectively. For example the first pair repeated the initial root SHA `9ee974fc…` three vs two times before Tab changed it to `69478b7a…`. Counts varied even within the same protocol. No dropped ACK or missing distinct paint observed in those two pairs; the cause of duplicate redraw timing was not isolated. Do not claim identical GTK frame counts, global ordering of independent repaints or an identical full GTK ACK sequence.

**Sensitivity check.** Two further pairs exposed an intermittent missing intermediate blur paint with back-to-back blur/refocus: 52 vs 50 transitions, then 50 vs 52. Both had matching key/grab serials, lifecycle and GTK signals. The mismatch reversed sides; neither is counted as a pass. The final driver drains after blur **before** refocus and also separates initial focus, button edges, refocus and scroll. It still fails on any unequal distinct paint history. As an offline negative control, changing one ACK, BGRA digest, key serial, submenu grab serial, activation, close or widget focus in a captured pair was rejected in all seven cases.

### Final paired runs

With the focus barriers in place both independent fresh VM pairs (`run6`, `run7`) returned `FIXED_ACK_OK`, `GTK_APPLICATION_OK`, `REPLAY_OK`, `GTK_RAW_ACK_EQUAL True` and `GTK_RAW_WIRE_DAX_EQUAL True`. Each side had the same 117 controls, 125 application observations and 199 compositor observations with the hashes above. Both pairs had 54 paint transitions (`07b98285ebf80c1b4e29deb88f5c2b68b3d42c34307bbab3de5384ff283814b9`). Per-pair ordered ACK counts and SHA-256:

* 108/108 `eb41fd148e8f2af8f46fc1952ba96dbe48225c089e25f8259a429a59ddbceb6c`
* 107/107 `cdc5e0782f74739c50f33958cbb9e484f4cc7eea16db9079d1db65f50b4839aa`

Equality is within each pair, not a fixed repaint count across runs. The compared records are decoded operations, not identical LF and protobuf bytes.

### Scope

All shared KEYBOARD host verbs common to these builds are exercised: `F L M B P S K D U R C`, `W` (work area), surface ACK, STOP. Not covered: v2-only clipboard, limits/capacity/root geometry, MOVE result, drag, legacy axis/button selectors on other lanes, animation/Weston/one-shot, stale generations, reconnect, hover/timed bursts, parallel toplevels or hardware focus. This is widget and popup keyboard focus switching, not multi-application focus switching. Different historical compositor revisions may have unrelated changes; a difference would not establish codec causation. The fixed two-frame client and GTK sequences are separate sessions, not the same traffic. On a loaded machine an idle gap can be exceeded; inspect the raw trace and do not count a failed run as a pass.
