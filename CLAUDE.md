# Testing

Test against a throwaway Jellyfin on this machine, never against the user's server or on media-pc.
The test instance and the harness live in `~/.local/share/clayfin-test` (kept between sessions, see below);
everything else of a session lives in its scratchpad. Nothing of it goes into the repo.

## Throwaway Jellyfin

One test instance is kept and reused, not thrown away after each test. Same version as the user's server.
Created once, in `~/.local/share/clayfin-test`:

    podman run -d --name clayfin-test -p 127.0.0.1:18200:8096 \
      -v $PWD/jf/config:/config:Z -v $PWD/jf/cache:/cache:Z -v $PWD/jf/media:/media:ro,Z \
      docker.io/jellyfin/jellyfin:10.11.11

- Before a test: `podman start clayfin-test` if it is stopped; create it only if it does not exist.
  Afterwards leave container, image and data in place; `podman stop clayfin-test` is enough.
- New test videos are added to `jf/media` with a `/Library/Refresh`; existing ones are reused. A test
  that needs a certain state (played, positions) sets it itself and does not rely on earlier tests.
- The harness (`shim.c`/`shim.so`, `jf.py`, `run.sh`, the media scripts) lives in the same directory.
- Size: check `du -sh ~/.local/share/clayfin-test` after adding media or trickplay images. Above 2 GB,
  tell the user and let them decide what to delete; do not delete it on your own.
- Only when the user asks: `podman rm -f clayfin-test`, `podman rmi docker.io/jellyfin/jellyfin:10.11.11`
  and the directory.

- `jf/media` holds short test videos made with ffmpeg: `shows/Alpha Show/Season 01/Alpha Show S01E01.mkv`
  and so on (also a season 00 with a special), and `movies/<Name> (<Year>)/<Name> (<Year>).mkv`, some with
  an external `.srt`. Names with umlauts and `&`, `%` are useful for the search.
- A small Python script does the setup through the API: `/Startup/Configuration`, `/Startup/User`
  (user `t`, password `test`), `/Startup/Complete`, then two libraries via `/Library/VirtualFolders`
  (`tvshows`, `movies`) and `/Library/Refresh`. It also sets played state and positions for a test
  (`/UserItems/{id}/UserData`) and prints them afterwards to check what Clayfin changed.
- Clayfin gets its own config with `server: http://localhost:18200` and that user.

For cases a real server cannot produce easily (lost server, many libraries, long rows) a tiny Python
mock server on 127.0.0.1 answers the few endpoints Clayfin uses.

## Running Clayfin without a screen

    env HOME=<scratch home> SDL_VIDEO_DRIVER=offscreen SHOTS=<dir> SCRIPT="<steps>" LD_PRELOAD=<shim.so> \
      LD_LIBRARY_PATH=$PWD/mpv-next/lib timeout 60 zig-out/bin/clayfin --config <test config> --keys keys.yml --mpv-config <empty file>

- `HOME` points into the scratchpad, so the user's `~/.local/state/clayfin` stays untouched.
- The shim is a small C library (`gcc -shared -fPIC ... -lSDL3 -lGLESv2`) that wraps `SDL_GL_SwapWindow`.
  It saves every frame as a PPM in `$SHOTS` and, from a thread, pushes SDL events from `$SCRIPT`:
  key names (`Down`, `Return`), held keys, raw system codes, text input, mouse moves, clicks, drags,
  wheel steps and pauses.
- ffmpeg turns the frames into one contact sheet, which is then looked at.
- Unit tests: `zig build test` (the files listed in the test block at the end of `src/main.zig`; a new
  file with tests goes there).

# Push and deploy

Clayfin runs on the TV box `media-pc` (Debian 13) as the systemd service `clayfin`, as user `tv`.

## Push

Work happens on `main`. Commit and push only after the user agreed:

    git push origin HEAD:main

`origin` is the public repository on GitHub (`git@github.com:Wuschli/clayfin.git`); the user's own git host is the
remote `selfhosted`, pushed to only when the user asks.

If the git remote answers slowly, wait instead of starting a second push, and check whether the push already arrived (`git fetch`, then compare `origin/main` with `HEAD`).

## Workflow

- `main` is always installable. Small changes go straight to `main`; larger work and contributions of
  others come through short feature branches and pull requests. No git-flow, no `develop` branch.
- A branch `release/X.Y` is made only when an older version needs a fix while `main` has moved on; the fix
  is tagged there as a PATCH release and also brought to `main`.
- Every relevant change (anything a user notices: features, fixes, changed settings or keys, changed
  installation) is added to `CHANGELOG.md` under "Unreleased" in the same commit. Pure refactoring, tests
  and internal docs need no entry.
- The changelog is fixed only with a release: "Unreleased" becomes "X.Y.Z (date)", and a new empty
  "Unreleased" starts above it.
- Every release is tagged `vX.Y.Z` (with `v`) on the commit that sets the version in `build.zig.zon` and
  the changelog; tags are never moved or reused.

## Releases

Versions follow [Semantic Versioning 2.0.0](https://semver.org) strictly, from v0.1.0 on. MAJOR.MINOR.PATCH:

- PATCH: fixes only, nothing a user has to change.
- MINOR: new features that keep working setups working.
- MAJOR: anything that breaks an existing installation: a setting, key, option or file in `/etc/clayfin`
  that is removed, renamed or changes meaning; a command line option removed; `install.sh` that needs
  manual steps on an update; dropping a supported Jellyfin version or distribution.
- While the version is 0.y.z, semver allows anything to change; here a breaking change still raises MINOR
  (0.1.x to 0.2.0) and is marked as breaking in `CHANGELOG.md`, and PATCH stays fixes only.
- When unsure which part to raise, ask.

Version in `build.zig.zon`, notes in `CHANGELOG.md` (with new keys for `keys.yml`, `mpv.conf`, `apps.yml`).
A release, once the user agreed: commit the version and the changelog, tag `vX.Y.Z`, push `main` and the
tag. CI (`.github/workflows/ci.yml`) builds on Debian 13 and packs the archive with `./release.sh` as an
artifact (if the tag's run does not start, `gh workflow run CI --ref vX.Y.Z`). Download it
(`gh run download`), test it in a fresh `debian:trixie` container with only the runtime packages of
`docs/setup.md`, then `gh release create vX.Y.Z --verify-tag` with notes from the changelog, the source of
the included mpv, libplacebo and SDL, and the archive's SHA-256.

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
