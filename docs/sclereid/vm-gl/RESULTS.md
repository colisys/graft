# UTM QEMU virgl on Intel HD 4000 / Ventura

The working display path is **local Unix SPICE with GL**, not `-display egl-headless`. The `-display none` alongside `-spice` suppresses a separate host console; it does not turn off SPICE's renderer. No SPICE viewer or global package is needed. The guest uses surfaceless EGL, which is distinct from QEMU's host `egl-headless` backend. UTM 4.7.5's `Configuration/UTMQemuConfiguration+Arguments.swift` builds `unix=on` and `gl=on` for local `-gl` devices; remote SPICE turns GL off. `QEMULauncher/main.c` and `Bootstrap.c` define the framework loading and lifecycle contract. The installed signed nested launcher terminates with `Illegal instruction: 4` when run directly here; the system log shows AppSandbox initialization, not proof of the crash cause. `utmctl list` reports Apple Events OSStatus -1743. A logged-in session with Automation permission for UTM would be needed for that control route, but **was not needed for the framework route**.

The local copy of upstream's unmodified launcher gets `HV_DENIED (0xfae94007, at ../accel/hvf/hvf-accel-ops.c:337)` without the hypervisor entitlement. Ad-hoc signing **only that scratch executable** with `com.apple.security.hypervisor` fixes it. No installed binary, host security setting or guest disk was changed. See `vm-inventory.log`, `vm-capabilities.log`, `vm-headless.log`, `vm-realize.log` for the alternative device/display probes. The installed MacPorts QEMU 11.1.3 lacks `+gl`; the available `+gl` variant requires `libepoxy +egl` and `virglrenderer`, whose current Portfile explicitly limits supported architectures to arm64. This is a packaging restriction, not evidence that virgl cannot work on Intel. A full upstream QEMU rebuild was unnecessary.

`vm-guest.log` records the hardware-identification-only boot, two virgl cap sets, both EGL platform attempts and guest poweroff. `drm` could not select the scene's ES3/pbuffer config; `surfaceless` returned `virgl (ANGLE (Intel Inc., Intel HD Graphics 4000 OpenGL Eng...)`. `vm-angle.log` independently identifies the physical renderer through UTM's own EGL and GLES frameworks, **Intel HD Graphics 4000 OpenGL Engine, OpenGL 4.1**, exporting ES 3.0. The guest-renderer check uses the same EGL context setup as the scene and requires both virgl and Intel 4000 before timed code. No llvmpipe/softpipe timings. Forced ANGLE platform strings `metal` and `gl` did not initialize in the standalone test; the verified route uses the default.

## Replay

Set `COMMANDCODE_SCRATCHPAD` to the existing scene/pixels cache (kernel, initramfs, Alpine ISO and signed APK mirror). Run from this directory, in a logged-in desktop session, after the separate host window benchmark has finished. `guest-hw.py` checks its completion output and process names before running the scene. Scratch holds the local launcher, transient sockets, RAM-only guest input and raw logs.

```sh
S="$COMMANDCODE_SCRATCHPAD"; D="$PWD"
sh build-launcher.sh
F=/Applications/UTM.app/Contents/Frameworks
clang angle-identify.c -Wl,-rpath,"$F" -o "$S/vm-angle" && "$S/vm-angle"
clang -O2 -fobjc-arc frame-server.m -framework AppKit -framework Metal -framework QuartzCore -framework CoreGraphics -o "$S/vm-frame-server"
(cd "$S" && python3 "$D/guest-hw.py" "$S" > vm-hardware.log 2> vm-hardware-http.log)
```

The offscreen executable is compiled directly from the unchanged `../scene/gl.c` and `scene.h`. The separate transport executable includes that GL source with a different measurement loop. Each readback sends 4×width² bytes over a TCP stream through QEMU user networking to host loopback. The receiver uses `visible()` from the matched `../scene/window.m`: host-side marker, immutable CGImage, AppKit view, CA flush, per-window capture and sequence/center validation. It does not run Metal. ACK is sent only after validation; the guest waits for it before drawing the next frame. Consequently guest render-to-ACK wall time includes both transport directions and capture overhead. Neither endpoint measures physical panel scanout.

## Measured result

Median of five consecutive 30-frame batch means, ms/frame (eight warmups per size and mode). All four offscreen combinations completed, with `OFFSCREEN_RC=0`. The guest scene's SHA-256 hashes match the originals. For the separate readback-to-window run `FRAMES_RC=0`: 316 full frames including warmups, 197.5 MiB of RGBA payload, two 1× windows, every measured batch 30 captures for 30 distinct markers. Pre-stamp images on the host matched the guest's exact lit counts and red sums. No concurrent host benchmark; see `vm-coordination.log`.

| Size | Guest render + wait | Guest render + readback + wait | Guest render through validated host ACK | Lit pixels | Red sum |
|---|---:|---:|---:|---:|---:|
| 256² | 19.04 | 40.84 | 175.20 | 36,064 | 5,877,669 |
| 512² | 17.26 | 42.31 | 459.75 | 144,368 | 23,521,780 |

Compared with the [native Metal window control](../scene/WINDOW.md), the verified capture endpoint took 60.26 ms/frame locally versus 175.20 ms/frame through the guest at 256² (16.59 vs 5.71 FPS; 34.4% of local throughput). At 512² it took 110.46 versus 459.75 ms/frame (9.05 vs 2.18 FPS; 24.0%). The host time ends after capture validation; the guest time ends after the resulting ACK. This compares two complete implementations, not isolated hypervisor overhead: native Metal and guest GL use different graphics stacks, and only the VM path uses TCP. Compared with the [guest llvmpipe control](../scene/README.md) before window delivery, virgl increased render-only throughput by 3.5× at 256² and 5.0× at 512²; with full readback the gains were 1.5× and 1.9×. Neither capture run measures physical scanout or the maximum rate without validation.

Full command, kernel messages, source hashes, renderer, image checks, every guest batch and shutdown: `vm-hardware.log`. Host window IDs, sizes, scale, capture preflight and batch results: `vm-frames.log`. Host `submit_ms/frame` includes waiting for the next guest frame; do not interpret it as isolated AppKit drawing time. TCP via QEMU user networking, full-buffer copies, and serial capture/ACK are part of this path; subtracting offscreen timing is not an isolated network-cost measurement.
