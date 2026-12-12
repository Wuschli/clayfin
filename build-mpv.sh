#!/bin/sh
# Builds libmpv with PR #18607 (gpu-next in the render API) into ./mpv-next
set -eu
# Pinned, so every machine builds the same tested version.
MPV=16563d120f3260cdc0beb1b07f199818fc32dd8c
LIBPLACEBO=35186cffdf9f52597561c1549ecac710374aa3a0
ROOT=$PWD
[ -d mpv ] || git clone https://github.com/mpv-player/mpv
cd mpv
git fetch origin "$MPV"
git checkout -q "$MPV"
[ -d subprojects/libplacebo ] || git clone --recursive https://github.com/haasn/libplacebo subprojects/libplacebo
git -C subprojects/libplacebo fetch origin "$LIBPLACEBO"
git -C subprojects/libplacebo checkout -q "$LIBPLACEBO"
git -C subprojects/libplacebo submodule update --init --recursive
meson setup build --prefix="$ROOT/mpv-next" --libdir=lib --buildtype=release \
  -Dlibmpv=true -Dcplayer=false -Dvaapi=enabled -Ddrm=enabled \
  --force-fallback-for=libplacebo
meson install -C build
