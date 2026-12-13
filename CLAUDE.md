# Push and deploy

Clayfin runs on the TV box `media-pc` (Debian 13) as the systemd service `clayfin`, as user `tv`.

## Push

Work happens on `main`. Commit and push only after the user agreed:

    git push origin HEAD:main

If the git remote answers slowly, wait instead of starting a second push, and check whether the push already arrived (`git fetch`, then compare `origin/main` with `HEAD`).

## Build and deploy on media-pc

The user runs these on `media-pc` (they need `sudo`), in `~/clayfin`:

    cd ~/clayfin && git pull
    PATH=$PATH:~/.local/zig/zig-x86_64-linux-0.16.0 PKG_CONFIG_PATH=$PWD/mpv-next/lib/pkgconfig zig build -Doptimize=ReleaseSafe
    sudo systemctl stop clayfin
    sudo deploy/install.sh
    sudo systemctl start clayfin

- The build is only needed when `src/` or `build.zig` changed. Changes in `deploy/` only need `install.sh`.
- `install.sh` copies the program, the scripts in `deploy/` and the libraries to `/opt/clayfin`, and the service files to `/etc/systemd/system`.
- It keeps `/etc/clayfin` (`config.yml`, `keys.yml`, `mpv.conf`). New defaults in the repo's `keys.yml` or `mpv.conf` do not reach the TV by themselves; tell the user what to add there.
- mpv and SDL are built separately with `./build-mpv.sh` and `./build-sdl.sh`, only when they change.

## Checking media-pc

`ssh media-pc` works without a password, but only for reading: no `sudo`, no changes, and never disturb a running video.

- Logs of the program: `journalctl _UID=1001` (the session of `tv`, not `-u clayfin`).
- Start and stop of the service: `journalctl -u clayfin`.
- Display state: `cat /sys/class/drm/card0-DP-1/dpms`.
- Never run GPU tests on media-pc; they caused i915 GPU hangs.
