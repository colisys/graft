# M2.5 transport — paired synthetic VM benchmark

## Reproduce

From `docs/sclereid/m2` on a logged-in Intel Mac with HVF, QEMU, Zig, bsdtar, Swift and Python with protobuf 5.29.6:

```sh
t="$COMMANDCODE_SCRATCHPAD/transport"; mkdir -p "$t"
export TMPDIR="$t" ZIG_GLOBAL_CACHE_DIR="$t/cache" ZIG_LOCAL_CACHE_DIR="$t/local" CLANG_MODULE_CACHE_PATH="$t/clang"
# Use a local Alpine standard x86_64 3.22.2 ISO, or populate once:
curl -fLsS -o "$t/alpine.iso" https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/alpine-standard-3.22.2-x86_64.iso
python -B -m session.transport "$t/alpine.iso" "$t/fresh" --submit | tee "$t/results"
```

Use a nonexistent work directory per run. ISO checked against `sclereid-m2.py:ISO_SHA`. Omit `--submit` for headless. Expect `TRANSPORT_OK` after all records, window cleanup (if enabled) and guest unmount. No APK downloads, shared socket paths, GTK input injection or changes to the production channel. Benchmark-only text peer, **not** a protocol fallback.

## Boundaries

* `transport.py` uses the M2 driver's Q35/HVF boot, 512 MiB RAM, one default vCPU, Unix socket → virtio-serial and 32 MiB file-backed virtio-pmem, ext4 `dax=always`. `transport.c` requires `STATX_ATTR_DAX` on the mapped file. Same VM and port, fresh C process and tick-zero gate per trial, text/v2 then v2/text then text/v2 within each case. No clock subtraction across machines.
* Single outstanding slot zero. Real `Channel`/nanopb ANIMATION handshake and records vs LF `FRAME 640 360 tick 0` / `ACK tick 0` per `3fa4d63^:docs/sclereid/m2/sclereid-m2-guest.c`, recreated in the same harness. Not a checkout of the old compositor. RTT = host monotonic immediately before sending ACK (including encoding) to next decoded FRAME, excluding handshake and final DONE. Idle = no guest worker; loaded = competing always-runnable guest child on that vCPU. Both back-to-back, **not** an idle host or a spaced input test. Each trial has 2,000 RTTs.
* Unpaced 500 × full 640×360×4 or 1,000 × top 36 rows (10%). Same canvas metadata; stripe extent agreed out of band, **not** a damage protocol. Guest prepares a repeated-byte pattern and unique tick stamp, copies to mapped slot; host checks marker and every transferred byte before releasing slot. No Wayland, client render or display here. Useful MiB/s = verified bytes / guest monotonic time through final ACK, including preparation, signaling, validation and backpressure; not raw memory bandwidth. `copy_ms` sums guest wall time around memcpy; `ack_notice_us` includes preparation and copy. `validate_us` includes host metadata checks, snapshot, expected pattern construction and compare.
* Paced full frames: 240 deadlines at 60 Hz. Absolute guest timer, jump to current tick when late, no catch-up queue. Submitted / 4 s is nominal FPS. First window creation included; one helper reused. `image_us` and `apply_us` are Swift `animate`'s CGImage creation and layer assignment through `CATransaction.flush()` respectively. `notice_report_us` includes validation, full pipe transfer, main-thread scheduling and return of `FRAME_OK`. `interval_us` is between those reports, not display refresh. ACK follows report. **Actual presentation unavailable**: this CALayer route supplies no per-frame scanout timestamp. Visibility checks, flush, ACK and timers are not presentation fences.
* JSON timing arrays are nearest-rank **p50/p95/p99/max**, µs. `host_ms` Python process CPU from gate ACK through DONE; `guest_ms` C peer process CPU from gate release through last ACK. Neither includes load child, QEMU or Swift CPU. `elapsed_ms` guest wall, `host_wall_ms` host wall including control edges. No CPU subtraction or system-wide utilization inferred. No outlier trimming.

## Environment

Intel Core i5-3210M 2.50 GHz, macOS 13.7.8 (22H730), QEMU 11.1.4, Zig 0.17.1 (`-dynamic -O2`), Swift 5.9.2 (`-O`), Python 3.14.7 / protobuf 5.29.6. Source base `e44d6427` with concurrent worktree changes; Git blobs `guest.c` 952adb6 (lane checks), `host.py` fcfbd5e, window helper 5f465d2. Shared development host with concurrent builds/VM work; no CPU isolation or thermal control. Compare distributions, not small differences as a causal protocol effect.

## Completed run (2026-12-23 local)

[All 30 trial summaries in execution order](transport-results.jsonl). `GUEST_READY` → 3 paired trials per case → `TRANSPORT_OK`. Used `--submit --window "$t/window"` with the same Swift source compiled ahead of time. Earlier attempts (boot timeout; nonopaque synthetic frame rejected by Swift) excluded in full. Paced fixture now sets and verifies opaque alpha on every pixel. No results pooled across boots. Values below are medians of the three trial statistics, not pooled percentiles. CPU in ms **per trial**.

| Case | Wire | RTT p50 / p95 / p99 ms | Python / guest CPU ms |
|---|---|---:|---:|
| idle | text | 1.89 / 3.70 / 11.41 | 789 / 603 |
| idle | v2 | 2.22 / 4.22 / 14.21 | 1441 / 630 |
| loaded | text | 2.08 / 6.70 / 19.94 | 819 / 305 |
| loaded | v2 | 3.02 / 12.84 / 45.47 | 1510 / 651 |

| Case | Wire | MiB/s trials 1 / 2 / 3 | Python / guest CPU ms | Copy ms total | Validation p50 / p95 / p99 ms |
|---|---|---:|---:|---:|---:|
| full | text | 175.22 / 165.67 / 159.09 | 804 / 487 | 195 | 1.15 / 2.54 / 4.33 |
| full | v2 | 162.43 / 153.59 / 153.82 | 1001 / 550 | 186 | 1.17 / 2.43 / 3.75 |
| stripe | text | 35.18 / 34.42 / 53.48 | 576 / 381 | 23 | 0.17 / 0.28 / 0.74 |
| stripe | v2 | 26.99 / 22.25 / 65.04 | 954 / 510 | 30 | 0.17 / 0.44 / 1.08 |

No unpaced skips. Smaller transfers amortize less of the per-update round trip; the stripe's lower MiB/s does not imply a longer wait per update. v2 had higher median RTT and Python process CPU and lower median useful throughput in both sizes here. This includes host transcript construction and selector costs, not just the encoding.

| Paced, 4 s nominal | text | v2 |
|---|---:|---:|
| Submitted / 240 by trial | 153, 86, 31 | 232, 234, 42 |
| Nominal submissions/s | 38.25, 21.50, 7.75 | 58, 58.50, 10.50 |
| Skipped across 720 | 450 (62.5%) | 212 (29.4%) |
| Validation ms p50 / p95 / p99 | 2.15 / 5.60 / 266.35 | 1.88 / 2.89 / 8.06 |
| Image creation ms | 0.036 / 0.047 / 0.103 | 0.034 / 0.045 / 0.080 |
| Layer apply + flush ms | 0.365 / 0.708 / 1.012 | 0.355 / 0.711 / 0.997 |
| Notice → report ms | 12.06 / 147.98 / 431.40 | 8.58 / 16.33 / 21.78 |
| Report interval ms | 17.65 / 246.47 / 485.27 | 16.72 / 22.92 / 34.51 |

**Do not infer an FPS win.** The v2 median hides trial 3: just 42 submissions, interval p95/p99 217.43/272.50 ms. Text also collapsed to 31 in that pair. With fewer than 100 samples p99 is the maximum. The first text trial also paid cold window startup. Host contention varied substantially, and a one-credit synthetic loop cannot predict multi-buffer app performance. No evidence of sustained 60 Hz or physical presentation latency.
