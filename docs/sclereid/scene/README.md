# Sclereid offscreen 3D control

`scene.h` generates nine orthographically projected spheres, 6,912 submitted triangles including pole degenerates, in one static vertex buffer and one draw per frame. Each backend clears linear RGBA8 and float32 depth, uses less-than depth testing, no culling/blending/MSAA, and interpolates normals for the same per-fragment Lambert term, ambient floor and RGB tint. GL maps the shared [0,1] depth coordinate into GL clip space; Metal uses it directly. The fixed scene makes workload and image statistics repeatable; it does not exercise animation or geometry streaming.

Each size and mode gets eight untimed warmups and five consecutive 30-frame batches. `ms/frame` is monotonic wall time divided by 30, not GPU timer time. Each frame waits for completion (`glFinish` or Metal command buffer wait). Read mode additionally transfers the entire tight RGBA8 image to CPU-accessible memory before completion (`glReadPixels` or Metal blit to shared buffer). Both modes include clears and submission; neither includes scanning the CPU buffer, Wayland, DAX, host presentation or vsync. The last readback per size is checked outside timing for opaque alpha, coverage and red-channel energy. Coverage and sums ignore opposite API row origins; they are not a pixel-by-pixel proof.

## Replay

From this directory on the Intel Mac, with Xcode CLI tools, Python 3.9+, and HVF QEMU in PATH. Set `S` to the previous pixels replay cache (ISO, extracted `vmlinuz`/`initramfs`, `v3.22_main_x86_64_APKINDEX.tar.gz` and matching prefixed APKs). ISO SHA-256: `f6a265f0696d328c8f87814a0d6bfa362d1434e500cb80a48796b1c9d204cee0`. `guest.py` serves those signed packages and two source files on temporary loopback HTTP; guest installs are in RAM only. `COMMANDCODE_SCRATCHPAD` must point to an existing writable scratch directory.

```sh
S="$COMMANDCODE_SCRATCHPAD"
python3 guest.py "$S" > "$S/scene-guest.log" 2> "$S/scene-replay.log" &&
clang -O2 -fobjc-arc -mmacosx-version-min=10.15 metal.m -framework AppKit -framework Foundation -framework Metal -o "$S/scene-metal" &&
"$S/scene-metal" > "$S/scene-metal.log" &&
clang -O2 -Wno-deprecated-declarations gl.c -framework OpenGL -o "$S/scene-gl" &&
"$S/scene-gl" > "$S/scene-host-gl.log"
```

The host GL build explicitly requests Apple's Generic Float software renderer, not automatic GPU selection. It is a different software implementation, with no host CPU affinity or thread limit; this control does not isolate hypervisor overhead. The native Metal reference never runs in the guest. Existing `guest.log` from the pixels run records `-virgl`, zero cap sets, unsuccessful GBM creation and hardware-only Vulkan enumeration (-3). There is no measured guest GPU on this configuration.

## Live measurements

Intel i5-3210M / macOS 13.7.8, QEMU 11.1.3 HVF with two vCPUs and 2 GiB RAM, Alpine 3.22.2. Values below are median batch ms/frame (min–max); raw logs contain every batch. The successful host controls and guest benchmark did not overlap. No CPU pinning or background-load control.

| Renderer | Size | Render + wait | Render + full read + wait |
|---|---:|---:|---:|
| Guest llvmpipe | 256² | 66.54 (59.20–79.82) | 62.31 (54.50–71.82) |
| Guest llvmpipe | 512² | 85.74 (75.34–108.14) | 80.90 (66.06–88.30) |
| Host Intel HD 4000 Metal | 256² | 3.95 (3.61–5.28) | 3.84 (2.96–6.01) |
| Host Intel HD 4000 Metal | 512² | 5.69 (3.28–8.29) | 3.69 (3.24–5.91) |
| Host Apple Software Renderer | 256² | 12.97 (11.65–14.08) | 23.53 (19.78–27.80) |
| Host Apple Software Renderer | 512² | 47.37 (39.16–52.15) | 37.50 (33.19–61.27) |

All three readbacks had exactly 36,064 lit pixels at 256² and 144,368 at 512²; red-channel sums differed by less than 0.003% across APIs. Readback medians sometimes fell below render-only medians. The fixed-order batches varied substantially; subtracting their medians is not a reliable copy-cost estimate.

Original raw evidence directory: `/private/tmp/commandcode-501/-Users-spikefeng-Graft/b9728a55-e46a-40b4-8475-f881c22e2afc/scratchpad`. See `scene-guest.log` (HVF boot, renderer, all batches, poweroff), `scene-metal.log`, `scene-host-gl.log`, and pre-existing `guest.log` (hardware negatives).
