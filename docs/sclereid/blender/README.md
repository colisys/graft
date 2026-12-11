# Blender on Ventura/HD 4000 and UTM/HVF

The host is an Intel i5-3210M Mac running macOS 13.7.8 (22H730), with Intel HD Graphics 4000. The matched release pin is **Blender 4.5.17 LTS**, the latest 4.x in the official release directory on 2026-12-11 UTC. **Blender 5.3.1** is a guest-only capability test; there is no 5.x host arm or cross-version comparison. [Official listing and checksum evidence](evidence/releases.txt).

## Official requirements

- [Blender compatibility history](https://developer.blender.org/docs/release_notes/compatibility/) records Linux/Windows OpenGL 4.3, macOS Metal only, and the removal of HD 4000 support starting in 4.0. It also records SSE4.2 for Windows/Linux from 4.2; the actual guest CPU advertises that flag.
- The [4.5 LTS notes](https://developer.blender.org/docs/release_notes/4.5/) and [Intel Mac announcement](https://forum.blender.org/t/deprecation-and-removal-of-macos-intel-builds-in-blender-5-0/38835) identify 4.5 as the last official Intel Mac release, with maintenance focused on Ventura and later. OS compatibility is not GPU compatibility. The [4.5.17 Metal backend](https://github.com/blender/blender/blob/v4.5.17/source/blender/gpu/metal/mtl_backend.mm) checks Mac2, tier-2 argument buffers and usable barycentrics. These are not implied by System Information’s “Metal 2” label.
- The [5.0 requirements announcement](https://forum.blender.org/t/system-requirements-for-blender-5-0/41457), linked by the [5.0 release notes](https://developer.blender.org/docs/release_notes/5.0/), specifies OpenGL 4.3 with `GL_ARB_shader_draw_parameters` and `GL_ARB_clip_control`, or Vulkan 1.3, and Kaby Lake or newer for supported Intel GPUs. The generic [requirements page](https://www.blender.org/download/requirements/) returned HTTP 403 here; the official version-specific documentation and source were accessible.

## Native result

The official Intel DMG matched SHA-256, and `codesign --verify --deep --strict` passed on the extracted scratch app. Initial `hdiutil attach` hung and was canceled; a scratch copy of 7-Zip extracted the bundle without re-signing it. The 30 s version query timed out on the first invocation; the repeat returned 0 and reported `4.5.17 LTS`, Darwin release, commit `2f5ec98689b8`.

- Native GUI with `--debug-gpu` reported missing tier-2 argument buffers, barycentrics and Metal 2.2-or-higher support, and wrote a crash trace in `GPU_context_create`; the harness reached its 40 s deadline. A plain GUI retry also failed, exiting on signal 11 (`-11` from Python). Neither reached the script or drew Workbench. The independent [Metal API probe](metal-check.m) reports `Mac1=1 Mac2=0 argbuffers_tier2=0 barycentrics=0`.
- Separately, two-thread **Cycles CPU** rendered the nine-sphere scene at 256 × 256, 8 samples, no denoising. `CPU_RENDER_DONE seconds=14.400`, exit 0; the [PNG](evidence/host-cpu.png) has nine visible spheres. The measurement is one render call including PNG write, not startup or GPU throughput.

See [native launch](evidence/host-launch.txt), [Metal diagnostics](evidence/host-gui.txt), [plain GUI retry](evidence/host-gui-default.txt), and [CPU transcript](evidence/host-cpu.txt).

## Linux guest results

The UTM framework ran Q35/HVF, two vCPUs, 4 GiB guest RAM, `virtio-vga-gl` and local Unix SPICE GL. Ubuntu 24.04.5/glibc 2.39 ran in a chroot on the reused Alpine 6.12.51 boot and a disposable virtio disk. The default Xorg/glamor attempt stopped producing output after VirGL initialization (`stale GL error: 1280`, `GLSL feature level 130`) and was terminated; it never launched Blender. A separate live EGL probe on the same VM path identified **VirGL → ANGLE → Intel HD 4000**, exposing desktop OpenGL **2.1 compatibility**, GLES **3.0**, and no reported desktop core profile. That is below Blender's desktop OpenGL requirement; GLES 3.0 is not a substitute. See [initial hardware-Xorg log](evidence/guest-glamor-stall.txt) and [live EGL and launch log](evidence/guest-external.txt).

With Xorg modesetting `AccelMethod=none`, the guest reached a real 1280 × 800 VirtIO/KMS X11 screen. Both official Blender binaries ran with explicitly selected **llvmpipe, Mesa 25.2.8, desktop OpenGL 4.5 core**, not hardware acceleration. This selects a renderer; it does not spoof graphics capability. Both binaries passed the guest SHA-256 recheck and reported their release versions.

| Guest-only probe | Result |
|---|---|
| **4.5.17 LTS**, `2f5ec98689b8` | Workbench drew via llvmpipe. [X11 capture](evidence/guest-4.5.17-x11.png) shows the rendered viewport behind Quick Setup. |
| **5.3.1**, `6dba84d904e6` | Vulkan initialization failed and Blender fell back to OpenGL/llvmpipe. [X11 capture](evidence/guest-5.3.1-x11.png) shows the rendered viewport and Blender's fallback dialog. This is a standalone guest result. |

Both initial launches exited 0 after `SCENE_READY spheres=9` and `VIEWPORT_DRAW`, but Blender's own screenshots were all black. The initial early X11 captures were uniform RGB (24,24,24). On retry, the scene script kept the windows mapped; independent X11 root-window XWD captures after the callback showed the rendered scenes, partly obscured by first-run UI. The harness then sent SIGTERM (143), and the VM shut down with `BOOTSTRAP_RC=0`. The repeated built-in screenshots were still black. The [pixel checks](evidence/pixels-external.txt) verified 46,446 distinct RGB values in the 4.5.17 XWD and 41,072 in the 5.3.1 XWD. Raw XWDs are gzip-compressed in `evidence/`; these captures prove guest X11 rendering, not host physical presentation, interaction latency or FPS.

Separate guest **4.5.17 Cycles CPU** renders completed in 3.281 s and 3.815 s (exit 0, same two threads, resolution and sample count as the host). The first [guest CPU PNG](evidence/guest-cpu-4.5.17.png) has nine visible spheres; decoded RGB differs from the host at 3 of 65,536 pixels. These are single-run sanity timings collected under uncontrolled load, not a speedup claim. There is **no valid host/guest GPU comparison**: native Metal never reached Workbench and the guest viewport rendered in software.

## Replay

Use Python 3.11+ and a fresh private directory under `COMMANDCODE_SCRATCHPAD`. Put the original Intel DMG, both Linux tarballs and the 4.5.17 upstream manifest from the [4.5](https://download.blender.org/release/Blender4.5/) and [5.3](https://download.blender.org/release/Blender5.3/) release folders there. The run used the [Ubuntu Base amd64 24.04.5 release](https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/) glibc userspace because Alpine is musl; place that archive in the same directory. Verify the inputs before unpacking:

```sh
# CWD: docs/sclereid/blender; RUN: fresh directory with the above inputs.
D=$PWD
(cd "$RUN" && shasum -a 256 -c "$D/evidence/blender.sha256" &&
              shasum -a 256 -c "$D/evidence/ubuntu.sha256")
python3 host.py "$RUN" > "$RUN/host-launch.txt" 2>&1
python3 guest.py "$COMMANDCODE_SCRATCHPAD" "$RUN" > "$RUN/guest.serial" 2> "$RUN/guest.http"
```

On `hdiutil` failure, extract the verified DMG with scratch `7zz x -o"$RUN/dmg-extracted" ... 'Blender/Blender.app/*'`, then pass `$RUN/dmg-extracted/Blender/Blender.app` as the second argument to `host.py`. The script requires a valid bundle signature. The diagnostic and plain launch logs are separate. The [existing UTM launcher](../vm-gl/RESULTS.md#replay), Alpine ISO, kernel and initramfs are reused; apt accesses signed Ubuntu repositories from the guest only. The VM is scratch-only, with no physical disk or host share attached; `BENCH_REUSE_GUEST_DISK=1` resumes the exact provisioned scratch disk without reformatting. The default refuses an existing disk. For a repeat, use new output logs. Do not run another performance job concurrently if timing is the objective.

[scene.py](scene.py) uses the same nine UV spheres for all launches (24 segments, 16 rings, radius 0.28, 0.6 spacing). A GUI success requires a `VIEWPORT_DRAW` callback with the actual renderer and a pixel-validated capture; neither a window nor an operator returning `FINISHED` is enough. Run `python3 inspect_capture.py evidence/*.png evidence/*.xwd.gz` to inspect the saved images. A successful software draw is not a hardware match. No Mesa API or extension version overrides, no global installs, no Colima, and no commits.
