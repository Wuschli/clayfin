# Changelog

Clayfin follows [Semantic Versioning](https://semver.org): a PATCH release only fixes, a MINOR release adds
features and keeps setups working, a MAJOR release can need changes to an installation. Before 1.0.0, such
changes raise MINOR instead and are marked **Breaking** here.

Each release names the settings it adds to `keys.yml`, `mpv.conf` and `apps.yml`: an update keeps the files
in `/etc/clayfin`, so new keys have to be added there by hand (see [Update](docs/setup.md#update)).

## Unreleased

- The clock at the top right of the start page, the library pages, the search, the profiles and Quick
  Connect.
- The left stick of a controller moves the selection like the D-pad, and repeats while it is held.
- Holding the share button of an Xbox Series controller ends an app and returns to Clayfin; other buttons can
  be set (`hold BTN_MODE` is the Xbox button). With an `apps` section in `/etc/clayfin/keys.yml`, add
  `hold KEY_RECORD` to its `close`.
- A menu to quit Clayfin or switch the profile: with the profile's picture on the start page (instead of "Who is
  watching?" directly), or with the Xbox button of a controller, also during a video. The key is the new action
  `quit_menu` in `keys.yml`; an existing `/etc/clayfin/keys.yml` needs `quit_menu: [guide]` in place of
  `quit: [start]` under `gamepad`.
- `back_opens_menu: on` in `config.yml`: back opens that menu on the start page as well.
- A page to pair, connect and remove Bluetooth controllers, in the same menu.
- `deploy/install.sh` restarts `clayfin-power.service` if it runs, so that it uses its new script.
- `controller: keys` for an app in `apps.yml` makes a controller a keyboard there: YouTube can be used with it.
  Add it to the app in `/etc/clayfin/apps.yml`.
- `clayfin-power.service` also starts Clayfin when a controller is switched on, or when its Xbox button is
  tapped. When Clayfin stops, Bluetooth controllers are switched off. `CONTROLLER=off` in
  `/etc/clayfin/power-key.conf` turns both off.
- Fixed: Flatpak programs took 5 seconds to end, as they were not told to.
- Fixed: Flatpak programs in `apps.yml` did not start ("bwrap: Unexpected capabilities but not setuid").

## 0.1.0 (2026-12-15)

The first public release.

- Runs on DRM/KMS without a desktop as a systemd service, or in a window; plays through libmpv's gpu-next
  renderer (mpv pull request #18607) with VA-API hardware decoding and HDR tone mapping.
- Signs in with Quick Connect (code or QR code); several profiles with "Who is watching?".
- Start page with Continue Watching, Next Up, Recently Added and the libraries; library pages; search.
- Playback: resume, chapters, skipping intros and credits (with a server plugin), trickplay thumbnails while
  seeking, "Next episode", preferred audio and subtitle languages, forced subtitles, the refresh rate
  matched to the video.
- Can be controlled from other Jellyfin apps ("Play on").
- Remote, keyboard, mouse and game controller; keys in `keys.yml`.
- Other programs, such as YouTube in a browser, started from the start page (`apps.yml`).
- Wake-on-LAN for the server and the TV; dims against burn-in; switches the TV's signal off when it stops.
- `deploy/install.sh` and `deploy/uninstall.sh` for Debian 13.
