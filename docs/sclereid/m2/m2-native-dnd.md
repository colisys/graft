# M2 native text drag probe (one Mac, one Alpine client)

Run on the logged-in Intel/HVF Mac with the M2 offline cache, QEMU, Zig,
Swift/AppKit and bsdtar. From the worktree root:

```sh
cd docs/sclereid/m2
s="${COMMANDCODE_SCRATCHPAD:?point this at your M2 scratch directory}"
mkdir -p "$s/dnd"
export TMPDIR="$s/dnd" PYTHONPYCACHEPREFIX="$s/dnd/pycache" \
  ZIG_GLOBAL_CACHE_DIR="$s/dnd/zig" CLANG_MODULE_CACHE_PATH="$s/dnd/clang"
probe() {
  "$s/proto-env/bin/python" sclereid-m2-dnd.py --native-dnd \
    --apks "$s/gtk-apks" "$s"/downloads/alpine-standard-3.22.2-x86_64.iso "$@"
}
probe --check
probe
```

`--native-dnd` is mandatory even for the check. Use one desktop fixture at a
time. The window represents a single 480×120 Wayland surface, not a pixel
mirror. Wait for **M2 • Wayland DnD • COPY only**.

1. Drag from anywhere inside the panel into a plain-text TextEdit document.
   Expect `Alpine Wayland → Mac`. The source should remain usable.
2. Select a different short Unicode phrase in TextEdit. Click and hold the
   selection and drag over the panel, then outside and release away from any
   target. Drag out again: the initial guest text should be unchanged.
3. Repeat, this time dropping on the panel. Expect **Wayland received COPY**.
   Drag back out to a new insertion point: expect exactly the dropped phrase.
   The guest client stores it **only after reading the Wayland drop pipe**.
4. Try Escape during drag-out, a file and an over-limit string. None should
   replace the guest text. Close the panel; expect `DND_CLEAN_OK`.

One inline string, 1–96 UTF-8 bytes, no NUL, COPY only. Extra private/rich
flavors may accompany the string but are ignored; URL/file/promise flavors
are refused. Text resembling a path is inert. No files, MOVE, multi-item,
self-drop, general pasteboard, Wayland selection, global input posting,
or arbitrary clients/VMs. Only use non-sensitive test strings: the drag
snapshot goes to the disposable VM on enter (not to the destination client
until drop), and a guest snapshot goes to the Mac on drag-out.

## What is tested

`--check` expects `DND_CHECK_OK` after a real VM boot and clean shutdown.
It uses a unique AppKit pasteboard and mock `NSDraggingInfo` with the panel's
actual destination callbacks, source writer and completion logic. It does
**not** exercise the system drag manager, physical gestures or TextEdit.
It checks COPY and cancellation in both directions, motion and leave,
Unicode byte equality by re-export from the guest, the 96-byte limit,
invalid UTF-8/NUL, file/URL/promise and multi-item rejection, MOVE-only,
out-of-bounds enter and out-of-order completions. No HID permissions needed.

* `sclereid-m2-dnd.py` runs the existing v2 KEYBOARD session (one focus,
  frame ACK, local pointer motion/left button and close/stop). No ABI or
  protobuf changes. `sclereid-m2-dnd-client.c` is an Alpine libwayland
  v3 data-device fixture, not GTK; the offline GTK build supplies XKB data.
* `sclereid-m2-dnd.swift` and `sclereid-m2-dnd.h` use a private second
  virtserialport (`frames1`, bridge fd 4, `M2_NATIVE_DND=1` only). The first
  explicit focus pins the surface lifetime ID. Fixed 102-byte messages:
  opcode, two big-endian uint16 coordinates (top-left, logical points),
  uint8 length, 96 zero-padded bytes. One outstanding exchange, no replay
  or reconnect. R ready; Y/N result. The supervisor aborts on timeout or
  desynchronization rather than retrying an ambiguous drop.
* E enter waits for MIME accept and COPY action, M moves, X leaves/cancels,
  D drops. The bridge replies success only after pipe write and offer finish.
  For export, the guest uses the real pointer press serial to `start_drag`;
  `wl_data_source.send` supplies T via a bounded snapshot. AppKit starts a
  native session and only a COPY completion (C) signals target/action,
  drop-performed and finished. The bridge does not predict external hover
  acceptance. The host releases the guest button after completion/cancel.

The older `sclereid-m2-transfer.py` is a different clipboard-backed adapter.
