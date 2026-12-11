# Metal full-frame readback to a visible AppKit window

`window.m` includes `metal.m` and substitutes the measurement loop. The device selection, mesh, shaders, targets, depth test, one draw, full RGBA8 blit and command-buffer wait are the offscreen control's own code. This is CPU-backed AppKit presentation, not direct Metal drawable presentation.

Run from this directory in a logged-in Mac GUI session with the HD 4000, using an existing writable `S` directory:

```sh
clang -O2 -fobjc-arc -mmacosx-version-min=10.15 window.m -framework AppKit -framework Metal -framework QuartzCore -framework CoreGraphics -o "$S/scene-window" &&
"$S/scene-window" > "$S/scene-window.log" 2>&1
```

The benchmark orders a borderless floating window front and center, one size at a time. After Metal completion it stamps an eight-bit sequence into the readback margin, copies the full buffer into immutable CFData, makes a CGImage, calls `displayIfNeeded` on its layer-backed NSView and flushes the Core Animation transaction. **Submit** stops there: AppKit drawing requested/completed on the caller and transaction flushed, not proof of presentation. **Validated** includes pumping the event loop, obtaining a nominal-resolution WindowServer image for that window ID, drawing the returned image into a CPU bitmap, decoding the correct sequence, checking for a lit sphere center and finishing the iteration. It measures serial render-to-capture throughput including observer overhead, not pure display latency. Per-window capture verifies the window surface, not lack of occlusion in the desktop composite, refresh timing or physical panel scanout.

Each size has eight verified warmups followed by five batches of 30; only after capture matches can the next frame start. The timeout fails the run rather than accepting stale frames. Both windows were at 1× backing scale. Each measured batch needed exactly 30 captures for 30 distinct markers. Initial unstamped readbacks matched the offscreen lit counts; final counts include the marker. The windows close after each size.

| Size | Through draw + transaction flush, ms/frame | Through verified window capture, ms/frame |
|---|---:|---:|
| 256² | 17.18 (13.71–19.78) | 60.26 (48.48–70.12) |
| 512² | 44.38 (40.76–63.85) | 110.46 (104.25–152.56) |

Intel HD Graphics 4000; median (min–max) of **batch means**, monotonic wall clock, not individual-frame percentiles. Submit is a nested timing within the same serial verified frames, not an unpaced submission benchmark. Raw output: [`window-intel-hd4000.log`](window-intel-hd4000.log). Only the completed replay is reported; an initial invocation hit the runner's 30-second limit.
