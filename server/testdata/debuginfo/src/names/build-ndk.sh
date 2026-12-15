#!/bin/sh
# Builds, with the Android NDK's clang and lld, the fixtures of what the reader inflates and relocates:
# libnames-zlib.so and libnames-zstd.so (libnames.so's sources, their debug sections compressed by -gz) and
# relocated-<abi>.o (an object file of each of the NDK's ABIs, its debug sections relocated by .rela or .rel
# sections). Run on Linux:
#   src/names/build-ndk.sh <out dir>
set -eu
out=$(cd "$1" && pwd)
cd "$(dirname "$0")"
ndk=29.0.14206865
bin=${ANDROID_HOME:?the Android SDK}/ndk/$ndk/toolchains/llvm/prebuilt/linux-x86_64/bin
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cc="$bin/clang --target=aarch64-linux-android -fPIC -O2"
map=-fdebug-prefix-map="$PWD"=/build/names
for gz in zlib zstd; do
  $cc -c nodebug.c -o "$tmp/nodebug.o"
  $cc -g -gz=$gz "$map" -c main.c -o "$tmp/main.o"
  $cc -x c++ -std=c++17 -g -gz=$gz "$map" -DSTD_NS=__ndk1 -c names.cpp -o "$tmp/names.o"
  "$bin/clang" --target=aarch64-linux-android -fuse-ld=lld -shared -nostdlib -Wl,--compress-debug-sections=$gz \
    "$tmp/main.o" "$tmp/names.o" "$tmp/nodebug.o" -Wl,--build-id=sha1 -o "$out/libnames-$gz.so"
done
for target in aarch64-linux-android:arm64 armv7a-linux-androideabi:arm i686-linux-android:x86 \
  x86_64-linux-android:x86_64; do
  "$bin/clang" --target="${target%:*}" -fPIC -O2 -g "$map" -c relocated.c -o "$out/relocated-${target#*:}.o"
done
