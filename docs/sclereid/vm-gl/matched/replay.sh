#!/bin/sh
set -eu
D=$(cd "$(dirname "$0")" && pwd)
S=${COMMANDCODE_SCRATCHPAD:?set scratch containing the vm-gl cache}
R=$(mktemp -d "$S/matched.XXXXXX")
printf 'Raw logs: %s\n' "$R"
for mode in tcp dax; do
    src=$D/dax-server.m
    [ "$mode" != tcp ] || src=$D/../frame-server.m
    clang -O2 -fobjc-arc "$src" -framework AppKit -framework Metal -framework QuartzCore -framework CoreGraphics -o "$R/$mode-server"
done
python3 "$D/run.py" "$S" "$R" >"$R/guest.txt" 2>"$R/http.txt"
python3 "$D/verify.py" "$R"
