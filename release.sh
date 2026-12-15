#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Packs the built program into clayfin-VERSION-debian13-ARCH.tar.gz: the program,
# the libraries of mpv-next/lib, deploy/, the docs and the default settings,
# laid out like the project directory, so deploy/install.sh works from the
# unpacked archive. Run on Debian 13 after ./build-sdl.sh, ./build-mpv.sh and
# zig build -Doptimize=ReleaseSafe; the libraries fit only that distribution.
set -eu
[ -x zig-out/bin/clayfin ] || { echo "build first" >&2; exit 1; }
version=$(LD_LIBRARY_PATH=mpv-next/lib zig-out/bin/clayfin --version | cut -d' ' -f2)
name=clayfin-$version-debian13-$(uname -m)
tmp=$(mktemp -d)
trap 'rm -rf "${tmp:?}"' EXIT
dir=$tmp/$name
mkdir -p "$dir/zig-out/bin" "$dir/mpv-next/lib"
cp zig-out/bin/clayfin "$dir/zig-out/bin/"
cp -P mpv-next/lib/*.so* "$dir/mpv-next/lib/"
cp -r deploy docs "$dir/"
cp keys.yml mpv.conf apps.yml config.example.yml README.md CHANGELOG.md LICENSE "$dir/"
tar -C "$tmp" -czf "$name.tar.gz" "$name"
echo "$name.tar.gz"
