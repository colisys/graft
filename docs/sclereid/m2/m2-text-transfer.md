# Try Mac text transfer with a real Alpine Qt client

From the Sclereid worktree root on the Intel/HVF Mac's logged-in desktop, using the offline M2 caches:

```sh
cd docs/sclereid/m2
s="${COMMANDCODE_SCRATCHPAD:?set this to your M2 scratch directory}"
export TMPDIR="$s" PYTHONPYCACHEPREFIX="$s/pycache" ZIG_GLOBAL_CACHE_DIR="$s/electron/zig-cache" CLANG_MODULE_CACHE_PATH="$s/electron/clang-cache"
"$s/proto-env/bin/python" sclereid-m2-transfer.py --apks "$s/electron/build" --qt-apks "$s/close-qt-apks" "$s/electron/ustc.iso"
```

Wait for **Sclereid text transfer**. The panel controls a single Wayland QLineEdit inside the VM; you see the returned text, not a mirror of its pixels. Run just one desktop fixture at a time.

1. Click **Fetch Qt text**. Expect `Hello from Alpine Qt`. Drag from inside the box into an editable TextEdit plain-text document. This uses the macOS drag pasteboard, not the general clipboard.
2. In TextEdit select a short phrase, then click and hold the selection and drag it onto the box. Expect **Qt field: …** with that phrase. The drop imports a Wayland selection, the Qt field pastes it, and Qt copies the field back for comparison. A drop does *not* paste at a guest pointer position.
3. Copy a different short phrase in TextEdit. Click **Mac clipboard → Qt** to read it once. Click **Qt → Mac clipboard** only if you want to replace the current system clipboard, then paste into TextEdit. Fetching or dragging never does that replacement.
4. Close the panel. The driver closes Qt, stops the bridge, checks socket removal, powers off the VM, and removes the disposable work directory. A foreground Ctrl-C also releases the owned child processes.

**Limits:** one item with a plain string, 1–96 UTF-8 bytes, no NUL. Extra rich or private types such as `dyn.*` may accompany the string but are ignored; file/URL and recognized file-promise types reject the entire item. Plain text that looks like a path stays inert text. To try a known plain-string drag source without another app, fetch Qt text and drag it from the box back onto the same box. Native drag-out copies the last fetched/returned snapshot. There is no general pasteboard watcher or cross-boundary Wayland drag negotiation. Guest-to-guest Wayland drag is a separate test in `sclereid-m2-qt.py`.

**Repeatable check:** insert `--check` after `sclereid-m2-transfer.py` above. It validates seeded Qt export, Unicode import → Qt paste → Qt copy → export equality, the 96-byte boundary, rejection policy on a unique AppKit pasteboard, and guest shutdown. It also drives the real `DropZone` destination with an inline text item carrying a `dyn.*` flavor, and separately rejects a file URL. It neither reads nor writes the general pasteboard and does not simulate a physical drag between apps.

**Manual acceptance (2026-12-06):** a human dragged a TextEdit selection onto this panel successfully, and dragging the fetched Qt text out into TextEdit also worked. Closing the panel returned `TRANSFER_CLEAN_OK`. Earlier drag-in failures came from requiring every drag flavor to be allow-listed; TextEdit's extra `dyn.*` flavor rejected the whole item. The destination now requires one item with plain text and rejects file/URL/promise flavors instead. This remains a clipboard-based text adapter, not Wayland drag-and-drop events.
