# Setup

Needs Zig 0.16.0, SDL3 3.4 or newer, libmpv with gpu-next in the render API, GLES 3.0, FreeType and
Fontconfig. In `vendor/`: Clay v0.14 and the Lucide icon font (built into the program;
`vendor/lucide/update.sh [VERSION]` fetches another version). The steps are for Debian 13.

1. Install the packages, and Zig 0.16.0 from ziglang.org:

       sudo apt install \
         ca-certificates curl xz-utils git build-essential pkg-config cmake \
         meson ninja-build nasm python3-jinja2 glslang-dev libdrm-dev \
         libgbm-dev libudev-dev libegl-dev libgles-dev libva-dev \
         libdisplay-info-dev libasound2-dev libpulse-dev libpipewire-0.3-dev \
         libavcodec-dev libavdevice-dev libavfilter-dev libavformat-dev \
         libswresample-dev libswscale-dev libass-dev libfreetype-dev \
         libfontconfig-dev libx11-dev libxext-dev libjpeg62-turbo-dev xwayland \
         libdrm-tests

2. Build SDL (Debian's is too old) and libmpv (the submodule `mpv`, at PR #18607: gpu-next in the render
   API). Run `./build-mpv.sh` again whenever mpv changes:

       git submodule update --init
       ./build-sdl.sh && ./build-mpv.sh

3. Build Clayfin. `zig build` uses the libmpv in `mpv-next/` by itself when it is there; the system's lacks
   the gpu-next render API:

       zig build -Doptimize=ReleaseSafe

4. Put the address of the Jellyfin server into `config.yml` (all settings: [config.md](config.md)):

       server: http://192.168.1.10:8096

5. Turn on Quick Connect in the server's dashboard (General).

6. Try it:

       ./run.sh            # window
       ./run.sh --drm      # DRM/KMS (from a TTY without a desktop)
       ./run.sh --tv       # for a remote: no cursor, the mouse does nothing

   Options: `--config FILE` (default `config.yml`), `--keys FILE`, `--apps FILE` (default `apps.yml`),
   `--mpv-config FILE` (default `mpv.conf`), `--stats`, `--tv`, `--drm`.

7. Sign in. Clayfin shows a Quick Connect code; the user who confirms it becomes a profile of this box:
   - enter the code in another Jellyfin app where you are signed in (Settings → Quick Connect), or
   - scan the QR code next to it: the phone's browser opens Jellyfin's Quick Connect page with the code
     filled in (sign in if needed), then "Authorize". It leads to `server:`; if the phone reaches the server
     under another address (`server:` is a LAN address or a name only the box knows), set
     `external_url: https://jellyfin.example.org`.

8. Install on the TV:

       sudo deploy/install.sh
       sudo systemctl start clayfin

   - Installs to `/opt/clayfin`; settings live in `/etc/clayfin` (`config.yml`, `keys.yml`, `mpv.conf`,
     `apps.yml`). Existing settings there are kept; `config.yml` is copied from the project directory if
     there is none yet (`root:tv`, mode 640).
   - `clayfin.service` runs as user `tv`, with `--drm --tv`.
   - `clayfin-power.service` starts it with the power key of the remote; `quit: [Q, Power]` in `keys.yml`
     ends it.
   - Also installs `deploy/logind-clayfin.conf` and `deploy/70-clayfin-uinput.rules` (see [Apps](usage.md#apps)).
   - Switches the TV's signal off when Clayfin stops (see [The TV's signal](#the-tvs-signal)).

## The TV's signal

When Clayfin stops, `hdmi-power.sh off` switches the signal to the TV off, so that the TV goes to standby or
shows "no signal" instead of a black console; `hdmi-power.sh on` switches it on again before Clayfin starts.
`clayfin.service` runs it (through `screen-off.sh`, 2 s after the stop, as systemd resets the console first).

- How: the output's DPMS property is set to off with `modetest` (package `libdrm-tests`), and the console
  and framebuffer are blanked, as they would switch the picture on again.
- Optional: without `modetest` it does nothing and says so in the log
  (`journalctl -u clayfin -u clayfin-screen-off`).
- The output is the first connected one in `/sys/class/drm`, the driver that of its card. Settings, all
  optional, in `/etc/clayfin/hdmi-power.conf`:

      HDMI_POWER=off        # do nothing
      CONNECTOR=HDMI-A-1    # the TV's output, as in /sys/class/drm/card*-NAME

- By hand, as root: `/opt/clayfin/bin/hdmi-power.sh off` (or `on`) while Clayfin is stopped.

## Updating mpv

The submodule:

    git -C mpv fetch origin pull/18607/head    # or: master, once the PR is merged
    git -C mpv checkout FETCH_HEAD
    ./build-mpv.sh                             # then test
    git add mpv && git commit -m "Update mpv"

On other machines: `git pull && git submodule update --init`, then `./build-mpv.sh`.
