#!/bin/sh
# Builds SDL 3.4 into ./mpv-next, next to libmpv. Only needed where the
# distribution is older (Debian 13 has 3.2). Without X11 and Wayland, so the
# result only works with --drm.
set -eu
TAG=release-3.4.22
ROOT=$PWD
[ -d sdl ] || git clone --depth 1 --branch "$TAG" https://github.com/libsdl-org/SDL sdl
cmake -S sdl -B sdl/build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$ROOT/mpv-next" -DCMAKE_INSTALL_LIBDIR=lib \
  -DSDL_UNIX_CONSOLE_BUILD=ON -DSDL_X11=OFF -DSDL_WAYLAND=OFF -DSDL_KMSDRM=ON -DSDL_STATIC=OFF -DSDL_TEST_LIBRARY=OFF
cmake --build sdl/build --parallel "$(nproc)"
cmake --install sdl/build
