#!/bin/sh
set -eu
cd "$(dirname "$0")"
S=${COMMANDCODE_SCRATCHPAD:?}; R=$(mktemp -d "$S/accept.XXXXXX"); echo "$R"
F=/Applications/UTM.app/Contents/Frameworks
clang -O2 -fobjc-arc -Wno-deprecated-declarations endpoint.m $(pkg-config --cflags glib-2.0) -F"$F" -Wl,-rpath,"$F" -framework spice-client-glib-2.0.8 -framework glib-2.0.0 -framework gobject-2.0.0 -framework AppKit -framework Metal -framework QuartzCore -framework IOSurface -framework CoreGraphics -o "$R/endpoint"
python3 run.py "$S" "$R" > "$R/guest.txt" 2> "$R/http.txt"
python3 verify.py "$R"
