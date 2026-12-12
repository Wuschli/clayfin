export PKG_CONFIG_PATH=$PWD/mpv-next/lib/pkgconfig
export LD_LIBRARY_PATH=$PWD/mpv-next/lib
zig build run -- "$@"
