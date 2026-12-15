# Clayfin

A Jellyfin client for the TV: a native program that runs straight on a Linux box without a desktop, is
controlled with a remote and plays through mpv.

> **Written by AI.** Almost all of Clayfin's code and documentation was written by Claude, an AI model by
> Anthropic, through Claude Code. A person decided what to build, tested it on a real TV and directed every
> change, but wrote next to none of it. Commits with a `Co-Authored-By: Claude` line show it in the history.
> Keep that in mind when you read, use or change the code.

Clayfin is free software under the GNU General Public License, version 3 or later (see `LICENSE`).

Clayfin is an independent project and not affiliated with or endorsed by the Jellyfin project. "Jellyfin" is
named only to say which server it works with; Clayfin does not use the Jellyfin logo.

## Why Clayfin exists
This project started after trying to run a simple Jellyfin player on my media PC that barely plays 4K Dolby Vision Profile 5 videos. All the options I found had poor performance, ugly user interfaces or didn't work well together with the docker containers running on the same machine. I didn't have enough time to write all this by hand so I decided to try to let AI do all of the hard work and just check for my specific specs and needs. I just wanted something that works, not another side-project.

## Setup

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
         libfontconfig-dev libx11-dev libxext-dev libjpeg62-turbo-dev xwayland

2. Build SDL (Debian's is too old) and libmpv (the submodule `mpv`, at PR #18607: gpu-next in the render
   API). Run `./build-mpv.sh` again whenever mpv changes:

       git submodule update --init
       ./build-sdl.sh && ./build-mpv.sh

3. Build Clayfin. `zig build` uses the libmpv in `mpv-next/` by itself when it is there; the system's lacks
   the gpu-next render API:

       zig build -Doptimize=ReleaseSafe

4. Put the address of the Jellyfin server into `config.yml` (all settings: [Configuration](#configuration)):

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
   - Also installs `deploy/logind-clayfin.conf` and `deploy/70-clayfin-uinput.rules` (see [Apps](#apps)).

Updating mpv (the submodule):

    git -C mpv fetch origin pull/18607/head    # or: master, once the PR is merged
    git -C mpv checkout FETCH_HEAD
    ./build-mpv.sh                             # then test
    git add mpv && git commit -m "Update mpv"

On other machines: `git pull && git submodule update --init`, then `./build-mpv.sh`.

## Configuration

`config.yml`; everything but `server` is optional:

    server: http://192.168.1.10:8096
    external_url: https://jellyfin.example.org   # address for the phone (QR code), if not server

    profile: ask             # "Who is watching?" at each start, with more than one profile (the default)
    profile: last            # the profile used last
    profile: bob             # always this user (the Jellyfin user name)

    username: name           # instead of profiles: a fixed login (plain text, so chmod 600)
    password: "secret"

    audio: [de, en]          # German if the video has it, else English
    subtitles: [none]        # without subtitles; [de, none]: German ones if there are any
    subtitles_for:           # replaces `subtitles` for audio in these languages
      ja: [en]               # English subtitles for Japanese audio
    forced_subtitles: off    # default: on

    dim_after: 10            # minutes without a key until the picture dims (default 5), or off
    next_episode_before: 45  # seconds; "Next episode" at the end without credits (default 30), or off

    server_mac: aa:bb:cc:dd:ee:ff    # if the server does not answer, wake it and wait (up to 3 min)
    tv_mac: 11:22:33:44:55:66        # woken when Clayfin starts (not again after an app)

    refresh_rate: match      # or: fixed (the default), the display keeps its mode
    refresh_rate_wait: 3     # seconds the video waits after a switch, until the TV shows a picture

    icon_font: /usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf   # a .ttf or .otf
    icons:
      audio: musicalnote     # the glyph's name in the font
      play: U+25B6           # or its code point
      back: ←                # or the character

**Languages**
- `de`, `ger`, `deu` and `German` are the same.
- Of several tracks in a language the default one wins; for subtitles a complete one over one that only
  translates foreign parts (forced).
- If no language of a list is there, the video waits with a menu of its tracks (audio with more than one
  track, subtitles with "Off"). The answer also counts for the next episodes of the same show, until Clayfin
  quits.
- Without `audio`, mpv chooses; without `subtitles`, videos start without them.
- Tracks chosen on a phone (see [Control from other devices](#control-from-other-devices)) win over these.

**Forced subtitles** (only translate foreign parts: signs, a scene in another language)
- Shown whenever no full subtitles were chosen (`none`, no `subtitles`, or "Off" in the menu at the start),
  if they are in the language of the audio track.
- Files and Jellyfin mark them; files next to the video by `.forced` in the name (`Film (2023).de.forced.srt`).
- `forced_subtitles: off`: videos without full subtitles start without any.

**Dimming:** paused or on the start page, the picture dims after `dim_after` minutes without a key (against
burn-in); the next key only brings it back.

**Wake-on-LAN**
- The packet goes as a broadcast to port 9 and 7 of the local network.
- Server: Wake-on-LAN on in the BIOS and the network card (`ethtool -s eth0 wol g`).
- TV: often "Turn on via LAN/Wi-Fi" or "Quick Start", ideally wired. Switching it off over the network is
  not supported.

**Refresh rate** (only with `--drm`): films at 23.976 fps judder at 60 Hz (every other frame stays longer).
- Clayfin takes the frame rate Jellyfin found and picks a mode of the same resolution at an exact multiple
  of it: 23.976 fps → 23.976 Hz, else 24 Hz; 25 → 50 Hz; 30 → stays at 60 Hz. If none fits, the mode stays.
- The TV goes black for a moment at each switch; meanwhile the start page stays and keys do nothing.
- Back to the normal mode when the video stops, not between episodes of the same rate.
- The log lists the rates the TV offers at its resolution at the start, and later the chosen one
  (`refresh rate: …`).

**Icons** (default: Lucide, built in)
- A glyph is named as on lucide.dev for Lucide, otherwise by its glyph name in the font (shown e.g. by
  FontForge), or by its code point.
- An icon without a line takes the glyph of its Lucide name from `icon_font` if the font has one, else
  Lucide's. A glyph that is not there is logged, and Lucide's is used.
- Without `icon_font`, the lines pick other Lucide icons (`audio: audio-lines`).
- The icons: `play`, `pause`, `previous` and `next` (chapter), `audio`, `subtitles`, `previous_episode`,
  `next_episode`, `back`, `scroll_left`, `scroll_right`, `search`, `profile` (the start page's button when
  the user has no picture), `add_profile`, `volume_muted`, `volume_zero`, `volume_low`, `volume_high`.
- Each is drawn in its em square, centred in its place; single-colour glyphs only (no colour emoji).

**mpv.conf:** any mpv option, read at startup. Only this file is used, not `~/.config/mpv`. Clayfin starts
from `profile=fast`; `vo` is fixed.

## Profiles

- Open "Who is watching?" with the picture at the right end of "My Media" (behind the search button): a card
  for each profile, and one to add another with Quick Connect.
- Select switches to a profile; the menu key (or the right mouse button) removes one from this box.
- Each profile has its own start page and its own shows removed from Next Up; other devices control Clayfin
  as that user.
- The logins are kept in `~/.local/state/clayfin/profiles` (only readable by the user), so each code is
  needed only once. A profile whose device was removed in Jellyfin disappears.
- Coming back from an app, Clayfin always continues with the profile that was in use.

## Usage

**Start page:** My Media, Continue Watching, Next Up, the apps, and Recently Added per library.
- Arrows select, Enter opens. In "Recently Added", Enter on a show starts its first unwatched episode.
- Started videos resume where you left off. The position is sent to Jellyfin every 10 s, on stop, at the
  end, and at once after a seek, a pause or a change of track or volume.

**Library:** Up/Down move, Left/Right page (both wrap around at the ends), Enter opens or plays,
Esc/Backspace goes back.

**Menu** (menu key, or holding Enter: `hold Return` in `keys.yml`) for the selected video or show:
- play from the beginning, reset the progress, mark as played or unplayed, show in library
- remove from Next Up: only in Clayfin, as Jellyfin cannot do it; the show is back once you play one of its
  episodes. To undo all, delete `~/.local/state/clayfin/hidden-next-up`.
- media info (Up/Down scroll, Left/Right page)

**Search** (the magnifier button at the top right, or S):
- Type on a keyboard (Enter or Down leads to the results), or use the letters on the screen (Right from
  their right edge leads to the results).
- Enter plays a video, or the first unwatched episode of a show; the menu works there as well. Esc goes back.
- Accents do not matter: `u` also finds `ü`.

**Playback**

| Key | Action |
|---|---|
| Left / Right | seek by 10 s |
| Enter, Space | pause |
| Down / Up | to the buttons / back to the progress bar |
| Up, Down, Space, play/pause (controls hidden) | show the controls with play/pause focused |
| Esc, Backspace | stop the video, or close the audio or subtitle menu |
| previous / next, media keys | neighbouring chapter (see below) |
| I (or `--stats`) | frame rate statistics, also logged every second |
| F / Q | fullscreen / quit |

- Buttons: play/pause in the middle, previous and next chapter beside it, audio (note) and subtitles (CC)
  further right. "Previous episode" at the left end and "Next episode" at the right end, if there is one.
- The controls hide after 4 s without a key, but not while paused; paused, the title, the clock and when the
  video would end show at the top.
- Seeking: seeks gather while the keys come quickly; mpv jumps 0.75 s after the last one. Meanwhile a preview
  above the bar shows where it lands: the time, the chapter and a thumbnail if the library has trickplay
  images (Jellyfin: library → Manage → "Enable trickplay image extraction"). Up/Down then jump to the next
  or previous chapter. Chapters are gaps in the bar.
- Previous and next jump to the neighbouring chapter, before the first or after the last one to the previous
  or next episode. A few seconds into a chapter or a video without chapters, previous goes back to its start.
  Without a next episode, next goes to the end of the video.
- Skipping: during a recap, intro or the credits a button above the progress bar skips them. With the
  controls hidden, select presses it; with them, Up from the progress bar reaches it. Needs a plugin on the
  server that finds these parts, such as Intro Skipper (Jellyfin 10.10 or newer).
- From the start of the credits, "Next episode" stays on the screen, also without the controls, and is
  focused: select starts the next episode and marks the current one as watched; any other key brings the
  other buttons. "Skip credits" then only remains if something follows, such as a scene or a preview.
- Without credits (e.g. without such a plugin), "Next episode" shows like this in the last 30 seconds
  (`next_episode_before`).
- Stopping or the end of the video leads back to where you were.

**Volume:** the volume keys change the system's volume, PipeWire's default output through `wpctl` (from
WirePlumber), in steps of 5 up to 100%.
- PipeWire remembers it, and apps play at the same volume. mpv itself stays at 100.
- Without PipeWire, Clayfin changes mpv's volume and remembers it in `~/.local/state/clayfin/volume`; with
  PipeWire, a volume found there is handed to the system once and the file deleted.

**Mouse** (off with `--tv`, which the service on the TV uses):
- A click opens or plays, a right click opens the menu, the wheel or a touchpad scrolls (with Shift
  sideways). The arrow at the top left or the back button of the mouse goes back.
- During a video, moving the mouse shows the controls. A click on the picture pauses, a double click toggles
  fullscreen, the progress bar can be dragged (the preview follows the pointer), the wheel changes the
  volume, and an arrow left of the title stops it.

**Controller:** D-pad, A, B, X (search), Y (menu), Start (quit).

## Control from other devices

Other Jellyfin apps control Clayfin like a Chromecast: on a phone, "Play on" → Clayfin (the host name).
- Play, pause, seek, skip episodes, change the volume and the audio and subtitle tracks there. Tracks chosen
  there win over the languages in the config.
- Clayfin starts what the phone chooses, also over a video that plays, and shows "Started by … on another
  device" for a few seconds.
- A list of several videos starts at the chosen one; episodes then continue as usual. The phone's
  "play next" and "play last" are left out, as Clayfin has no queue.
- The remote control page of the apps (arrows, OK, back, menu) works like the keys; messages sent from the
  dashboard appear at the top of the screen.
- Needs nothing on the server: Clayfin keeps a websocket to it (`/socket`) and connects again when it was
  lost. While an app runs, Clayfin is not there to be controlled.

## Apps

Other programs, such as YouTube in a browser, in `apps.yml`; they get a row of their own on the start page,
after Next Up:

    Name: command                  # short form
    YouTube:                       # long form
      command: cage -- google-chrome --user-data-dir="$HOME/.local/state/clayfin/chrome/{user}" ... https://www.youtube.com/tv
      image: youtube.png           # PNG, 16:9, next to apps.yml or else in images/ of the working directory
      keys: KEY_SELECT=KEY_ENTER   # other keys for this app (Chrome ignores the remote's OK, KEY_SELECT)
      mouse: on                    # or off; default: as Clayfin
      users: alice, bob            # only for these Jellyfin users; default: everyone

- `{user}` in the command is the user in use, made safe for the shell and for paths (lower case; other
  characters than letters, digits, `-` and `_` become `_`); `{user_id}` is the user's id. So each profile can
  have its own browser profile, and with it its own YouTube login. With a login in `config.yml`, both are
  that user.
- An app needs its own display server, such as `cage`.
- Clayfin cannot hand over the screen itself: `deploy/session.sh` runs Clayfin, starts the app when Clayfin
  quits with code 10, and Clayfin again when the app ends. Without the script (as with `./run.sh`) the apps
  are hidden. On the desktop, `./run-apps.sh` runs Clayfin through the script with `apps-local.yml`, whose
  apps open as windows.
- Stopping the service (SIGTERM or SIGHUP to the script) ends a running app as Back does, or Clayfin; as the
  login session moves them out of the service's cgroup, systemd would not. `install.sh` also has logind end
  whatever is left in a session of the user `tv` when it closes (`deploy/logind-clayfin.conf`).

Keys while an app runs (section `apps` of `keys.yml`), by default:
- Home (on the remote a long press of Back), or holding Escape or Back: end the app.
- Power: end the app and the session.
- Volume keys: change the system's volume as in Clayfin, shown in the same indicator on top of the app.
- Back becomes Escape in the app, so a browser goes back in its web app, not in its history; Home reaches only
  the script.

How it works:
- Volume indicator: the script runs `clayfin --volume-overlay` along with the app, as starting it (and with it
  Xwayland) with the first volume key took 1 to 2 s. cage has no layer shell, so the indicator is an X11
  window (override-redirect, of type notification) on cage's Xwayland, which does not take the keyboard from
  the app. SDL needs X11 for it (`build-sdl.sh`); without it, or without Xwayland, only the volume changes.
- `keys:`: the script runs `clayfin --key-proxy`, which takes over the keyboards and passes their keys on
  through virtual keyboards (`/dev/uinput`, made usable for the group `input` by
  `deploy/70-clayfin-uinput.rules`).
- Mouse: an app has the mouse when Clayfin has it, so with `--tv` it gets none: the key proxy also takes over
  the mice, touchpads and wheels and passes on only their keys, and the script gives the app a cursor theme
  whose cursor is invisible (`XCURSOR_PATH`), as cage draws a cursor as long as a mouse exists. `mouse: on`
  is for a browser that should have the mouse on the TV.

## Keys

`keys.yml`, with the names SDL gives the keys, like `S` or `MediaPlayPause`; they are the same on every
system. Special keys of a remote that SDL has no name for go by their system code:

    search: [S, AC Search, KEY_VOICECOMMAND]    # Linux name, as shown by evtest
    search: [S, AC Search, raw 582]             # number, different on every system

- Pressing a key without an action writes its name to the log. X11 cannot deliver codes above 247; DRM can.
- `hold` in front of a key binds it held down for half a second. A key can have one action when tapped and
  another when held; it then acts when let go, or when held long enough:

      select: [Return]
      menu: [Application, hold Return]

- The section `apps` holds the keys while an app runs: `close` (back to Clayfin) and `quit`. The script reads
  the input devices itself, so they take the names evtest shows, like `KEY_HOMEPAGE`, also with `hold`.

## Surround sound and an AV receiver

Clayfin plays the file as it is on the server, so the original audio track reaches mpv. mpv decodes it and
PipeWire sends PCM to the HDMI output. Its default profile is stereo, which mixes 5.1 and 7.1 down to two
channels. For all channels, choose a surround profile of the card once; WirePlumber keeps it. Run it as
the user of the session: on the TV `sudo -u tv XDG_RUNTIME_DIR=/run/user/$(id -u tv) pactl …`
(`pactl` is in `pulseaudio-utils`, it talks to `pipewire-pulse`):

    pactl list cards                     # the card's name and its profiles, e.g. output:hdmi-surround71
    pactl set-card-profile alsa_card.pci-0000_00_1f.3 output:hdmi-surround71

That is enough for most receivers: HDMI carries up to 8 channels of lossless PCM, also from TrueHD and
DTS-HD MA. Passing the compressed track through, for the receiver to decode, is only needed for what PCM
cannot carry, Dolby Atmos (in TrueHD or E-AC3) and DTS:X, or for the receiver's own processing.
It needs both:

1. mpv, in `mpv.conf` (in `/etc/clayfin` on the TV), with only the formats the receiver decodes:

       audio-spdif=ac3,eac3,dts,dts-hd,truehd

2. PipeWire: its HDMI output must accept these formats, which it does not by default. The number of the
   output comes first in `pactl list short sinks`; the formats are separated by `;`. WirePlumber keeps
   them as well:

       pactl set-sink-formats 57 'pcm; ac3-iec61937; eac3-iec61937; dts-iec61937; dtshd-iec61937; truehd-iec61937'

The formats the receiver accepts are listed in `/proc/asound/card*/eld#*` (`coding_type`), as the receiver
reported them over HDMI. TrueHD and DTS-HD MA need the full HDMI bandwidth for audio (8 channels at 192 kHz);
an adapter from DisplayPort to HDMI may not carry that, then only AC3, E-AC3 and DTS get through. The
receiver's display shows what arrives, such as "Dolby TrueHD" or "Atmos" instead of "Multi Ch PCM".

While a track passes through, the volume keys change nothing that is heard: neither PipeWire nor mpv can
make a compressed track quieter, only the receiver can. Clayfin's indicator still moves. Tracks in
other formats, such as AAC, are still decoded and follow the volume keys.

## License

Copyright (C) 2026 the Clayfin authors (see the AI note at the top).

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General
Public License as published by the Free Software Foundation, either version 3 of the License, or (at your
option) any later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See `LICENSE` for
the full text.

A note on copyright: Clayfin's code was written almost entirely by an AI. In some countries, the USA among
them, work generated by AI without enough human authorship may not be protected by copyright at all. Where
that is the case, parts of Clayfin may be in the public domain, and the GPL cannot be enforced for them. The
license is given in good faith; it does not claim more rights than exist.

## Credits and third-party licenses

Clayfin is built on the work of others. Their parts keep their own licenses.

In this repository (`vendor/`):

- [Clay](https://github.com/nicbarker/clay) by Nic Barker, the UI layout library and the origin of the name:
  zlib license, at the end of `vendor/clay.h`.
- [Lucide](https://lucide.dev) icons, built into the program as a font: ISC license; the icons Lucide took
  from [Feather](https://feathericons.com) are under the MIT license. Both texts are in
  `vendor/lucide/LICENSE`.

Built from source by `build-mpv.sh` and `build-sdl.sh` and installed with Clayfin to `/opt/clayfin/lib`:

- [mpv](https://mpv.io) (libmpv): built with its GPL features, so GPL-2.0-or-later; this is also why every
  Clayfin binary is GPL.
- [libplacebo](https://code.videolan.org/videolan/libplacebo), linked into libmpv: LGPL-2.1-or-later.
- [SDL 3](https://libsdl.org): zlib license.

Used from the system:

- [FFmpeg](https://ffmpeg.org) (through mpv): LGPL-2.1-or-later or GPL, depending on how the distribution
  builds it.
- [FreeType](https://freetype.org): FreeType License (FTL) or GPL-2.0, at the user's choice; Clayfin
  uses it under the FTL, which is compatible with the GPL-3.0.
- [Fontconfig](https://www.freedesktop.org/wiki/Software/fontconfig/): MIT license.
- [libjpeg-turbo](https://libjpeg-turbo.org): IJG, BSD-3-Clause and zlib licenses.

[Jellyfin](https://jellyfin.org) is the media server Clayfin talks to; it is not part of Clayfin.
