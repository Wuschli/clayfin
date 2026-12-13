# Testing

Test against a throwaway Jellyfin on this machine, never against the user's server (192.168.1.10) or on media-pc.
Everything lives in the session's scratchpad, not in the repo.

## Throwaway Jellyfin

Same version as the user's server:

    podman run -d --name clayfin-test -p 127.0.0.1:18200:8096 \
      -v $PWD/jf/config:/config:Z -v $PWD/jf/cache:/cache:Z -v $PWD/jf/media:/media:ro,Z \
      docker.io/jellyfin/jellyfin:10.11.11

- `jf/media` holds short test videos made with ffmpeg: `shows/Alpha Show/Season 01/Alpha Show S01E01.mkv`
  and so on (also a season 00 with a special), and `movies/<Name> (<Year>)/<Name> (<Year>).mkv`, some with
  an external `.srt`. Names with umlauts and `&`, `%` are useful for the search.
- A small Python script does the setup through the API: `/Startup/Configuration`, `/Startup/User`
  (user `t`, password `test`), `/Startup/Complete`, then two libraries via `/Library/VirtualFolders`
  (`tvshows`, `movies`) and `/Library/Refresh`. It also sets played state and positions for a test
  (`/UserItems/{id}/UserData`) and prints them afterwards to check what Clayfin changed.
- Clayfin gets its own config with `server: http://localhost:18200` and that user.
- Afterwards: `podman rm -f clayfin-test` and `podman rmi docker.io/jellyfin/jellyfin:10.11.11`.

For cases a real server cannot produce easily (lost server, many libraries, long rows) a tiny Python
mock server on 127.0.0.1 answers the few endpoints Clayfin uses.

## Running Clayfin without a screen

    env HOME=<scratch home> SDL_VIDEO_DRIVER=offscreen SHOTS=<dir> SCRIPT="<steps>" LD_PRELOAD=<shim.so> \
      LD_LIBRARY_PATH=$PWD/mpv-next/lib timeout 60 zig-out/bin/tv --config <test config> --keys keys.yml --mpv-config <empty file>

- `HOME` points into the scratchpad, so the user's `~/.local/state/clayfin` stays untouched.
- The shim is a small C library (`gcc -shared -fPIC ... -lSDL3 -lGLESv2`) that wraps `SDL_GL_SwapWindow`.
  It saves every frame as a PPM in `$SHOTS` and, from a thread, pushes SDL events from `$SCRIPT`:
  key names (`Down`, `Return`), held keys, raw system codes, text input, mouse moves, clicks, drags,
  wheel steps and pauses.
- ffmpeg turns the frames into one contact sheet, which is then looked at.
- Unit tests: `zig test src/<file>.zig` for files without `c` imports; there is no `zig build test`.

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
