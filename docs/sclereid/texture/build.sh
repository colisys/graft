#!/bin/sh
set -eu
F=/Applications/UTM.app/Contents/Frameworks
clang -Wall -Werror -Wno-deprecated-declarations viewer.c $(pkg-config --cflags glib-2.0) -F"$F" -Wl,-rpath,"$F" -framework spice-client-glib-2.0.8 -framework glib-2.0.0 -framework gobject-2.0.0 -framework CoreFoundation -framework OpenGL -framework IOSurface -o "$COMMANDCODE_SCRATCHPAD/texture-viewer"
