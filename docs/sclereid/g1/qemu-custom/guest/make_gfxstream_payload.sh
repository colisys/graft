#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
S=${G1_SCRATCHPAD:-/private/tmp/commandcode-501/-Users-apple-graft/3feed89f-dadd-42a6-858b-8ffe54687713/scratchpad}
BASE=${1:-${G1_GUEST_BASE_TAR:-$S/g1/work/guest_venus.tar}}
OUT=${2:-${G1_GFXSTREAM_PAYLOAD:-$S/g1/work/guest_gfxstream.tar}}
ICD=${G1_GUEST_ICD_OUT:-$ROOT/icd}

[ -f "$BASE" ] || { echo "base payload not found: $BASE" >&2; exit 1; }
[ -f "$ICD/libvulkan_gfxstream.so" ] || { echo "guest ICD not built: $ICD" >&2; exit 1; }
[ -f "$ICD/gfxstream_probe" ] || { echo "guest probe not built: $ICD" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tar -xzf "$BASE" -C "$TMP"
cp "$ICD/libvulkan_gfxstream.so" "$ICD/gfxstream_icd.json" "$ICD/gfxstream_probe" "$TMP/"
tar -C "$TMP" -czf "$OUT" .
ls -l "$OUT" "$TMP/libvulkan_gfxstream.so" "$TMP/gfxstream_icd.json" "$TMP/gfxstream_probe"
