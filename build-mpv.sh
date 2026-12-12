#!/bin/sh
# Builds libmpv with PR #18607 (gpu-next in the render API) into ./mpv-next
set -eu
# Builds whatever is checked out in the mpv submodule.
# libplacebo has to live inside mpv, so its version is pinned here.
LIBPLACEBO=35186cffdf9f52597561c1549ecac710374aa3a0
ROOT=$PWD
[ -e mpv/.git ] || git submodule update --init mpv
cd mpv
[ -d subprojects/libplacebo ] || git clone --recursive https://github.com/haasn/libplacebo subprojects/libplacebo
git -C subprojects/libplacebo fetch origin "$LIBPLACEBO"
git -C subprojects/libplacebo checkout -q "$LIBPLACEBO"
git -C subprojects/libplacebo submodule update --init --recursive
meson setup build --prefix="$ROOT/mpv-next" --libdir=lib --buildtype=release \
  -Dlibmpv=true -Dcplayer=false -Dvaapi=enabled -Ddrm=enabled \
  --force-fallback-for=libplacebo
meson install -C build
