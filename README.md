# Clayfin

A Jellyfin client for the TV: a native program that runs straight on a Linux box without a desktop, is
controlled with a remote and plays through mpv.

> **Written by AI.** Almost all of Clayfin's code and documentation was written by Claude, an AI model by
> Anthropic, through Claude Code. A person decided what to build, tested it on a real TV and directed every
> change, but wrote next to none of it. Commits with a `Co-Authored-By: Claude` line show it in the history.
> Keep that in mind when you read, use or change the code.

![The start page: Continue Watching, Next Up and the libraries](docs/screenshots/start-page.jpg)

<p>
  <img src="docs/screenshots/player.jpg" width="49%" alt="A paused episode with the controls">
  <img src="docs/screenshots/who-is-watching.jpg" width="49%" alt="Who is watching? with three profiles">
</p>

Clayfin is free software under the GNU General Public License, version 3 or later (see `LICENSE`).
It is a personal project: it works on the hardware it was made for, issues are welcome, but there are no
promises.

Clayfin is an independent project and not affiliated with or endorsed by the Jellyfin project. "Jellyfin" is
named only to say which server it works with; Clayfin does not use the Jellyfin logo.

## Features

- Runs straight on the graphics hardware (DRM/KMS), without a desktop, as a systemd service; also in a window.
- Plays through mpv's gpu-next renderer with VA-API hardware decoding, HDR tone mapping and, optionally, the
  display's refresh rate switched to the video's frame rate.
- Signs in with Quick Connect: a code, or a QR code for the phone. Several profiles with "Who is watching?".
- Start page with Continue Watching, Next Up, Recently Added and the libraries; search.
- Resumes where you left off, chapters, skip intro and credits (with a server plugin), thumbnails while
  seeking (trickplay), "Next episode", preferred audio and subtitle languages.
- Other Jellyfin apps can control it, like a Chromecast ("Play on").
- Remote, keyboard, mouse or game controller; all keys can be changed.
- Other programs, such as YouTube in a browser, can be started from the start page.
- Wake-on-LAN for the server and the TV; dims a paused picture against burn-in; switches the TV's signal off
  when it quits.

## Status and hardware

- Used daily on Debian 13 with an Intel UHD Graphics 630 (VA-API), a GREVA remote control with keyboard and
  mouse, and Jellyfin 10.11. Other remotes that act as a keyboard should work as well (see
  [Keys](docs/usage.md#keys)).
- Not tested: AMD and Nvidia graphics, Raspberry Pi and other ARM boards, other distributions, more than one
  screen. Reports are welcome.
- Tested with Jellyfin 10.11; older versions may work but were not tried. Skipping intros and credits needs
  a plugin such as Intro Skipper.
- The interface is in English only. Translations are not needed for my own use, but well-made contributions
  are welcome.
- Building needs Zig 0.16 and a patched libmpv, which `build-mpv.sh` builds from source (it takes a while):
  Clayfin uses a part of mpv that is not merged yet. Details in [docs/setup.md](docs/setup.md).

## Why Clayfin exists
This project started after trying to run a simple Jellyfin player on my media PC that barely plays 4K Dolby Vision Profile 5 videos when no extra UI program is running. All the options I found had poor performance, ugly user interfaces or didn't work well together with the docker containers running on the same machine. I didn't have enough time or motivation to write all this by hand so I decided to try to let AI do all of the hard work and just check for my specific specs and needs. I just wanted something that works, not another side-project. Clayfin is not meant to be the next killer-app that makes me rich, just a barebones solution for my needs. But maybe it helps someone else as well.

## Quick start

On Debian 13 on x86_64, a [release](https://github.com/Wuschli/clayfin/releases) has a built archive: see
[Installing a release](docs/setup.md#installing-a-release). To build it yourself (the full steps, with the
packages, are in [docs/setup.md](docs/setup.md)):

    git clone --recursive https://github.com/Wuschli/clayfin.git && cd clayfin
    ./build-sdl.sh && ./build-mpv.sh
    zig build -Doptimize=ReleaseSafe
    cp config.example.yml config.yml      # then set server: to your Jellyfin
    ./run.sh                              # try it in a window

Turn on Quick Connect in the server's dashboard, then sign in with the code Clayfin shows. On the TV box,
`sudo deploy/install.sh` installs it as a service; read [what it changes](docs/setup.md) first.

## Documentation

- [Setup](docs/setup.md): building, installing on the TV, updating, uninstalling.
- [Configuration](docs/config.md): `config.yml` (all settings, also in `config.example.yml`) and `mpv.conf`.
- [User guide](docs/usage.md): profiles, playback, search, control from other devices, apps, keys and
  remotes, surround sound.
- [Troubleshooting](docs/troubleshooting.md): logs, black screen, sound, remotes, sign-in.
- [Roadmap](docs/roadmap.md): open plans and what is done; [Xbox](docs/xbox.md): an evaluation.
- [Changelog](CHANGELOG.md), [Contributing](CONTRIBUTING.md), [reporting a security problem](SECURITY.md).

## Security

- Logins are kept in `~/.local/state/clayfin/profiles` of the user Clayfin runs as, readable only by that
  user. A fixed `username`/`password` in `config.yml` is plain text: keep the file private (`install.sh`
  installs it with mode 640).
- With an `http://` server address, logins and everything else go unencrypted through the network. Use
  `https://` if the network is not trusted.
- Other Jellyfin devices can control Clayfin and start videos on it: those signed in as the same user, and
  users allowed to control other users' devices.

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

The screenshots show open movies of the Blender Foundation and Blender Studio, under Creative Commons
Attribution licenses: [Big Buck Bunny](https://peach.blender.org) (2008), [Sintel](https://durian.blender.org)
(2010), [Tears of Steel](https://mango.blender.org) (2012) and the first two episodes of
[Caminandes](https://studio.blender.org/films/) by Pablo Vazquez (Llama Drama and Gran Dillama, 2013),
CC BY 3.0; its third episode, Llamigos (2016), CC BY 4.0; and [Elephants Dream](https://orange.blender.org)
(2006), CC BY 2.5. The posters and profile pictures are frames from these films.
