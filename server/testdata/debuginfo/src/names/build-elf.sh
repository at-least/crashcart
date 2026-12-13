#!/bin/sh
# Builds /out/libnames.so for aarch64 as the Android NDK does (clang, lld,
# DWARF 5, a GNU build id), in a container:
#   docker run --rm -v "$PWD":/src:ro -v <out dir>:/out debian:trixie sh /src/build-elf.sh
set -eu
cd "$(dirname "$0")"
apt-get update -qq && apt-get install -y -qq clang lld >/dev/null
cc="clang --target=aarch64-linux-android -fPIC -O2"
$cc -c nodebug.c -o /tmp/nodebug.o
$cc -g -fdebug-prefix-map="$PWD"=/build/names -c main.c -o /tmp/main.o
$cc -x c++ -std=c++17 -g -fdebug-prefix-map="$PWD"=/build/names -DSTD_NS=__ndk1 -c names.cpp -o /tmp/names.o
link="clang --target=aarch64-linux-android -fuse-ld=lld -shared -nostdlib /tmp/main.o /tmp/names.o /tmp/nodebug.o"
$link -Wl,--build-id=sha1 -o /out/libnames.so
