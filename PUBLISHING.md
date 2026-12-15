# Publishing Clayfin

What has to happen before this repository can go public on GitHub, and what is worth doing after.
State of 2026-12-15 (commit bc4d837). Remove this file once it is done.

## Is it worth it?

Yes, with modest expectations.

- Jellyfin is popular, and the TV side on Linux is its weak spot. The usual choices are Jellyfin Media Player
  (or jellyfin-desktop), which wraps the web interface, Kodi with a Jellyfin add-on, or the web interface in a
  kiosk browser. A small, native client that runs straight on DRM without a desktop, plays through
  mpv's gpu-next with HDR tone mapping, signs in with Quick Connect, has profiles and can be controlled by
  other Jellyfin devices fills a real gap for people who build their own TV box (HTPC).
- That audience is small and technical. As long as a build needs a patched libmpv, SDL from source and a
  certain Zig version, only enthusiasts will try it. That is fine for a first release, but it should be said.
- A public project brings issues and requests. A note in the README ("personal project, works on my
  hardware, issues welcome, no promises") keeps the effort under control.

## Decided

- **Name: Clayfin.** It comes from the Clay UI library, and it also fits a client that can be shaped:
  apps on the start page, keys, profiles. An AI finance product of the same name exists; it is in another
  field, so the name stays (searches find it as "clayfin jellyfin"). Considered and dropped: Jellyclay
  ("Jelly-" at the front reads like an official Jellyfin product), Tellyfin (taken by another TV client),
  Couchfin, Kilnfin.
- **License: GPL-3.0-or-later.** Nobody can take the code into a closed, proprietary product; changed
  versions that are passed on stay open. (Selling it remains allowed, as with any GPL software, but only
  with the source.) It also matches libmpv, which is built with its GPL features, so every binary is GPL
  anyway. As Clayfin was written almost entirely by AI, keeping it open for everyone is only fair.
- **AI-generated, said openly.** The README says prominently, at the top, that the code was written almost
  entirely by AI (Claude, through Claude Code), with the owner deciding, testing and directing.

## Must do before going public

### License and attribution

- [x] Add `LICENSE` with the text of the GPL-3.0, and in the README "GPL-3.0-or-later".
- [x] Optional: an SPDX line (`// SPDX-License-Identifier: GPL-3.0-or-later`) at the top of each file in
  `src/` and `deploy/`.
- [x] The note on AI generation near the top of the README (right below the first sentence, not in a
  footnote): written by Claude through Claude Code, directed, tested and used daily by the owner. The
  `Co-Authored-By: Claude` lines in the commits already show it in the history.
- [x] Be aware: in some countries (for example the USA) purely AI-generated work may not be protected by
  copyright, so the GPL may be harder to enforce than for code written by people. It does not change the
  decision, but the README should not promise more than that.
- [x] Third-party parts in `vendor/` are covered: Clay (zlib, in the header), Lucide (ISC,
  `vendor/lucide/LICENSE`). Name them in the README under "Credits", together with mpv, libplacebo, SDL,
  FreeType and libjpeg; Clay also as the origin of the name.
- [x] "Jellyfin" may be named ("a client for Jellyfin"), the Jellyfin logo should not be used.
  "Clayfin" is not taken on GitHub in any notable way (checked 2026-12-15).

### Personal information in the files

Nothing secret was found: `config.yml` was never committed (it is in `.gitignore`), and no password, token
or API key is in the history. What is in it is personal, not secret:

| Where | What |
|---|---|
| `CLAUDE.md` | placeholders only (`media-pc`, user `tv`); the server IP was removed |
| `CHECKS.md` | test state on the TV box |
| `TODO.md` | own hardware, names, dates, plans |
| `XBOX.md` | own hardware and plans for an Xbox port |
| `build_and_deploy.sh` | own paths (`~/.local/zig/...`, `~/clayfin`) |
| `README.md`, `apps.yml`, `src/apps.zig`, `src/config.zig` | `john-doe` and `anna` as example user names |
| every commit | the author's private e-mail address |

- [x] `CLAUDE.md`: keep out of the public repo, or keep only the general part (testing with a throwaway
  Jellyfin, the shim). Done: it stays public. `media-pc` and `192.168.1.10` were placeholders all along; the
  IP is gone from it, the git host is not named, `media-pc` may stay.
- [x] `CHECKS.md`, `TODO.md`, `XBOX.md`: remove, or turn the open points into GitHub issues. Public plans can
  stay in a short "Roadmap" section of the README.
  Done: `CHECKS.md` stays with the owner, untracked (`.gitignore`); `TODO.md` and `XBOX.md` became
  `docs/roadmap.md` and `docs/xbox.md`, linked from the README.
- [x] `build_and_deploy.sh`: remove; `docs/setup.md` describes the same steps. Stays with the owner,
  untracked (`.gitignore`).
- [x] Example names: `alice, bob` or similar instead of `john-doe, anna` (also in the tests).

### Commit history

The history is small (100 commits since 2026-12-12) and clean, but the old files above stay readable in it
even after they are removed. Options:

1. **Keep the history as is.** Only acceptable if the personal notes may be public. Simplest.
2. **Rewrite it** with `git filter-repo`: drop `CLAUDE.md`, `CHECKS.md`, `TODO.md`, `XBOX.md` and
   `build_and_deploy.sh` from all commits, replace the example names, and optionally the author e-mail with
   GitHub's noreply address (`--mailmap`). Keeps the story of the project. Recommended.
3. **Start fresh** with one "Initial public release" commit. Cleanest, but the history is gone.

Done: rewritten in place with `git filter-repo` (author e-mail; example names, `media-pc` and the placeholder
IP were already replaced). `CHECKS.md`, `TODO.md`, `XBOX.md` and `build_and_deploy.sh` stay in the history:
all their versions were checked on 2026-12-15 and hold no e-mail address, real IP or MAC, password, token,
personal path or device serial; only placeholders and the hardware the README names anyway.

With 2 or 3: push into a new GitHub repository, not over the existing one on the own git host; media-pc's checkout
then needs a fresh clone (or `git fetch && git reset --hard origin/main`), since the commits change.
If the e-mail is to stay private, also set `user.email` to the noreply address for future commits.

### The build must work for others

- [x] **The patched libmpv is the biggest hurdle.** `build-mpv.sh` builds the commit in the `mpv` submodule,
  which comes from the unmerged PR #18607 (gpu-next in the render API) and is not on any branch of
  mpv-player/mpv. Test whether a fresh clone gets it at all (`git clone --recursive` in an empty directory).
  If not: point the submodule at a fork that holds the branch, or fetch `refs/pull/18607/head` in
  `build-mpv.sh`. Follow the PR; once it is merged, the system's libmpv may be enough.
  Done: a fresh `git clone --recursive` gets it; GitHub serves the commit, which is the PR's head
  (`refs/pull/18607/head`). Risk left: if the PR is force-pushed, the old commit may one day no longer be
  served; then a fork holding the branch is the fix.
- [x] Say clearly what Clayfin needs from mpv and what happens without it (does it build against a normal
  libmpv at all?).
  Done: it needs `MPV_RENDER_API_TYPE_OPENGL_NEXT` and does not build without it; said in `docs/setup.md`.
- [x] Zig 0.16.0 exactly: Zig changes from version to version. Name it prominently, ideally with
  `minimum_zig_version` in a `build.zig.zon`.
  Done: `build.zig.zon` has it, but Zig does not enforce it for the project itself, so `build.zig` also
  stops with a clear message on anything but 0.16.x.
- [x] `zig build test`: add a test step, so others (and CI) can run the unit tests.
- [x] CI: a GitHub Actions workflow that builds on Debian 13 (with `build-sdl.sh` and `build-mpv.sh`, cached)
  and runs the tests. Catches a broken build before users do.
  Done: `.github/workflows/ci.yml` (also `zig fmt --check`; on a tag `v*` it packs the release archive as an
  artifact and checks the tag against `build.zig.zon`). Not run on GitHub yet: check the first run after
  the push.
- [x] The program is called `tv`. Rename it to `clayfin` (binary, `/opt/clayfin/bin/tv`, service file,
  `session.sh`'s `CLAYFIN=`); `tv` collides easily.

### The installation assumes this one machine

- [x] `clayfin.service` calls `/usr/local/bin/tv-hdmi-power.sh`, and `deploy/screen-off.sh` executes it,
  but the script is not in the repository. Ship it (or a generic version) in `deploy/`, or make the call
  optional and explain it.
  Done: a generic `deploy/hdmi-power.sh` (finds the output and driver itself, needs `modetest`, does nothing
  without it, settings in `/etc/clayfin/hdmi-power.conf`), documented in `docs/setup.md`.
- [x] `Conflicts=tv-kiosk.service` refers to an own, older service: remove.
- [x] The user `tv` is expected but never created. `install.sh` (or the README) needs `useradd` and the
  groups (`video`, `render`, `input`, `audio`), or the user name becomes a setting.
- [x] `/dev/tty7` and `chvt 7` are fixed: explain, or make configurable.
- [x] No uninstall: an `uninstall.sh` (or a list in the README) of what `install.sh` creates
  (`/opt/clayfin`, `/etc/clayfin`, the services, the logind drop-in, the udev rule,
  `/etc/modules-load.d/clayfin.conf`).
- [x] `install.sh` changes logind, udev and kernel modules: list that in the README before the command,
  so nobody is surprised.
- [x] `apps.yml` ships YouTube with `google-chrome` and `cage` as default. Neither is a dependency: mark it
  as an example, or ship it commented out. (The TV user agent for YouTube's TV interface is common practice,
  but it is a workaround, not an official way.)
- [x] Also found and done: `power-key.sh` listened only to the owner's remote and needed `evtest` without
  saying so; it now watches every keyboard device (or `DEVICES` in `/etc/clayfin/power-key.conf`), and
  `docs/setup.md` names `evtest` and logind's `HandlePowerKey=ignore`. `install.sh` asks for the user (new
  or existing, its name), `uninstall.sh` whether to delete it and the settings.

## What normal users need

- [x] **A README that starts for them.** Today it is a reference for someone who knows the project. Order:
  1. One sentence what it is, two or three screenshots (start page, player with controls, "Who is
     watching?").
  2. Features in a short list.
  3. What hardware it is known to work on (Intel UHD 630 with VA-API) and what is untested (AMD, Nvidia,
     Raspberry Pi, ARM). Nvidia and the Pi are likely to be asked about first.
  4. Quick start: install, the one line of `config.yml`, Quick Connect.
  5. Then the reference that is there now (keys, profiles, apps, surround sound, ...).
  6. Troubleshooting: black screen, no sound, wrong audio device, remote not working, where the logs are
     (`journalctl _UID=<uid of tv>`), how to start it by hand for testing.
  Done: screenshots (start page, player, "Who is watching?") in `docs/screenshots`, made with the Blender
  open movies on the test server; features, status and hardware, quick start, documentation links,
  security; troubleshooting in `docs/troubleshooting.md`.
- [x] **Example config files**: `config.example.yml` with every setting commented, next to `keys.yml` and
  `mpv.conf`, which are already examples.
  Done: `config.example.yml`; setup step 4 copies it.
- [x] **Trying it on the desktop** without a TV: `run.sh` exists, but needs the patched libmpv. A short
  "try it in a window" section lowers the bar a lot.
  Done: the README's quick start ends with `./run.sh`. The patched libmpv is still needed; only a prebuilt
  release (below) would remove that.
- [x] **Releases**: version numbers (tags, `--version`), a `CHANGELOG.md`, and on GitHub Releases ideally a
  prebuilt tarball for Debian 13 / x86_64 with the libraries from `mpv-next/lib` (what `install.sh` already
  copies). That saves users the hour of building mpv. Later perhaps a `.deb`.
  Done: version in `build.zig.zon` (also sent to Jellyfin), `--version`, `CHANGELOG.md`, `release.sh` packs
  a built tree laid out like the project, so `deploy/install.sh` works from it; tested in a clean Debian 13
  with only the runtime packages of `docs/setup.md` ("Installing a release").
- [x] **Updates**: how to update (what `install.sh` keeps in `/etc/clayfin`, and that new keys in
  `keys.yml` must be added by hand). The release notes should name such keys.
- [x] **Supported Jellyfin versions**: tested with 10.11; say so.
- [x] **Security notes**: where logins are kept (`~/.local/state/clayfin/profiles`, readable only by the
  user), that `http://` sends them unencrypted in the LAN, that other Jellyfin devices can control the TV.
- [x] **Remotes**: which remotes and key codes are known to work (the README's `keys.yml` part), and how to
  find the codes of an unknown one (`evtest`).
  Done: the README names the GREVA remote with keyboard and mouse; finding the codes is in
  `docs/troubleshooting.md`.
- [x] **Languages**: the interface is English only; say so, and whether translations are welcome.
  Done: English only, not needed by the owner, well-made contributions welcome.

## GitHub itself

- [x] Description and topics (`jellyfin`, `jellyfin-client`, `htpc`, `mpv`, `zig`, `kiosk`, `linux`).
- [x] Issue templates: bug report (hardware, distribution, Jellyfin version, log) and feature request.
  Done: issue forms in `.github/ISSUE_TEMPLATE`, with links to private security reports and troubleshooting.
- [x] `CONTRIBUTING.md`, short: how to build, how to test (the throwaway Jellyfin from `CLAUDE.md`, made
  general), code style, that the scope is a TV client and not everything Jellyfin can do.
- [x] `SECURITY.md`: where to report a security problem privately.
  Done: through GitHub's private vulnerability reporting, which has to be turned on in the repository's
  settings (Security → Private vulnerability reporting).
- [x] Decide which repository is the main one: GitHub only, or the own git host as the main one with GitHub as a
  mirror (issues and pull requests then arrive on GitHub anyway).
  Done: GitHub (`origin`, github.com/Wuschli/clayfin); the own git host stays as the remote `selfhosted`.
- [ ] Optional: announce it once it is ready (r/jellyfin, r/htpc, Jellyfin forum, its list of third-party
  clients).

## Order

1. Decide what happens to the history (name and license are decided). Done: rewritten, see above.
2. Remove and change the personal files, rename `tv`, fix the installation (user, HDMI script, uninstall).
3. Test a fresh clone and a build on a clean Debian 13 (VM or container), following only the README.
   Done for the build (container, 2026-12-15): `docs/setup.md` steps 1 to 3 work after adding the X11
   packages SDL needs, which were missing from the list. Not tested there: running it (no GPU in the
   container) and `install.sh`.
4. README for users, example config, screenshots.
5. Rewrite the history if chosen, push to a new GitHub repository, tag 0.1.0, release with a tarball.
   Done 2026-12-15: https://github.com/Wuschli/clayfin/releases/tag/v0.1.0 (archive built by CI).
6. CI, issue templates and the rest afterwards.
