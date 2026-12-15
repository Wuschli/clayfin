# Contributing

Clayfin is a personal project: it is built for one TV box and used there every day. Issues and pull
requests are welcome, but there is no promise that a request is taken up or a pull request merged.

## What fits

Clayfin is a client for watching on a TV with a remote. It does not try to do everything Jellyfin can:
no music player, no live TV, no administration, no editing of metadata. Bug reports, support for more
hardware, remotes and distributions, and features that help on the couch fit best. For anything larger,
open an issue first, so we can agree on it before you put work into it.

Almost all of Clayfin was written by an AI (see the README). Contributions written with the help of AI are
fine; you are responsible for them as for your own code, and they must be tested.

## Building and testing

- Build as described in [docs/setup.md](docs/setup.md) (Zig 0.16, `build-sdl.sh`, `build-mpv.sh`).
- `zig build test` runs the unit tests. A new file with tests goes into the test block at the end of
  `src/main.zig`.
- `zig fmt src build.zig` before a commit; CI checks it.
- Test against a Jellyfin of your own for testing, not against the one you use: it keeps your watch
  history and devices clean. A throwaway server in a container:

      podman run -d --name clayfin-test -p 127.0.0.1:18200:8096 \
        -v $PWD/jf/config:/config:Z -v $PWD/jf/cache:/cache:Z -v $PWD/jf/media:/media:ro,Z \
        docker.io/jellyfin/jellyfin:10.11.11

  (or `docker run` with the same arguments, without `:Z`). Put a few short videos into `jf/media`, set it up
  at <http://localhost:18200>, and give Clayfin a `config.yml` with `server: http://localhost:18200`.
- `./run.sh` runs it in a window; `./run.sh --drm` from a text console without a desktop.

## Changes

- One topic per pull request, with a short description of what it changes and how you tested it, and on
  which hardware.
- User-visible changes (features, fixes, changed settings, keys or installation) get an entry in
  `CHANGELOG.md` under "Unreleased". Settings in `config.yml`, `keys.yml`, `mpv.conf` or `apps.yml` that
  are removed or change meaning break existing installations; say so in the entry.
- Documentation in `docs/` is updated with the change it describes.
- New source files start with `// SPDX-License-Identifier: GPL-3.0-or-later` (or `#` for scripts).
- Comments explain why, not what.

## License

Clayfin is under the GPL-3.0-or-later. By contributing, you agree that your contribution is under the same
license.

Security problems: please do not open an issue, see [SECURITY.md](SECURITY.md).
