#!/bin/sh
# Builds libphmvib.so and vibwrap with the Android NDK (r27 tested).
#   NDK=<ndk>/toolchains/llvm/prebuilt/<host>/bin sh build_hal.sh
# Regenerates pcm_data.h first when firmware/cs40l26.bin is present.
[ -n "$NDK" ] || { echo "set NDK to the NDK llvm bin dir"; exit 1; }
cd "$(dirname "$0")" || exit 1
EXE=""; [ -f "$NDK/clang.exe" ] && EXE=.exe
if [ -f firmware/cs40l26.bin ]; then python -I gen_pcm.py >/dev/null || exit 1; fi
"$NDK/clang++$EXE" --target=aarch64-linux-android31 -O2 -Wall -Wextra -Wno-unused-parameter -std=c++17 \
  -fPIC -shared -static-libstdc++ -fvisibility=hidden -o libphmvib.so phmvib.cpp -lbinder_ndk -llog -ldl &&
"$NDK/clang$EXE" --target=aarch64-linux-android31 -O2 -Wall -o vibwrap vibwrap.c &&
echo "built libphmvib.so vibwrap"
