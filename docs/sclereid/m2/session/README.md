# M2 frame-port ABI (v2)

All M2 probes in this tree use [session.proto](session.proto). The schema accounts for 23 host commands, 16 guest events, and Hello/Ready/Error. There is no mode switch, line-mode fallback, serialized command string or pixel payload. A local trace such as `ACK 65537 42` is a rendering of an operation, **not** something to write to a socket. Existing AppKit pipe messages need no migration.

## Inventory

For each port the guest compositor owns stdin/stdout, the host driver owns the connected Unix socket. All rows share `Hello` (guest → host), `Ready` (host → guest) and terminal `Error` (guest → host, best effort after Ready). There is no error ACK. The guest never multiplexes human diagnostics onto this stream.

| Host entry point / negotiated lane | Guest → host | Host → guest / ownership |
|---|---|---|
| `sclereid-m2.py` default and `--retina` / ONESHOT | `singleFrame(width,height,scale)` | `singleAck`; exactly one frame, not a tick, slot or surface ACK. No `done`; wait for socket removal / EOF. |
| `--animate`; `sclereid-m2-scale.py` / ANIMATION | `animationFrame(width,height,tick,slot)`, `done` | `animationAck(tick,slot)` releases the matching held SHM buffer. Each scale worker has its own port, Wayland socket and DAX file. Each new group negotiates a new generation even on reused sockets. |
| `--weston` including `--disconnect` / WESTON | `xdgFrame(width,height,sequence)`, `xdgGone` (unexpected client exit), `done` | `xdgSize`, `xdgClose`, `xdgAck(sequence)` for the single slot. Ack starts at sequence **0**; a close request does not release the slot. |
| `--shared`, reconnect, abrupt disconnect, `--gtk` including `M2_MENU=1` / SHARED | `open`, `closed`, `unmap`, `pixels`, `popupOffset` (parent position **plus signed geometry deltas**), `done` | `surfaceAck(surface,sequence)`, `stop`, `motion`, `legacyButton(down,button)` (0 left, 1 right), `axis(axis,value)`, `key`, `blur`, `resize`, `close`. First shared sequence is **1**. Subsurface and optional DMA-BUF imports publish the same frame metadata; no host FD. |
| `--popup`, GTK menu, menu-edge, menu-tree and menu-tree-hover / POPUP | Shared lifecycle/frames, `popupPlacement` (parent position **and dimensions**, never deltas), `done` | Shared surface ACK/stop and legacy seat; menu probes add `workArea`, `rightDown`/`rightUp` with coordinates. |
| `--gtk-menu-input` (including manual, resize/move, depth/hover variants); Electron, Qt and text-transfer drivers / KEYBOARD | `open`, `closed`, `unmap`, `pixels`, `popupPlacement`, `capacity` when requested, `sizeLimits(surface,min_width,min_height,max_width,max_height)` when committed limits change (geometry roots only; points, zero unspecified), `rootPixels` (full buffer, scale, visible rect, committed resize generation), `move(surface,press_id)`, opt-in `clipboardExport`, `done` | Shared ACK/stop, work area, motion, focus/blur, key, close/resize, right press/release and opt-in `clipboardRead`/`clipboardImport`. `leftButton(down,press_id)` is **not** the legacy button selector. `pointerButton(code,down)` carries evdev code; `scroll(dx120,dy120)` carries signed points ×120, not discrete wheel steps. |

Guest implementation: `sclereid-m2-guest.c` (`server`, `host_ready`, `commit`, `xdg_command`, `acknowledge`); `sclereid-m2-shared.h` (`shared_dispatch`, `shared_publish`, `shared_command`, `seat_input`). `guest.c`/`wire.h` in this directory encode/decode using the checked-in nanopb bindings/runtime. `host.py` and `session_pb2.py` implement the probe host codec. The [Swift product](../../../../Sources/GraftCore/Sclereid/) implements KEYBOARD in `SclereidProtocol`, `SclereidSession`, `SclereidWindowHost` and `SclereidSessionRunner`. Its private clipboard API requires explicit opt-in. `swift test` exercises Python-generated wire fixtures, socket behavior and AppKit controls in `ProtocolControlTests` and `WindowControlTests`. `python3 -B -m unittest session.test_session` from `m2` exercises the six-lane codec matrix. See the [historical application replay](replay.md) and [transport trials](transport.md); only these test baselines use LF. The host translates decoded messages into local smoke assertions/logs and converts local AppKit events to typed commands. Batch writers share a lock so concurrent windows cannot interleave frame bytes. Electron's deterministic zoom fixture and real renderer share one negotiated channel; switching clients is **not** a compositor restart.

**Not M2 control transports:** DAX slot markers, tick stamps and BGRA data; guest Wayland/XKB, SHM, DMA-BUF and fixture IPC; the local Swift window helper's pixel pipe and input callbacks; VM shell provisioning, QMP, boot/exit markers, client-side `INPUT`/`ANIM_STATS`, GTK, Electron DOM and Wayland diagnostic observations; optional local `protocol-diagnostics` sidecar. `sclereid_m2_west.py` stages the client only. M1 nonce/echo and bulk serial (`sclereid-m1-serial.py`), paced/ring/map (`sclereid-m1-memory.py`, `sclereid-m1-map.c`), TCP and codec benchmarks intentionally retain their distinct baseline formats. The launcher delegates its v2 connection to the Swift session; it does not speak the local helper protocol. Historical `/tmp/` Qt/EGL/DMA-BUF/Electron experiments mentioned in research notes are not files in this tree or supported v2 drivers. An external driver must negotiate the actual lane and use v2 records, not send its old transcript.

The Qt fixture and text panel opt the bridge into `M2_PRIVATE_CLIPBOARD=1`. This enables `clipboardRead` / `clipboardImport` commands and `clipboardExport` replies only on KEYBOARD for the currently focused surface. These bounded records carry at most 96 UTF-8 bytes (including at the minimum 128-byte frame limit). Read is explicit, not continuous sync: an absent/too-large snapshot produces no export. Guest-local Wayland selection is independently capped at 4096 bytes. The Qt regression uses a session-private, uniquely named pasteboard. The separate [text panel](../m2-text-transfer.md) accesses the general pasteboard only through its explicit clipboard buttons; neither its drag path nor its automated check touches the general pasteboard.

## Framing and state

* Four-byte unsigned big-endian **body** length, then exactly that many protobuf bytes. Bootstrap bound 1024; major 2, required/selected capability mask 2, BGRA8888, exact lane, generation 1…65535. Host selects `min(offered,1024)`, rejects below 128. Guest checks Ready before publishing the Wayland socket or sending capacity. Zero, oversized, malformed, missing payload, unexpected direction/lane and incompatible bootstrap are errors. Protobuf may skip unknown incidental fields, not an unknown operation.
* Bootstrap carries generation inside Hello/Ready. Every subsequent envelope carries the negotiated generation. Older records do not change state; zero and future generations are errors. Surface IDs include the generation in the upper 16 bits and a nonzero allocation number below. Stale ACK/input targeting a prior surface is discarded even in a current envelope. Cold restart recreates the compositor, not its old windows or input state; slot offsets may repeat. Root resize generation is separate from session generation, sequence, and the Wayland configure serial.
* Both directions enforce the selected bound. Guest parser retains partial prefixes/bodies across Wayland fd callbacks. Host selector distinguishes EAGAIN, incomplete/stale input, clean EOF and truncated records. Record boundaries are independent of socket reads. DAX and frame callbacks obey the original lane-specific ownership rules; a frame ACK is neither Wayland `ack_configure` nor a scanout fence. Shared stop requires no live/held resources.

## Reproduce

From `docs/sclereid/m2` in a logged-in Intel Mac desktop session, run `session/smoke.sh` for the representative suite (stops on any failed lane). Individual commands:

```sh
s="$COMMANDCODE_SCRATCHPAD"
py="$s/proto-env/bin/python"; iso="$s/electron/ustc.iso"; apk="$s/electron/build"
export TMPDIR="$s" PYTHONPYCACHEPREFIX="$s/pycache" ZIG_GLOBAL_CACHE_DIR="$s/electron/zig-cache"
"$py" -m unittest -v session.test_session
"$py" -m session.signaling_cost
"$py" sclereid-m2.py --apks "$apk" "$iso"
"$py" sclereid-m2.py --shared --disconnect --output-scale 1 --apks "$apk" "$iso"
"$py" sclereid-m2.py --gtk-menu-input --apks "$s/corners-apks" "$iso"
"$py" sclereid-m2-electron.py --apks "$apk" --runtime "$s/electron/runtime.ext4" "$iso"
"$py" sclereid-m2-scale.py --instances 1 2 --seconds 8 --apks "$apk" "$iso"
"$py" sclereid-m2.py --weston --apks "$s/migrate-apks" "$iso" # also needs pinned weston-clients APK
```

For a clean environment use Python 3.11+ and `protobuf==5.29.6`. No code generator is required to run. Regenerate with `grpcio-tools==1.71.0` and `nanopb==0.4.9.1` installed into the same environment:

```sh
(cd session && PATH="$(dirname "$py"):$PATH" "$py" -m grpc_tools.protoc \
  -I. --python_out=. --nanopb_out=. session.proto)
```

`nanopb/` is the unmodified zlib-licensed runtime; its license is included. The cached upstream source tarball SHA-256 is `4575944a468718ef25f05eb01d994364650b581563089a9841986bb1e460eac3`. Tests compile a native nanopb peer, compare ordered Python/C records including all command types, exercise byte splits/coalescing, negotiated bounds, direction, stale generations, truncation and invalid bootstrap. Real smoke checks additionally compare DAX content, frame lifetime, Wayland/client behavior and AppKit output; they do not establish physical input parity or production recovery.

`session.signaling_cost` measures body + four-byte prefix against the former LF representation. For its exact fixtures the byte counts (old → new) are: pixels 28 → 24, root pixels 44 → 36, shared ACK 13 → 15, key 15 → 17, animation ACK 9 → 13, single ACK 4 → 9. Varint widths depend on the actual values. Encoding a prebuilt Python record took about 0.67–0.77 µs here (median of five batches of 50,000); excludes parsing, allocation of the message, VM I/O and painting. No FPS improvement is inferred.

## Migration acceptance on Intel/HVF

The following results are from v2 runs, not from the earlier text runs in `m2-smoke.md`:

| Run | Observations checked by the driver |
|---|---|
| Default, Retina, `--popup` | All 12,288 single-frame bytes matched; Retina reported 32×24 logical / 64×48 backing; popup DAX patterns, placement and cleanup passed. |
| `--shared --disconnect --output-scale 1` | Three unacked windows abandoned and DAX slots cleared; fresh compositor on the same VM; replayed old ACK/input had no effect; survivor, remap and parent-first teardown passed. |
| `M2_MENU=1 --gtk --output-scale 1`, `--gtk-menu-input` | Real GTK two-window input, popup, resize and per-window close; synthetic keyboard/menu sequence; client, bridge and AppKit cleanup. |
| Cached real Electron | Zoom redraw regression, coalesced resize, same-size stale redraw rejection, DOM size checks, `ELECTRON_RC=0`, `BRIDGE_CLEAN`, `ELECTRON_M2_OK`. |
| `--weston` | 12 frames, four distinct contents, native resize and `xdg_toplevel.close`, then clean EOF. |
| Scale, `--instances 1 2 --seconds 8` | One lane submitted 475/480; fresh two-lane group submitted 476 and 474. Both averaged 59.38 submitted frames/s, not scanout rate or a text-vs-protobuf comparison. |

These migration runs did not exercise every combination of flags, physical drag/typing, Apple Silicon or product launch. For subsequent real Qt runs using v2, see [M2 closeout](../m2-closeout.md). The scale driver initially hit macOS's Unix-socket path limit and then timed out before `GUEST_READY` using the old provisioning path. It now connects relative to the work directory and uses the same read-only virtio-blk archive as the main driver; no provisioning failure was counted as a wire result.
