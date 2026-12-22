# Custom QEMU 11.1.3 with VirGL / Venus / gfxstream / GBM / Cocoa / GTK / SDL / vhost-user-gpu on macOS x86_64

Reproducible custom graphics stack for macOS x86_64/HVF. The resulting QEMU 11.1.3 has:

- `virtio-gpu-gl-pci` with VirGL and **Venus** (`venus=on,blob=on,hostmem=256M`), backed by a custom virglrenderer 1.3.0 (Venus + Neptune, render-server process mode);
- **gfxstream via rutabaga_gfx**: self-built `rutabaga_gfx_ffi` with the gfxstream feature, exposed by QEMU `virtio-gpu-rutabaga-pci,gfxstream-vulkan=on,blob=on,hostmem=256M,max_hostmem=512M`, plus a self-built Mesa 26.3.2 **gfxstream guest Vulkan ICD** (`libvulkan_gfxstream.so`) for real guest-side Vulkan rendering;
- **Cocoa, GTK, SDL and egl-headless** display backends;
- **GBM shim** (`gbm/gbm.{h,c}`) so QEMU's `vugbm`/vhost-user-gpu paths build and run on Darwin;
- **vhost-user-gpu** frontend and backend (`contrib/vhost-user-gpu/vhost-user-gpu`), including `--virgl` guest 3D rendering.

## Contents

- `build-deps.sh` — installs the frameworks from `frameworks/` into `$G1_PREFIX/Frameworks` (`G1_REFRESH_FRAMEWORKS=1` refreshes an existing install), builds libepoxy, patched virglrenderer 1.3.0, patched gfxstream host backend, `rutabaga_gfx_ffi` (gfxstream feature) and the GBM shim into `$G1_PREFIX` (default `/private/tmp/g1-gfx-prefix`), then runs `build-guest-gfxstream.sh` unless `G1_SKIP_GUEST_ICD=1`.
- `build-frameworks.sh` — rebuilds the four frameworks from pinned source commits into `frameworks/` (or `$G1_FRAMEWORK_OUT`) and writes `frameworks/MANIFEST.txt`: Vulkan-Headers/Loader 1.4.337 via CMake, MoltenVK plus its pinned external dependencies via Xcode, and WebKit ANGLE (`EGL.framework`/`GLESv2.framework`) from the `utmapp/WebKit` commit. WebKit source is fetched sparsely and falls back to the GitHub tree/raw API when git TLS fails.
- `build-guest-gfxstream.sh` — cross-builds Mesa 26.3.2's gfxstream guest Vulkan ICD (`libvulkan_gfxstream.so`), ICD JSON, and the guest probe for `x86_64-linux-musl` with `zig cc`; fetches Mesa and Alpine `libdrm`/`vulkan-loader` packages on demand.
- `frameworks/` — source-built x86_64 `EGL.framework`, `GLESv2.framework`, `vulkan.1.framework` and `MoltenVK.framework` plus `MANIFEST.txt`; `build-deps.sh` copies them to `$G1_PREFIX/Frameworks` so the runtime is self-contained.
- `build.sh` — extracts/patches/builds QEMU 11.1.3 for `x86_64-softmmu` and `aarch64-softmmu` (`QEMU_TARGETS`) with `--enable-rutabaga-gfx`, builds a static `libfdt` from QEMU's bundled U-Boot `scripts/dtc/libfdt` when the prefix lacks one, creates Vulkan loader symlinks for the QEMU executable directory, and copies `qemu-system-x86_64`, `qemu-system-aarch64` and `vhost-user-gpu` to `$QEMU_OUT`.
- `qemu-11.1.3-darwin-gpu-vhost.patch` — complete QEMU patch (EGL/vendor init, GBM build, vhost-user-gpu gates, HVF blob mapping fixes, libvhost-user Darwin compat headers, Apple vhost-user-gpu EGL/GLES callbacks, fence poll timer and pipe kick handling).
- `patches/virglrenderer-1.3.0-darwin.patch` — virglrenderer fixes that enable Venus shared memory under HVF and fix the Venus ring monitor race.
- `patches/gfxstream-darwin.patch` — adds the missing `host/gles_compat.h`, fixes MoltenVK Metal external-memory handle types (images `MTLTEXTURE`, buffers/memory `MTLBUFFER`) and makes image external-memory transforms image-aware.
- `gbm/` — minimal Darwin GBM implementation (`gbm_create_device`, `gbm_bo_create/map/unmap/get_fd`, etc.) backed by unlinked shared temporary files.
- `include/` — vendored `EGL`/`KHR` headers and Vulkan C headers used to build libepoxy/virglrenderer.
- `guest/venus_probe.c`, `guest/probe_venus.py`, `guest/gfxstream_probe.c`, `guest/probe_gfxstream_qemu.py`, `guest/gfxstream_guest_probe.c`, `guest/probe_gfxstream_guest.py`, `guest/probe_vhost_user_gpu.py`, `guest/make_gfxstream_payload.sh` — guest Venus probe, launch harnesses, host gfxstream load/capset/init probe, QEMU rutabaga capset probe, guest gfxstream Vulkan draw/readback probe, and payload assembler. `venus_probe` and `gfxstream_probe` accept an optional iteration count and print `*_BENCH` submit latency/throughput lines.
- `guest/perf_g1.py` — four-mode performance harness (`egl --mode virgl|vhost --seconds N`, `vulkan --mode venus|gfxstream --iters N`) reporting frame interval percentiles, host process CPU time, and guest queue-submit throughput; logs are in `logs/perf-*.log`.
- `guest/icd/` — built guest gfxstream ICD (`libvulkan_gfxstream.so`), `gfxstream_icd.json` and `gfxstream_probe`.
- `logs/` — captured build/probe/display/performance logs referenced by `../g1-qemu-custom-evidence.txt`.

## Key fixes

### HVF shared-memory / Venus
QEMU 11.1.3's VirGL blob mapping uses `mmap(MAP_FIXED)` when `VIRGL_HAS_MAP_FIXED` (virglrenderer >= 1.3.0). On macOS/HVF the existing hostmem stage-2 mapping continues to reference the old pages, so the guest never sees host writes to the Venus ring. The patch instead disables `VIRGL_HAS_MAP_FIXED` on Apple and skips the `hostmem_background` RAM region on Apple, so blobs are added as hostmem subregions and mapped through HVF's memory listener. In addition, virglrenderer's Darwin `os_create_anonymous_file()` must use an unlinked regular file in `TMPDIR` rather than `shm_open`; HVF's `hv_vm_map` rejects mappings of POSIX shared-memory objects (failing with `HV_ERROR`) but accepts `MAP_SHARED` regular files. The ring monitor is also marked before starting its thread so the first ALIVE status pass includes the ring.

### EGL / display backends
`ui/egl-helpers.c` adds the Darwin EGL path (`EGL_DEFAULT_DISPLAY`, OpenGL ES because ANGLE exposes ES only) and prioritizes it over the GBM render-node branch. `ui/meson.build` allows `egl-headless` without requiring the upstream GBM dependency handling. ANGLE EGL/GLES, the Vulkan loader and MoltenVK are bundled under `frameworks/` and installed to `$G1_PREFIX/Frameworks`; the QEMU/vhost-user binaries use `LC_RPATH` to `$G1_PREFIX/Frameworks` and `$G1_PREFIX/lib`, and libvirglrenderer links `@rpath/vulkan.1.framework/vulkan.1` with that rpath. No external app bundle is needed at runtime.

### vhost-user-gpu / libvhost-user
`meson.build` allows `have_vhost_user_gpu` and the `libvhost-user` subproject on Darwin, and only builds the Linux-only contrib helpers on Linux. `subprojects/libvhost-user/compat/` supplies Darwin stand-ins for `<sys/eventfd.h>`, `<endian.h>`, and `<linux/vhost.h>`; its meson include path is propagated to `vhost-user-gpu`. `vhost-net` is disabled because it requires Linux kernel ioctls.

Additional Darwin runtime fixes now included in the QEMU patch:

- `contrib/vhost-user-gpu/virgl.c` initializes the EGL display/GL contexts through virglrenderer's external-EGL callback path (`get_egl_display`, `create_gl_context`, `destroy_gl_context`, `make_current`) on Apple, mirroring QEMU's `virtio-gpu-virgl` setup.
- When virglrenderer cannot export a dmabuf fd for a scanout texture on Metal, `virgl_cmd_set_scanout` falls back to `VHOST_USER_GPU_SCANOUT` instead of failing the command.
- Because macOS has no real `eventfd`, virglrenderer keeps vrend on the poll path (no fence sync thread). `vhost-user-gpu` now runs a 5 ms GLib timer calling `virgl_renderer_poll()` when no poll fd is returned, so guest fences are retired.
- QEMU's optional kick injection is skipped on platforms without `CONFIG_EVENTFD` (the fd is a pipe read end), and libvhost-user skips the equivalent backend self-injection on non-Linux instead of panicking.
- vhost-user guest memory must be file-backed and shared on Darwin, e.g. `-object memory-backend-file,id=ram,size=1024M,mem-path=...,share=on` plus `-machine ...,memory-backend=ram`; otherwise QEMU cannot supply the main RAM fd and the backend sees unmapped virtqueue addresses.

### gfxstream / MoltenVK
MoltenVK accepts `VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLTEXTURE_BIT_EXT` for external images and `VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLBUFFER_BIT_EXT` for external buffers/memory; it rejects `MTLHEAP_BIT_EXT` and fd-based handle types. gfxstream had one `Metal` handle type (`MTLHEAP`) used for both images and memory. The patch adds `ExternalMemory::getImageHandleType()` (returns `MTLTEXTURE` for `Mode::Metal`), uses `MTLBUFFER` for `getHandleType(Mode::Metal)`, memory handle export/import (`vkGetMemoryMetalHandleEXT` / `VkImportMemoryMetalHandleInfoEXT`) and buffer creation, and passes an image-aware flag through gfxstream's guest/host external-memory transforms. With this, `stream_renderer_init` completes on MoltenVK, creates the Metal compositor/ColorBuffer and reports `GFXSTREAM_INIT_RC=0`.

`build.sh` enables `--enable-rutabaga-gfx` and creates `$BUILD/lib64/vulkan/libvulkan.dylib` and `$OUT/lib64/vulkan/libvulkan.dylib` symlinks to the bundled `$G1_PREFIX/Frameworks/vulkan.1.framework/Versions/A/vulkan.1` so gfxstream finds the loader relative to the QEMU executable. gfxstream is built with `-Ddecoders=gles,vulkan,composer` (the render-control decoder is required for guest gfxstream commands). The QEMU patch also maps rutabaga host-visible `blob` regions into HVF without `HV_MEMORY_EXEC` because those host pages are ordinary heap mappings and HVF rejects execution mappings on them; this fixes guest `vkMapMemory` for gfxstream.

### Venus / gfxstream guest environment
The guest uses Alpine edge Mesa 26.3.2 `mesa-vulkan-virtio` (`libvulkan_virtio.so`, ICD `virtio_icd.x86_64.json` with `library_path` set to `/tmp/bridge/libvulkan_virtio.so`), `vulkan-loader` 1.4.372, `libdisplay-info` 0.3.0, `libudev` and edge `libwayland-client` 1.26.0. `venus_probe` is compiled with `zig cc -target x86_64-linux-musl` against the Vulkan C headers.

For gfxstream, `build-guest-gfxstream.sh` builds Mesa 26.3.2's gfxstream guest Vulkan ICD for `x86_64-linux-musl` (`libvulkan_gfxstream.so` + `gfxstream_icd.json` + `gfxstream_probe`). `guest/make_gfxstream_payload.sh` adds those files to the guest bundle; `probe_gfxstream_guest.py` runs `vulkaninfo --summary` and `gfxstream_probe` with `VK_ICD_FILENAMES=/tmp/bridge/gfxstream_icd.json`. Verified guest output:
```
deviceName = Virtio-GPU GFXStream (AMD Radeon Pro 5500M)
driverName = gfxstream (MoltenVK)
driverInfo = Mesa 26.3.2
GFXSTREAM_GUEST createImage r=0
GFXSTREAM_GUEST queueSubmit r=0
GFXSTREAM_GUEST pixel0=64,128,192,255
GFXSTREAM_GUEST_PROBE_OK
```
Host Venus/gfxstream use the bundled loader and ICD JSON:
`VK_ICD_FILENAMES=$G1_PREFIX/share/vulkan/icd.d/MoltenVK_icd.json`.

## Requirements

- macOS x86_64 (tested macOS 14.8.9, Apple clang 16), Xcode CLT/`xcodebuild`, CMake, `meson`, `ninja`, `pkg-config`, `git`, Python with PyYAML for meson.
- Rust toolchain (`rustc`/`cargo`) and meson Rust support for `rutabaga_gfx_ffi`.
- MacPorts `/opt/local` libraries used by QEMU: `gtk3`, `sdl2`, `glib`, `pixman`, `gnutls`, `slirp`, `libpng` tooling and standard build tools.
- `zig` (for the `x86_64-linux-musl` guest gfxstream ICD and probe) and network access for Mesa 26.3.2 + Alpine `libdrm`/`vulkan-loader` packages (or pre-populate `MESA_TARBALL`/`G1_MUSL_SYSROOT`).
- Dependency sources (defaults; script clones if absent):
  - libepoxy `utmapp/libepoxy` `bf98587477fe68d07b93319ece7b40a7d0e2eabe`
  - virglrenderer `utmapp/virglrenderer` `dd0652b13e589c4c124ea79123a3adcd85173f4f`
  - gfxstream `google/gfxstream` `d13e5bf96b75fd98e2c42a4c269cc86cde543bfb`
  - rutabaga_gfx `magma-gpu/rutabaga_gfx` `481477db08f02c1067011393c43551ee469a5eee`
- QEMU 11.1.3 tarball at `/opt/local/var/macports/distfiles/qemu/qemu-11.1.3.tar.xz` (override with `QEMU_TARBALL`).
- Framework source commits (used by `build-frameworks.sh`): Vulkan-Headers `v1.4.337`, Vulkan-Loader `osy/Vulkan-Loader` `6df86907be582927507637f3f6003ea58bc34517`, MoltenVK `utmapp/MoltenVK` `b5680e33d7dca891667adea0b4c35ffe905d1a66` (with pinned external dependencies), WebKit `utmapp/WebKit` `ed78ab6e1a37f4f11583a0bd038f22ec91f3ff10` (ANGLE). Network access or a populated `G1_FRAMEWORK_WORK` cache is required.

## Build

```sh
sh sclereid/docs/sclereid/g1/qemu-custom/build-frameworks.sh   # optional: rebuild frameworks from source
sh sclereid/docs/sclereid/g1/qemu-custom/build.sh
```

Useful overrides: `G1_PREFIX`, `G1_WORK`, `GFXSTREAM_PREFIX`, `G1_FRAMEWORKS`, `G1_FRAMEWORK_SOURCE`, `G1_REFRESH_FRAMEWORKS=1`, `G1_FRAMEWORK_WORK`, `G1_FRAMEWORK_OUT`, `G1_GUEST_WORK`, `G1_GUEST_ICD_OUT`, `G1_SKIP_GUEST_ICD=1`, `QEMU_WORK`, `QEMU_SRC`, `QEMU_BUILD`, `QEMU_OUT`, `QEMU_SKIP_DEPS=1`, `QEMU_TARGETS`, `QEMU_CONFIGURE_EXTRA`, `JOBS`.

The final build produced:
- `$QEMU_OUT/qemu-system-x86_64` (27 MiB; sha256 in evidence)
- `$QEMU_OUT/qemu-system-aarch64` (aarch64-softmmu target; sha256 in evidence)
- `$QEMU_OUT/vhost-user-gpu`
- `$G1_PREFIX/Frameworks/{EGL.framework,GLESv2.framework,vulkan.1.framework,MoltenVK.framework}`
- `$G1_PREFIX/share/vulkan/icd.d/MoltenVK_icd.json`
- `$G1_PREFIX/lib/{libepoxy.0.dylib,libgbm.dylib,libvirglrenderer.1.dylib,librutabaga_gfx_ffi.dylib}`
- `$G1_PREFIX/libexec/virgl_render_server`
- `$GFXSTREAM_PREFIX/lib/libgfxstream_backend.0.dylib`
- `guest/icd/{libvulkan_gfxstream.so,gfxstream_icd.json,gfxstream_probe}`

Guest gfxstream ICD and payload:
```sh
sh sclereid/docs/sclereid/g1/qemu-custom/build-guest-gfxstream.sh
sh sclereid/docs/sclereid/g1/qemu-custom/guest/make_gfxstream_payload.sh
python3 sclereid/docs/sclereid/g1/qemu-custom/guest/probe_gfxstream_guest.py
```

## Run

Displays (without needing `DYLD_FRAMEWORK_PATH` thanks to the rpath):

```sh
Q=${QEMU_OUT:-/private/tmp/g1-qemu-work/out}/qemu-system-x86_64
"$Q" -display cocoa -machine q35,accel=hvf -m 512M ...
"$Q" -display gtk,gl=on ...
"$Q" -display sdl,gl=on ...
"$Q" -display egl-headless -vga none \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,max_hostmem=512M ...
```

Host Vulkan (Venus / gfxstream) requires the MoltenVK ICD:

```sh
VK_ICD_FILENAMES=/private/tmp/g1-gfx-prefix/share/vulkan/icd.d/MoltenVK_icd.json \
VK_DRIVER_FILES=/private/tmp/g1-gfx-prefix/share/vulkan/icd.d/MoltenVK_icd.json \
"$Q" -display egl-headless -vga none \
  -device virtio-gpu-gl-pci,venus=on,blob=on,hostmem=256M,max_hostmem=512M ...
```

gfxstream through QEMU `rutabaga_gfx`:

```sh
DYLD_LIBRARY_PATH=/private/tmp/g1-gfxstream-prefix/lib \
VK_ICD_FILENAMES=/private/tmp/g1-gfx-prefix/share/vulkan/icd.d/MoltenVK_icd.json \
VK_DRIVER_FILES=/private/tmp/g1-gfx-prefix/share/vulkan/icd.d/MoltenVK_icd.json \
"$Q" -display egl-headless -vga none -m 1024M,slots=1,maxmem=2G \
  -device virtio-gpu-rutabaga-pci,gfxstream-vulkan=on,blob=on,hostmem=256M,max_hostmem=512M ...
```

Host gfxstream probe directly:

```sh
DYLD_LIBRARY_PATH=/private/tmp/g1-gfxstream-prefix/lib \
DYLD_FRAMEWORK_PATH=/private/tmp/g1-gfx-prefix/Frameworks \
VK_ICD_FILENAMES=/private/tmp/g1-gfx-prefix/share/vulkan/icd.d/MoltenVK_icd.json \
VK_DRIVER_FILES=/private/tmp/g1-gfx-prefix/share/vulkan/icd.d/MoltenVK_icd.json \
/private/tmp/gfxstream_probe2 57
```

`vhost-user-gpu --virgl` with guest 3D rendering (file-backed shared main RAM is required):

```sh
/private/tmp/g1-qemu-work/out/vhost-user-gpu --virgl --socket-path=/tmp/g1-vgpu3d.sock &
Q=${QEMU_OUT:-/private/tmp/g1-qemu-work/out}/qemu-system-x86_64
"$Q" -machine q35,accel=hvf,memory-backend=ram -m 1024M,slots=1,maxmem=2G \
  -object memory-backend-file,id=ram,size=1024M,mem-path=/private/tmp/g1-vugpu-ram,share=on \
  -display none -vga none \
  -chardev socket,id=vgpu,path=/tmp/g1-vgpu3d.sock \
  -device vhost-user-gpu-pci,chardev=vgpu ...
```

## Performance baseline

`guest/perf_g1.py` records a repeatable single-run baseline (logs `logs/perf-{virgl,vhost,venus,gfxstream}.log`); the EGL modes time `weston-simple-egl` over 10 s and report frame-interval percentiles plus QEMU/backend CPU time, while the Vulkan modes submit 5000 iterations of the probe command and report guest-measured queue-submit latency/throughput plus host process CPU:

| Path | Result | Frame/iter latency | Host CPU during workload |
| --- | --- | --- | --- |
| VirGL (`virtio-gpu-gl-pci` + egl-headless, ANGLE/Metal) | 593 frames / 10.019 s = 60.05 fps | p50 16.72 ms, p95 18.91 ms, p99 20.43 ms, max 22.10 ms | QEMU 1.960 s (19.6% of one core) |
| vhost-user-gpu `--virgl` | 589 frames / 10.031 s = 59.65 fps | p50 16.69 ms, p95 20.82 ms, p99 24.35 ms, max 48.17 ms | QEMU 1.690 s (16.8%) + backend 0.640 s (6.4%) = 2.330 s (23.2%) |
| Venus (`virtio-gpu-gl-pci,venus=on`) | 5000 submits / 1.452 s = 3442.7 iter/s | 0.290 ms per submit+waitIdle | QEMU 2.190 s (91.2% of one core) |
| gfxstream (`virtio-gpu-rutabaga-pci`) | 5000 submits / 3.981 s = 1256.0 iter/s | 0.796 ms per clear/copy/fence iteration | QEMU 5.900 s (145.5% of one core, multi-threaded) |

Commands: `python3 guest/perf_g1.py egl --mode {virgl,vhost} --seconds 10` and `python3 guest/perf_g1.py vulkan --mode {venus,gfxstream} --iters 5000` with `SCLEREID_QEMU`/`GRAFT_QEMU` set. The EGL runs are swap-interval paced near 60 Hz, so throughput is a pacing check rather than a peak-capacity number; CPU percentages are measured over the render/host-command window on the test host and are single-run baselines.

## Graft adoption

- GraftCore's `CustomQEMU` (`Sources/GraftCore/Support/CustomQEMU.swift`) resolves a custom QEMU in this order: `GRAFT_QEMU`, `SCLEREID_QEMU`, `UserDefaults` key `graft.qemuPath`, then bundled `Resources/qemu/qemu-system-x86_64`.
- When Colima falls back to `--vm-type=qemu`, `EnvironmentManager.runColimaStart` prepends the custom QEMU directory to `PATH` and sets `GRAFT_QEMU`; generated app launcher scripts do the same when a custom QEMU was configured. The default `vz` path and the existing Colima/Docker behavior are unchanged.
- Sclereid Python probes (`m0`, `m1`, `m2`) and `guest/probe_venus.py` honor `SCLEREID_QEMU` / `GRAFT_QEMU` with a system `qemu-system-x86_64` fallback.
- `CustomQEMUTests` covers resolution and PATH prepending (3 tests pass).

## Evidence and limitations

See [`../g1-qemu-custom-evidence.txt`](../g1-qemu-custom-evidence.txt) for exact commands, logs and hashes, and [`../g1-compute-evidence.txt`](../g1-compute-evidence.txt) for guest GPU compute results. Verified live:
- VirGL OpenGL ES via ANGLE/Metal: 353 XRGB `PIXELS` in the final probe (`EGL_DONE`, rc 0).
- Venus: `virtual GPU Venus (AMD Radeon Pro 5500M)` and `(Intel(R) UHD Graphics 630)`; `VENUS createDevice r=0`, `createBuffer`, `allocateMemory`, `mapMemory`, `memcheck 5a5a5a5a`, `queueSubmit r=0`, `queueWaitIdle r=0`, `VENUS_PROBE_OK`, `VENUS_RC=0`.
- Displays: Cocoa, GTK and SDL each start with `-display <backend>`, stay alive for 3 seconds, and exit cleanly on SIGTERM; logs are in `logs/display-{cocoa,gtk,sdl}.log`. egl-headless is used by the guest probes.
- `vhost-user-gpu`: `--print-capabilities` reports `render-node`/`virgl`; QEMU `info qtree` shows `vhost-user-gpu-pci` + `vhost-user-gpu`; backend `--virgl` renders guest `weston-simple-egl` through ANGLE ES 3.0 / AMD Radeon Pro 5500M Metal with 355 XRGB `PIXELS`, `EGL_DONE`, and 360 retired virgl fences.
- gfxstream host backend: `stream_renderer_init` returns 0 (`GFXSTREAM_INIT_RC=0`, `GFXSTREAM_METRICS_RC=0 threads=1`) on MoltenVK Metal after the MTLTEXTURE/MTLBUFFER handle-type fix; capset 3 size 120. Runtime loads all four frameworks from `/private/tmp/g1-gfx-prefix/Frameworks`; no external framework path is referenced in the probe log.
- gfxstream + QEMU `rutabaga_gfx`: self-built `rutabaga_gfx_ffi` (gfxstream feature) is linked into QEMU; `virtio-gpu-rutabaga-pci,gfxstream-vulkan=on,blob=on,hostmem=256M,max_hostmem=512M` realizes with `Gfxstream initialized successfully!`; the Alpine guest sees `cap set 0: id 3, max-version 0, max-size 120`. With the self-built Mesa 26.3.2 guest ICD, the guest enumerates `Virtio-GPU GFXStream (AMD Radeon Pro 5500M)` via `gfxstream (MoltenVK)`, creates an image/buffer/memory, submits a clear+copy command, reads back `64,128,192,255` and reports `GFXSTREAM_GUEST_PROBE_OK` (log `logs/guest-gfxstream-vulkan.log`).
- Source-built frameworks (`frameworks/MANIFEST.txt`): `build-frameworks.sh` rebuilt ANGLE EGL/GLESv2, Vulkan Loader 1.4.337 and MoltenVK; host probes report `G1_VULKAN_OK devices=2 ok=2`, `EGL_SOURCE_OK` (pixel `64,128,191,255`) and `GFXSTREAM_INIT_RC=0` (`logs/framework-source-{vulkan,egl,gfxstream-host}.log`). QEMU loads all four from `$G1_PREFIX/Frameworks` (`logs/framework-source-qemu-load.log`). QEMU also builds `qemu-system-aarch64` (`logs/qemu-aarch64-smoke.log`).
- Guest GPU compute (`Arch Linux 7.2.7`, 8 vCPU / 8 GiB, gfxstream device): `vulkaninfo --summary` reports `Virtio-GPU GFXStream (AMD Radeon Pro 5500M)`, `driverName=gfxstream (MoltenVK)`, `driverInfo=Mesa 26.3.2-arch1.2`, Vulkan 1.4.334, and four compute-capable queue families. A self-written compute shader (`../g1-compute.c` + `../g1-compute.comp`) verified 1,048,576 uint32 elements with 0 mismatches; `vkpeak` measured 2912.72 GFLOPS fp32-scalar, 6260.26 GFLOPS fp16-vec4, and 75.24 GB/s copy-d2d; `waifu2x-ncnn-vulkan` upscaled a 320×320 image to 640×640 in 8.964 s on the GPU. Blender 5.2.3 Cycles CPU rendering works, but Cycles has no Vulkan backend; EEVEE remains gated by Blender's device feature checks; gfxstream exposes Vulkan only (no CUDA/OpenCL).

Limitations:
- Frameworks (`EGL.framework`, `GLESv2.framework`, `vulkan.1.framework`, `MoltenVK.framework`) are rebuilt from source by `build-frameworks.sh` as x86_64 slices and listed in `frameworks/MANIFEST.txt`; `build-deps.sh` installs them into `$G1_PREFIX/Frameworks`, and runtime logs confirm all four load from the prefix with no external app path. Rebuilding requires `xcodebuild`, CMake and network access for pinned sources.
- QEMU builds both `x86_64-softmmu` and `aarch64-softmmu`; the aarch64 binary is verified for version, display/device availability and a clean TCG `virt` launch/exit (`logs/qemu-aarch64-smoke.log`). Full guest GPU suites remain x86_64/HVF.
- QEMU `rutabaga_gfx`/gfxstream host integration, guest capset 3 advertisement, and guest-side gfxstream Vulkan image clear/readback are verified (`driverName = gfxstream (MoltenVK)`, `driverInfo = Mesa 26.3.2`, `GFXSTREAM_GUEST_PROBE_OK`). Venus and gfxstream are both verified end-to-end guest Vulkan paths.
- Guest `vhost-user-gpu --virgl` testing uses `-display none`; the QEMU frontend logs harmless `console doesn't support GL!` messages for kernel 2D scanout DMABUF_UPDATE requests, while guest 3D rendering is delivered through the guest dmabuf bridge (355 frames).
- Guest Venus payload uses Alpine edge Mesa 26.3.2 with guest Alpine 3.22 libraries; rebuild the guest bundle with matching edge wayland/loader packages.
- Performance numbers are single-run baselines from `logs/perf-*.log`; the EGL paths are swap-pacing limited near 60 Hz in the headless harness.
