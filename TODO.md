# Next steps

- [x] Buttons to skip the intro and the outro
- [x] Option to start the next episode while the outro is running
- [x] Interface to start other apps, e.g. YouTube in Chrome inside cage
- [x] System volume: apps do not use Clayfin's volume (it only sets mpv's), so Clayfin has to control
      the volume of the system (PipeWire) instead. Then the volume keys work the same in Clayfin and in
      apps, and an app starts with the volume last set.
- [x] Volume overlay in apps: the volume keys work in apps (`deploy/session.sh`), but nothing shows the
      new volume. An indicator like Clayfin's, on top of the app. cage has no layer shell (also not 0.3.1),
      so `tv --volume-overlay` shows it as an X11 override-redirect window on cage's Xwayland.
- [x] Remap keys per app: YouTube does not react to the remote's OK button (`KEY_SELECT`; Chrome drops
      keys it has no DOM code for, also when XKB gives them another keysym). `keys: KEY_SELECT=KEY_ENTER`
      in `apps.yml`; `tv --key-proxy` passes the keys on through uinput with other codes, and replaces
      `deploy/xkb` (Back → Escape is a default of it now).
- [x] Mouse per app: an option in `apps.yml` that overrides Clayfin's mouse setting (`--tv` turns the
      mouse off) for this app, e.g. mouse and cursor on in a browser app although Clayfin runs with `--tv`,
      or off in an app although Clayfin uses the mouse.
- [x] Default audio and subtitle tracks by language, in order of preference (see below).

Intro and outro come from `/MediaSegments/{itemId}` (Jellyfin 10.10+), created by a plugin on the server (Intro Skipper).

## Default audio and subtitle tracks

A list of languages in `config.yml`, the first one available wins:

    audio: [de, en]                 # German if there is one, else English; any length
    subtitles: [none]               # no subtitles by default
    subtitles_for:                  # overrides by audio language
      ja: [en]                      # Japanese audio: English subtitles
      zh: [de, en]

- Audio: the first language of the list that the video has. If none of them is there, a menu with the
  available audio tracks opens when playback starts (language, title, codec, channels), and the choice
  becomes the track.
- Subtitles: the same with their own list. `none` means no subtitles; it can also stand at the end of a
  list (`[de, none]`: German subtitles if there are any, else none). If no entry fits, the same menu with
  the subtitle tracks plus "None".
- `subtitles_for` picks the subtitle list by the language of the chosen audio track and replaces
  `subtitles` for it, e.g. English subtitles for Japanese audio but none for German or English audio.
- Language names: Jellyfin and the files use ISO 639-2 (`ger`/`deu`, `eng`, `jpn`); the config takes
  the short codes (`de`, `en`, `ja`) and maps both forms. Tracks without a language count as unknown.
- Of several tracks in a language: the default one; for subtitles a complete one before a forced one.
- An answer in the menu is tried after the config's list for the next episodes of the same show, as long
  as Clayfin runs. A track changed by hand during playback is not remembered.
- Open: forced subtitles (signs, foreign parts) may need their own rule, e.g. always shown when they match
  the audio language.

## Starting other apps

Goal: from the start page, open apps such as YouTube that run fullscreen in their own Wayland kiosk
compositor (cage), and come back to Clayfin with the remote afterwards.

### What the user sees

- A row "Apps" on the start page, below My Media, with one card per app (name, optional image).
- Select starts the app. Clayfin disappears, the app shows up after a few seconds.
- A key on the remote ("Home", configurable) leaves the app and brings Clayfin back to its start page.
- The power key still turns everything off, also while an app runs.

### Configuration

A file `/etc/clayfin/apps.yml` (`--apps FILE`, default `apps.yml`); no file means no row:

    youtube:
      name: YouTube
      image: /etc/clayfin/youtube.png     # optional
      command: [cage, --, google-chrome-stable, --kiosk, --no-first-run, https://www.youtube.com/tv]

The command runs as user `tv`, with the environment of the service (`XDG_RUNTIME_DIR`, PipeWire).

### Handing over the screen

Clayfin uses DRM directly, and so does cage, so only one of them may run at a time. Instead of
switching back and forth while both run, Clayfin quits and a small launcher runs the app:

- `deploy/session.sh` becomes the service's `ExecStart`. It runs Clayfin in a loop.
- Choosing an app writes its id to `$XDG_RUNTIME_DIR/clayfin-app` and quits Clayfin with a special exit
  code (e.g. 10). The launcher then runs the app's command, waits for it, and starts Clayfin again.
- Any other exit code ends the loop as now, so quitting and the power key work unchanged, and the service
  does not stop between Clayfin and the app (the screen stays on, no `screen-off.sh`).
- Same user, same session and TTY as now: no polkit rules, no extra services.

### Leaving the app

The app gets all keys, so the way back has to be outside of it:

- While the app runs, the launcher also runs a small key watcher (like `deploy/power-key.sh`, reading the
  remote's evdev device). On the "Home" key it ends the app (SIGTERM to cage, SIGKILL after a few seconds).
- The key is set in `apps.yml` (`exit_key: KEY_HOMEPAGE`), with the same names as in `keys.yml`.
- When the app ends by itself or crashes, Clayfin comes back as well.

### To find out first

- Which key on the remote is free and suitable for "Home" (`evtest`).
- Whether youtube.com/tv works in Chrome without a TV user agent, or which flag it needs, and whether the
  remote's arrows and Enter control it.
- Whether the existing `tv-kiosk.service` (cage + Chrome with Jellyfin web) should become such an app.
- How long Clayfin takes to come back, and whether it should return to the page it left instead of the
  start page.

### Testing

Locally with cage nested in a window (cage runs as a Wayland client) and a harmless command such as
`foot`, against the throwaway Jellyfin. Only the final check happens on media-pc, done by the user.
