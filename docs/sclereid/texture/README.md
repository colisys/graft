# Virgl scanout → native macOS texture (Intel, local Unix SPICE)

**Result:** the real HVF guest rendered the marker on virgl/ANGLE/Intel HD 4000. `drmModeSetCrtc` returned 0 for 1280×800. The host received that size, looked up the explicitly offered surface, got CGL success (0) and a complete framebuffer (`0x8cd5`), and sampled `(17,83,191)` instead of the console’s `(170,170,170)`. The guest DRM driver reported `+virgl -resource_blob -host_visible` and one scanout. Blob/host-visible memory was not needed.

This probe owns both endpoints. The guest uses EGL/GLES on GBM, clears an XRGB8888 back buffer to `(17,83,191)`, swaps it, locks the front BO and modesets it on the single virtual display. There is no guest readback, Wayland compositor, AppKit window or network pixel stream. The loopback HTTP server is only for installing signed Alpine packages and fetching the probe. The client connects to the new VM's private Unix socket, accepts only the ID explicitly offered by that display channel on a live pipe, imports plane 0 with `CGLTexImageIOSurface2D`, attaches it to an FBO and reads **one pixel per draw for verification**. Boot-console draws are a negative control, not success. No ID enumeration, global lookup guesses, host security changes or guest disk writes.

## Source and ownership

* [UTM QEMU 10.0.2 `ui/spice-display.c`](https://github.com/utmapp/qemu/blob/v10.0.2-utm/ui/spice-display.c#L801-L968): creates a BGRA IOSurface and binds it to an ANGLE EGL client-buffer surface. `spice_iosurface_create_fd` writes its **host IOSurfaceID**, not pixel data, to a pipe. On macOS this UTM branch explicitly sets `kIOSurfaceIsGlobal`; the socket scopes how we receive the ID, not global-ID lookup rights. Prefer explicitly granted Mach ports for a new private protocol. The writer stays open for the surface lifetime; HUP invalidates unread IDs. [UTM 4.7.5 patch](https://github.com/utmapp/UTM/blob/v4.7.5/patches/qemu-10.0.2-utm.patch) corrects the width/height test in this base source.
* [`qemu_spice_gl_scanout_texture` / `qemu_spice_gl_update`](https://github.com/utmapp/qemu/blob/v10.0.2-utm/ui/spice-display.c#L1140-L1183): QEMU borrows the selected host renderer texture and advertises the IOSurface via SPICE. The Darwin update branch calls `spice_iosurface_blit` → `egl_texture_blit`, then blocks the console, calls `glFlush` and issues async GL draw. **Distinct GPU storage and a GPU copy**, not allocation identity. The [update branch](https://github.com/utmapp/qemu/blob/v10.0.2-utm/ui/spice-display.c#L1333-L1347) is separate from the ordinary display-surface/boot-console branch; the latter is not evidence of virgl rendering. No driver-internal copy tracing was performed. The claim is about the explicit delivery path, not every operation inside Mesa, ANGLE or Apple’s driver.
* [CocoaSpice revision pinned by UTM 4.7.5](https://github.com/utmapp/CocoaSpice/blob/ff3fb176c8b7ff13acf9e3832347ec7ffab2fa1c/Sources/CocoaSpice/CSDisplay.m#L444-L490): polls the offered fd, rejects HUP, reads one ID, calls `IOSurfaceLookup`, then `newTextureWithDescriptor:iosurface:plane:`. Its draw callback invalidates and acknowledges immediately; that alone is **not** proof of completion of arbitrary client GPU work. We exercised CGL, not Metal, in this experiment.
* The SDK's `OpenGL/CGLIOSurface.h` specifies producer flush / consumer bind for visibility. Here the guest finishes the clear; QEMU submits its own blit; the client binds, validates, finishes its GL work and only then acknowledges. It releases the previous IOSurface on replacement. A production asynchronous consumer should hold each import until GPU completion and ACK, invalidate stale generations, and drain on disconnect/resize. A draw notification is not a portable Linux sync-file or Metal shared event.

The tested receiver is a short-lived, single-display diagnostic, not a service: it samples (8,8), ignores damage and orientation, and relies on process exit to destroy its GL context and GLib session. The guest holds the BO for the test and exits; a frame loop must release GBM buffers only after replacement. Uniform color does not validate cropping, orientation, alpha or composited input.

## Replay and evidence

Tested locally on the `sclereid` branch of `/Users/spikefeng/Graft/exp-wayland`. From this directory, with the cached x86_64 Alpine 3.22.2 ISO, extracted `vmlinuz`/`initramfs`, signed `v3.22_main_x86_64_*` APK mirror and working local UTM framework launcher described in [vm-gl](../vm-gl/RESULTS.md):

```sh
S=${COMMANDCODE_SCRATCHPAD:?}; sh build.sh
python3 run.py "$S" > "$S/texture-live" 2>&1
python3 verify.py "$S/texture-live"
```

The viewer is linked to UTM's own GLib/SPICE frameworks (MacPorts GLib headers only) and public Apple frameworks. `capabilities.txt` records host/build versions, SDK declarations and installed SPICE exports. `live.txt` contains selected raw lines from both endpoints (consecutive identical selected lines collapsed; final replay groups each endpoint’s output separately), without socket paths, IDs or addresses. These are functional checks, not latency, bandwidth or physical display measurements.

## Validation

`verify.py` requires the guest renderer, both KMS calls, host import, exact positive and boot-console control pixels, guest exit 0 and poweroff. Replacing the marker with the console pixel fails the check. Host C compiled with `-Wall -Werror` (legacy OpenGL deprecation warnings excluded); Python lint/format, C formatting, shell syntax and diff whitespace checks passed. The VM and viewer are scoped subprocesses; the temporary HTTP mirror and private socket directory are deleted on exit. No installed software was changed.

## Boundary for applications

KMS selects a **scanout**. A compositor could put multiple windows into it; this fixture puts one application's buffer on it directly. Neither case exports an independent texture for every Wayland surface. `gbm_bo_get_fd` in the guest returns a Linux-process capability, not an IOSurfaceID, Mach right, host GL name or SPICE fd. The probe deliberately closes that guest fd and does not use its integer on macOS. Nothing here rules out future per-resource virgl sharing.

Smallest step for a whole desktop: consume the offered scanout in a host view and ACK after GPU completion. For independent windows, first prototype one extra virtual output assigned to one guest surface (verify device/monitor negotiation, map output to app ID). This still exports *outputs*. For arbitrary per-app buffers, add a cooperative renderer-side export: compositor identifies a committed virtio resource, renderer validates context/ownership, blits it to a negotiated pool of host IOSurfaces and explicitly grants the client a capability; send crop/format/stride/orientation and generation, gate reuse on producer-ready and consumer-release. Do not substitute guest PRIME fd numbers for this handshake.
