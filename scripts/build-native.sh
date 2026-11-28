#!/bin/bash
# Builds the Windows and Linux versions with zig (cross-compiles from macOS or Linux).
#   VERSION=1.2.0 scripts/build-native.sh [windows|linux|all]
# Output: build/native/MechKeys-<version>-windows-x64.exe, -windows-arm64.exe, -linux-x64, -linux-arm64
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
VERSION="${VERSION#v}"
TARGETS="${1:-all}"
ZIG="${ZIG:-zig}"
OUT=build/native
mkdir -p "$OUT"

python3 scripts/embed_sounds.py Sounds build/sounds_data.c

# 1.2.3-beta -> 1,2,3,0 for the Windows version resource
IFS=. read -r MAJ MIN PAT <<<"${VERSION%%-*}"
VER_COMMA="${MAJ:-0},${MIN:-0},${PAT:-0},0"

COMMON=(-Os -std=c11 -Wall -Wextra -Wno-unused-function -Icore -DMECHKEYS_VERSION="\"$VERSION\""
        -ffunction-sections -fdata-sections -s)
SRC=(core/mechkeys.c build/sounds_data.c)

if [[ "$TARGETS" == all || "$TARGETS" == windows ]]; then
  "$ZIG" rc "/dMK_VER_COMMA=$VER_COMMA" "/dMK_VER_STR=\"$VERSION\"" windows/mechkeys.rc "$OUT/mechkeys.res"
  for arch in x86_64:x64 aarch64:arm64; do
    "$ZIG" cc -target "${arch%%:*}-windows-gnu" "${COMMON[@]}" -municode -Wl,--subsystem,windows \
      -DMA_ENABLE_ONLY_SPECIFIC_BACKENDS -DMA_ENABLE_WASAPI -DMA_ENABLE_DSOUND -DMA_ENABLE_WINMM \
      "${SRC[@]}" windows/main.c "$OUT/mechkeys.res" -Wl,--gc-sections \
      -luser32 -lshell32 -ladvapi32 -lole32 -lwinmm \
      -o "$OUT/MechKeys-$VERSION-windows-${arch##*:}.exe"
  done
  rm -f "$OUT/mechkeys.res" "$OUT"/*.pdb
fi

if [[ "$TARGETS" == all || "$TARGETS" == linux ]]; then
  for arch in x86_64:x64 aarch64:arm64; do
    # glibc 2.28+ (Debian 10, Ubuntu 18.10, RHEL 8 and newer). Audio libraries are loaded at runtime.
    "$ZIG" cc -target "${arch%%:*}-linux-gnu.2.28" "${COMMON[@]}" \
      -DMA_ENABLE_ONLY_SPECIFIC_BACKENDS -DMA_ENABLE_PULSEAUDIO -DMA_ENABLE_ALSA -DMA_ENABLE_JACK \
      "${SRC[@]}" linux/main.c -Wl,--gc-sections -ldl -lpthread -lm \
      -o "$OUT/MechKeys-$VERSION-linux-${arch##*:}"
  done
fi

ls -lh "$OUT"
