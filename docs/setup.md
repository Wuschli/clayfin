# Setup

Needs Zig 0.16, SDL3 3.4 or newer, libmpv with gpu-next in the render API, GLES 3.0, FreeType and
Fontconfig. In `vendor/`: Clay v0.14 and the Lucide icon font (built into the program;
`vendor/lucide/update.sh [VERSION]` fetches another version). The steps are for Debian 13.

- **Zig 0.16.x exactly.** Zig changes from version to version; `build.zig` stops with a clear message on
  any other version.
- **A patched libmpv.** Clayfin renders video through mpv's gpu-next renderer in the render API
  (`MPV_RENDER_API_TYPE_OPENGL_NEXT`). That comes from mpv's pull request
  [#18607](https://github.com/mpv-player/mpv/pull/18607), which is not merged yet, so no distribution's
  libmpv has it, and Clayfin does not build against one. The submodule `mpv` points at that pull request's
  commit (GitHub serves it to `git submodule update` like any other), and `build-mpv.sh` builds it with
  libplacebo into `mpv-next/`. Once the pull request is merged and released, the system's libmpv will do.

## Installing a release

For Debian 13 on x86_64, each [release](https://github.com/Wuschli/clayfin/releases) has a built archive,
`clayfin-VERSION-debian13-x86_64.tar.gz`, with the program and its own libmpv and SDL: nothing to build.

1. The libraries it uses from Debian, and the VA-API driver of the GPU (`intel-media-va-driver` for Intel
   from Broadwell on, in `non-free`; `mesa-va-drivers` for AMD):

       sudo apt install libasound2t64 libass9 libavcodec61 libavdevice61 libavfilter10 libavformat61 \
         libavutil59 libswresample5 libswscale8 libdisplay-info2 libdrm2 libegl1 libgles2 libgbm1 \
         libfontconfig1 libfreetype6 libjpeg62-turbo libpipewire-0.3-0t64 libpulse0 libva2 libva-drm2 \
         libx11-6 libxext6 libxfixes3 libxcursor1 libxi6 libxrandr2 libxss1 libxkbcommon0 libudev1 \
         libdrm-tests evtest

2. Unpack it, and put the server's address into `config.yml`:

       tar xzf clayfin-*-debian13-x86_64.tar.gz && cd clayfin-*-debian13-x86_64
       cp config.example.yml config.yml      # then set server:

3. Continue with step 5 below (Quick Connect); to try it first:
   `LD_LIBRARY_PATH=$PWD/mpv-next/lib zig-out/bin/clayfin --drm` from a text console. Step 8 installs it
   with `sudo deploy/install.sh` from the unpacked directory, as from a build.

## Building

1. Install the packages, and Zig 0.16.0 from ziglang.org:

       sudo apt install \
         ca-certificates curl xz-utils git build-essential pkg-config cmake \
         meson ninja-build nasm python3-jinja2 glslang-dev libdrm-dev \
         libgbm-dev libudev-dev libegl-dev libgles-dev libva-dev \
         libdisplay-info-dev libasound2-dev libpulse-dev libpipewire-0.3-dev \
         libavcodec-dev libavdevice-dev libavfilter-dev libavformat-dev \
         libswresample-dev libswscale-dev libass-dev libfreetype-dev \
         libfontconfig-dev libx11-dev libxext-dev libjpeg62-turbo-dev xwayland \
         libxcursor-dev libxi-dev libxrandr-dev libxfixes-dev libxss-dev \
         libxkbcommon-dev libdrm-tests evtest

2. Build SDL (Debian's is too old) and libmpv (the submodule `mpv`, at PR #18607: gpu-next in the render
   API). Run `./build-mpv.sh` again whenever mpv changes:

       git submodule update --init
       ./build-sdl.sh && ./build-mpv.sh

3. Build Clayfin. `zig build` uses the libmpv in `mpv-next/` by itself when it is there; the system's lacks
   the gpu-next render API:

       zig build -Doptimize=ReleaseSafe

   `zig build test` runs the unit tests.

4. Copy `config.example.yml` to `config.yml` and put the address of the Jellyfin server into it (all
   settings: [config.md](config.md)):

       server: http://192.168.1.10:8096

5. Turn on Quick Connect in the server's dashboard (General).

6. Try it:

       ./run.sh            # window
       ./run.sh --drm      # DRM/KMS (from a TTY without a desktop)
       ./run.sh --tv       # for a remote: no cursor, the mouse does nothing

   Options: `--config FILE` (default `config.yml`), `--keys FILE`, `--apps FILE` (default `apps.yml`),
   `--mpv-config FILE` (default `mpv.conf`), `--stats`, `--tv`, `--drm`, `--version`.

7. Sign in. Clayfin shows a Quick Connect code; the user who confirms it becomes a profile of this box:
   - enter the code in another Jellyfin app where you are signed in (Settings → Quick Connect), or
   - scan the QR code next to it: the phone's browser opens Jellyfin's Quick Connect page with the code
     filled in (sign in if needed), then "Authorize". It leads to `server:`; if the phone reaches the server
     under another address (`server:` is a LAN address or a name only the box knows), set
     `external_url: https://jellyfin.example.org`.

8. Install on the TV. `install.sh` asks whether Clayfin should run as a new user or an existing one, and
   its name (default `tv`; on an update the installed one). `--user NAME` skips the questions and creates
   the user if there is none; without a terminal it takes the default. It changes the system as follows:
   - the user: created without a login shell if new; added to the groups `video`, `render`, `input` and
     `audio` (one that does not exist is skipped with a note); lingering on (`loginctl enable-linger`), so
     PipeWire keeps running between sessions. The service runs with the group of the same name as the
     user if there is one, else with the user's own group.
   - `/opt/clayfin`: the program, its scripts and the libraries from `mpv-next/lib`
   - `/etc/clayfin`: `keys.yml`, `mpv.conf`, `apps.yml` and `config.yml` (copied from the project directory
     if it is there, readable by that group, mode 640); existing files are kept. `apps.yml` holds only an
     example, YouTube in Chrome inside cage, commented out (see [Apps](usage.md#apps)).
   - `/etc/systemd/system`: `clayfin.service` (with the chosen user in `User=` and `Group=`) and
     `clayfin-power.service`
   - `/etc/systemd/logind.conf.d/clayfin.conf` (with the chosen user): logind ends what is left of the
     user's session when it closes (see [Apps](usage.md#apps))
   - `/etc/udev/rules.d/70-clayfin-uinput.rules` and `/etc/modules-load.d/clayfin.conf`: the module
     `uinput`, usable by the group `input`, for the key proxy of apps

       sudo deploy/install.sh
       sudo systemctl start clayfin

   - `clayfin.service` runs Clayfin with `--drm --tv` on tty7, its own console, which it switches to; no
     login prompt (getty) runs there. Another console needs the same number in `TTYPath=`, `Conflicts=` and
     the `chvt` line of the service.
   - When it stops, the TV's signal is switched off (see [The TV's signal](#the-tvs-signal)).
   - `quit: [Q, Power]` in `keys.yml` ends it.

9. Optional: start Clayfin with the power key of the remote or with a controller. `clayfin-power.service`
   watches all keyboard devices with `evtest`, also ones plugged in later (only some:
   `DEVICES="/dev/input/by-id/usb-MyRemote-*-event-kbd"` in `/etc/clayfin/power-key.conf`). While Clayfin
   runs, the key quits it through `keys.yml`; if it is still running 10 s later, the service stops it. It also
   starts Clayfin when a game controller connects, so when it is switched on, or when its Xbox button is
   tapped; not within 10 s after Clayfin quit, as a controller may connect again by itself then. When Clayfin
   stops, Bluetooth controllers are disconnected (`controllers-off.sh`, 2 s after the stop), which switches an
   Xbox Series controller off. Older Xbox controllers blink and search for a while first; Bluetooth has no
   command to switch them off, only holding their Xbox button for about 6 s does it at once. For it to connect
   again when switched on, it has to be trusted: [Controllers](usage.md#controllers) in Clayfin does that when
   it pairs one. `CONTROLLER=off` in the same file turns both off.
   logind switches the machine off with the power key by default, so turn that off first:

       printf '[Login]\nHandlePowerKey=ignore\n' | sudo tee /etc/systemd/logind.conf.d/power-key.conf
       sudo systemctl reload systemd-logind
       sudo systemctl enable --now clayfin-power

## Uninstall

    sudo deploy/uninstall.sh

Removes everything listed in step 8 and asks whether to delete the settings in `/etc/clayfin` and the user
with its home (default: keep both). `--keep` keeps both, `--purge` deletes both, without asking; without a
terminal it keeps both. A kept user stays in the groups and keeps lingering. The files of step 9
(`power-key.conf` of logind) stay.

## Update

    git pull && git submodule update --init
    ./build-mpv.sh                      # only if the submodule mpv changed; ./build-sdl.sh likewise for SDL
    zig build -Doptimize=ReleaseSafe
    sudo systemctl stop clayfin
    sudo deploy/install.sh              # asks again; Enter keeps the installed user
    sudo systemctl start clayfin

The settings in `/etc/clayfin` are kept, so new defaults of `keys.yml`, `mpv.conf` or `apps.yml` do not reach
them by themselves: compare them with the ones in the repository.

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
