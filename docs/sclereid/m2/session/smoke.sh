#!/bin/sh
# Real desktop/VM acceptance. No mock transport or fallback. Run sequentially:
# the foreground AppKit window is part of the fixture. Stop on first failure.
set -eu
cd "$(dirname "$0")/.."
s=${COMMANDCODE_SCRATCHPAD:?set scratch directory}
py=${PYTHON:-"$s/proto-env/bin/python"}
iso=${M2_ISO:-"$s/electron/ustc.iso"}
apks=${M2_APKS:-"$s/electron/build"}
gtk_apks=${M2_GTK_APKS:-"$s/corners-apks"}
runtime=${M2_ELECTRON_RUNTIME:-"$s/electron/runtime.ext4"}
export TMPDIR="$s" PYTHONPYCACHEPREFIX="$s/pycache"
export ZIG_GLOBAL_CACHE_DIR="${ZIG_GLOBAL_CACHE_DIR:-$s/electron/zig-cache}"
"$py" -m unittest -v session.test_session
"$py" sclereid-m2.py --apks "$apks" "$iso"
"$py" sclereid-m2.py --shared --disconnect --output-scale 1 --apks "$apks" "$iso"
"$py" sclereid-m2.py --popup --apks "$apks" "$iso"
"$py" sclereid-m2.py --raw --apks "$gtk_apks" "$iso"
"$py" sclereid-m2-dnd.py --native-dnd --check --apks "$gtk_apks" "$iso"
"$py" sclereid-m2.py --gtk-menu-input --apks "$gtk_apks" "$iso"
"$py" sclereid-m2.py --gtk-menu-tree-edge --apks "$gtk_apks" "$iso"
if [ -n "${M2_GTK4_APKS:-}" ]; then
  for scale in 1 2; do
    for mode in slide nested; do
      "$py" sclereid-m2.py --gtk4 "$mode" --output-scale "$scale" --apks "$M2_GTK4_APKS" "$iso"
    done
  done
else
  echo 'GTK4 NOT RUN (set M2_GTK4_APKS to the locked offline cache)' >&2
fi
if [ -n "${M2_QT_APKS:-}" ]; then
  "$py" sclereid-m2-qt.py --qt-apks "$M2_QT_APKS" --apks "$apks" "$iso"
else
  echo 'Qt NOT RUN (set M2_QT_APKS to the locked offline cache)' >&2
fi
"$py" sclereid-m2-electron.py --apks "$apks" --runtime "$runtime" "$iso"
"$py" sclereid-m2-scale.py --instances 1 2 --seconds 8 --apks "$apks" "$iso"
