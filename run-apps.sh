#!/usr/bin/env bash
# Like run.sh, but through deploy/session.sh with apps-local.yml, so the apps
# on the start page work on the desktop.
set -e
export PKG_CONFIG_PATH=$PWD/mpv-next/lib/pkgconfig
export LD_LIBRARY_PATH=$PWD/mpv-next/lib
zig build
CLAYFIN=$PWD/zig-out/bin/clayfin exec deploy/session.sh --apps apps-local.yml "$@"
