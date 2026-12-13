cd ~/clayfin && git pull
PATH=$PATH:~/.local/zig/zig-x86_64-linux-0.16.0 PKG_CONFIG_PATH=$PWD/mpv-next/lib/pkgconfig zig build -Doptimize=ReleaseSafe
sudo systemctl stop clayfin
sudo deploy/install.sh
sudo systemctl start clayfin