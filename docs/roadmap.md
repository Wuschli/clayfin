# Roadmap

What is planned for Clayfin, what is done, and the notes behind it. This is the one list of plans; open
points are added and ticked off here.

Every point has to be tested on a TV. What is built but not yet confirmed there is tracked in a `CHECKS.md`
in the project directory, which is kept locally only and is not part of the repository (`.gitignore`).

## Open

- [ ] HDMI-CEC: switch the TV on and off with Clayfin, and its input to the box. On hold until there is
      hardware for it (see [HDMI-CEC](#hdmi-cec)).

To evaluate:

- Clayfin on Windows and Mac. The Xbox is evaluated in [xbox.md](xbox.md).
- Settings of a user on the server (Jellyfin's DisplayPreferences), e.g. shows hidden from Next Up or a
  hidden app, so they follow the user to another box. Not the apps themselves: a command from the server
  could run anything on the box as `tv` (see [Profiles](#profiles)).

## Done

- [x] Buttons to skip the intro and the outro
- [x] Option to start the next episode while the outro is running
- [x] Interface to start other apps, e.g. YouTube in Chrome inside cage
- [x] System volume: apps do not use Clayfin's volume (it only sets mpv's), so Clayfin has to control
      the volume of the system (PipeWire) instead. Then the volume keys work the same in Clayfin and in
      apps, and an app starts with the volume last set.
- [x] Volume overlay in apps: the volume keys work in apps (`deploy/session.sh`), but nothing shows the
      new volume. An indicator like Clayfin's, on top of the app. cage has no layer shell (also not 0.3.1),
      so `clayfin --volume-overlay` shows it as an X11 override-redirect window on cage's Xwayland.
- [x] Remap keys per app: YouTube does not react to the remote's OK button (`KEY_SELECT`; Chrome drops
      keys it has no DOM code for, also when XKB gives them another keysym). `keys: KEY_SELECT=KEY_ENTER`
      in `apps.yml`; `clayfin --key-proxy` passes the keys on through uinput with other codes, and replaces
      `deploy/xkb` (Back → Escape is a default of it now).
- [x] Mouse per app: an option in `apps.yml` that overrides Clayfin's mouse setting (`--tv` turns the
      mouse off) for this app, e.g. mouse and cursor on in a browser app although Clayfin runs with `--tv`,
      or off in an app although Clayfin uses the mouse.
- [x] Default audio and subtitle tracks by language, in order of preference (see below).
- [x] Quick Connect: without a login in `config.yml`, Clayfin shows a Quick Connect code (see below).
- [x] Start a video with another audio track than the default, from the context menu (see below).
- [x] Preview pictures while seeking (Jellyfin's trickplay images), chapters on the progress bar (see below).
- [x] Control from the phone: Clayfin as a target of "Play on" in the Jellyfin apps (see below).
- [x] Pause screen: title, clock and when the video ends; dims the picture after a while (see below).
- [x] Clock in the main view: the time of day at the top right of the start page, the library pages, the
      search, the profiles and Quick Connect, on every page in the same place (above the search button of
      the start page). Rows scroll under it: then a shade over the whole width that
      fades out downwards darkens the top behind it (`ui.fadeOut`, a rectangle with a soft edge), and
      the digits are outlined. The arrows of the rows keep their place at the right edge. Not during a video, where the pause screen shows it.
- [x] Previous and next (buttons and remote) jump between chapters first, then to the neighbouring episode.
      The phone's NextTrack/PreviousTrack still go to the episode; its Rewind/FastForward seek by 10 s.
- [x] Buttons "Previous episode" (left edge) and "Next episode" (right edge) of the controls, when there is
      one; the chapter buttons ⏮/⏭ only show in videos with chapters. In the credits "Next episode" replaces
      the offer above the bar: it shows alone without the controls, focused, and select starts it.
- [x] Length and end time of the selected video in a small line below its cover, e.g. "1 h 52 min · ends at
      22:41", so it is known before the start; Enter still plays at once (no detail page). Also in lists and
      search, for the selected row; a started video shows "34 min left · ends at …". Shows and folders get none.
- [x] Wake-on-LAN for the server, when it does not answer (see below).
- [x] Wake-on-LAN for the TV, if it has no CEC but is on the network (see below).
- [x] README: how to pass AC3, DTS and TrueHD through to an AV receiver (`audio-spdif` in `mpv.conf`).
- [x] Display refresh rate that matches the video, e.g. 24 Hz for films (see the end).
- [x] Forced subtitles in the language of the audio, when no full subtitles are chosen (see below).
- [x] Nicer icons with Lucide (lucide.dev), instead of the shapes drawn from boxes and triangles (player
      buttons, magnifier, volume). From an icon font (Lucide built in), exchangeable in `config.yml`.

- [x] Profiles: several Jellyfin users on one Clayfin, each added once with Quick Connect, picked at the
      start or a default one started automatically (`config.yml`), switched from the start page (see below).
- [x] Apps per profile: `users:` per app in `apps.yml`, and `{user}` in the command, e.g. for a Chrome
      profile (a YouTube login) per Jellyfin user (see below).
- [x] QR code on the Quick Connect page that leads straight to Jellyfin's Quick Connect screen in the phone's
      browser (see below).

## Design notes

How the features were planned, kept as background. Intro and outro come from `/MediaSegments/{itemId}` (Jellyfin 10.10+), created by a plugin on the server (Intro Skipper).

### Default audio and subtitle tracks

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
- Forced subtitles (signs, foreign parts): shown when no full subtitles were chosen and they are in the
  language of the audio (`forced_subtitles: on`, the default). Full subtitles chosen by the lists always win.
  Not when the phone chose the tracks, nor when subtitles are switched by hand during playback.

### Quick Connect

`config.yml` then only needs `server:`. Without `username` and `password`, Clayfin logs in with Quick Connect;
there is no other way to log in (no on-screen form for name and password).

- A page instead of the start page: the code in large digits, the server and a line such as "Enter this code
  in Jellyfin: Settings → Quick Connect". Back quits as usual.
- API: `GET /QuickConnect/Enabled`, `POST /QuickConnect/Initiate` (gives `Code` and `Secret`), then
  `GET /QuickConnect/Connect?secret=…` every few seconds until `Authenticated`, then
  `POST /Users/AuthenticateWithQuickConnect` with the secret, which returns the access token.
- The token is kept in `~/.local/state/clayfin/` (only readable by the user), so the code is needed only once.
  If the server rejects it later (401, device removed in Jellyfin), the code page appears again.
- The code expires after a while on the server: then initiate a new one and show it.
- Quick Connect switched off on the server: a message that says so, and that it has to be enabled in the
  dashboard (General → Quick Connect).
- A login in `config.yml` still works as now and wins over a stored token.

### Start with another audio track

In the context menu of a video (where "Play from the beginning", "Reset progress" … are), an entry
"Audio track…" opens a submenu instead of making the menu longer:

- The submenu lists the audio tracks of the video (language, title, codec, channels, as in the player's
  audio menu), the one the preferred languages would choose marked. Back returns to the context menu.
- Choosing one starts the video (resuming as usual) with that track, without asking for the audio
  language; the subtitles are then chosen by the language of this track (`subtitles_for`).
- The tracks come from Jellyfin's `MediaStreams` of the first source, before mpv has loaded anything. mpv
  numbers the audio tracks of the file in the same order (`aid` 1, 2, …), so the position among the
  audio streams is the track.
- Videos with a single audio track do not get the entry.
- Shows that start right away (start page, search) get the entry as well: it lists the tracks of the
  episode they would start, named in the submenu's title. In the library, where select opens a show, not.
- Done this way: the menu opens at once and asks for the tracks in the background; the entry appears
  when they are there (after "Play from the beginning"), and the highlighted entry stays the same.
- Maybe the same for subtitles later, as a second entry.

### Preview pictures and chapters

Finding a place in a video is the hardest part with a remote; a picture above the bar shows where a seek lands.

- Jellyfin (10.9+) makes trickplay images when it is switched on per library: `GET /Videos/{id}/Trickplay/{width}/{index}.jpg`,
  tiles of e.g. 10×10 thumbnails at a fixed interval; sizes and interval come with the item (`Trickplay` field).
- While seeking with Left/Right (and while dragging the bar with the mouse), a thumbnail of the target above
  the bar, with the time. Seeks gather while the keys come quickly, and only the last one is sent to mpv.
- Fetched in the background like the covers; without trickplay images only the time is shown.
- Chapters: marks on the bar from Jellyfin's `Chapters` (files without chapters get none, no dummy ones in
  10.11), the chapter's name below the time, and Up/Down jump to the next or previous chapter while a seek
  gathers (0.75 s after the last key). Outside of that, Up/Down keep their meaning.

### Control from the phone

Clayfin as a session that the Jellyfin apps can control, like Jellyfin Desktop: in the phone app "Play on" →
Clayfin, then pause, seek and volume from there.

- Report the capabilities with `POST /Sessions/Capabilities/Full` (`SupportsMediaControl`, `PlayableMediaTypes`,
  the commands it supports), then listen on the websocket `/socket` (`api_key`, `deviceId`).
- Messages: `Play` (list of items, start position, also audio and subtitle stream index), `Playstate`
  (Pause, Unpause, PlayPause, Stop, Seek, NextTrack, PreviousTrack), `GeneralCommand` (SetVolume, Mute,
  SetAudioStreamIndex, SetSubtitleStreamIndex, DisplayMessage). Keep alive with `KeepAlive`.
- The reports that already go out (`/Sessions/Playing…`) show the phone what plays.
- From an app (`deploy/session.sh`), Clayfin is not running: then nobody listens, which is fine at first.
- On the TV, a short message which phone started it, so a video does not appear out of nowhere.
- Done this way (`src/remote.zig`): a websocket of its own through `std.http.Client` (also https), keep-alive
  every half of the server's timeout, reconnecting with growing pauses up to 60 s. Jellyfin's `Play` names no
  device, only the user, so the message says "Started by NAME on another device". Stream indices of the phone
  are mapped to mpv's track ids (`Play.streams`: tracks in the file per kind, then the external subtitles),
  and the reports carry them back with volume and mute; pause, seek, track and volume changes are reported
  at once. `PlayNext`/`PlayLast` (a queue) are not supported; `MediaSourceId` is ignored (first source).

### Profiles

Like YouTube on a TV: a page "Who is watching?" with the profiles added on this box, and a way to switch.

Checked against Jellyfin 10.11.11 (2026-12-15): two users can be logged in with the same DeviceId and both
tokens stay valid, also when one logs in again; the server keeps one session per device, with the user of the
last request. `/Users/Public` is empty by default (new users are hidden from login screens), so Clayfin keeps
its own list of profiles instead of asking the server for users.

- Adding a profile: a card "Add profile" shows the Quick Connect code (the existing page); whoever enters it
  in their Jellyfin app becomes a profile. No passwords on the TV.
- Stored per profile in `~/.local/state/clayfin/` (only readable by the user): server, token, user id, name;
  plus which profile was used last. The single `token` file of today becomes the first profile.
- `config.yml`:

      profile: ask        # the page "Who is watching?" at each start (default); with one profile not shown
      profile: last       # the profile used last, without asking
      profile: alice         # always this one (Jellyfin user name), without asking

  Never asked when Clayfin comes back from an app (`CLAYFIN_AFTER_APP`): the profile stays the same.
- The page: one card per profile with the user's picture (`/Users/{id}/Images/Primary`, else the initial)
  and name, then "Add profile". Back quits as on the start page.
- Switching: the picture of the current profile at the top of the start page; select opens the page.
  The context menu of a profile on the page removes it (forgets the token on this box only).
- On a switch: the start page is loaded again, the websocket ("Play on") reconnects with the new token, and
  the reports go out as the new user. A token rejected by the server (device removed in Jellyfin) drops
  that profile and shows the page again.
- Per profile: the shows hidden from Next Up (`hidden-next-up`), the track choices remembered while Clayfin
  runs. The volume stays one for the box.
- A login in `config.yml` (`username`) stays as now: one fixed user, no profiles, no page.
- Done this way (`src/profiles.zig`, `src/picker.zig`): the profiles file is "server", "last ID", then
  "ID TOKEN NAME" per line; the old `token` file becomes the first profile at the first start, and
  `hidden-next-up` becomes `hidden-next-up.ID`. Names and pictures come with the start page (`/Users/{id}`)
  and on the page with each profile's own token; pictures of users load without a token. The button sits
  behind the search button in the row "My Media". Removing asks first ("Remove … from this device?", Cancel
  selected). After Quick Connect's Back the page shows again if there are profiles. The websocket
  reconnects on every switch. Not done: a token of a removed profile is not logged out on the server.
  Jellyfin keeps one token per user and device: a login of the same user from `config.yml` (or a second
  Quick Connect) ends the profile's token, which then is removed at the next request.

### Apps per profile

- `users: alice, bob` for an app in `apps.yml`: only these profiles see it (Jellyfin user names, case
  ignored). Without it every profile sees it.
- In `command`, Clayfin replaces `{user}` with the name of the profile, made safe for the shell and for
  paths (letters, digits, `-` and `_`, everything else becomes `_`, lower case), and `{user_id}` with the
  Jellyfin user id. Separate YouTube logins:

      command: cage -- google-chrome --user-data-dir=$HOME/.local/state/clayfin/chrome/{user} ... https://www.youtube.com/tv

- Without profiles (login in `config.yml`), `{user}` is that user's name.
- The YouTube login on the TV now lives in Chrome's default profile of user `tv`
  (`~/.config/google-chrome`); for the first profile it can be moved to that profile's folder instead of
  logging in again (to tell the user, Clayfin does not move it).
- Done this way (`src/apps.zig`): Clayfin replaces the placeholders before the handover, so
  `deploy/session.sh` is unchanged. The user's name comes with the start page (`/Users/{id}`); with an empty
  name `{user}` is the id. Other `{…}` stay as they are (`${HOME}` works).

### QR code for Quick Connect

Typing the address and finding Settings → Quick Connect on the phone is the slow part of adding a profile.

- Next to the code on the Quick Connect page, a QR code with `<url>/web/#/quickconnect?code=<code>`. The web
  app of 10.11 fills the field from `?code=`; signed out, it goes to the login and back to that page with the
  code afterwards (tried with headless Chrome against 10.11.11), so only "Authorize" is left. A new code
  (after 10 min) gets a new QR code.
- `external_url:` in `config.yml` (optional): the address of the server as the phone reaches it, e.g.
  `https://jellyfin.example.org` when `server:` is a LAN address the phone may not reach (mobile data) or a
  name only the box resolves. Without it, the QR code uses `server:`. The address line shows the same.
- `src/qr.zig`: own encoder (byte mode, level M, versions 1–10, up to 213 bytes), matches `qrencode` module
  for module. Drawn as a texture, one texel per module with `GL_NEAREST`, whole pixels per module, white
  quiet zone of 4 modules; about 300 px at 720p (450 at 1080p).
- Not known: whether older servers (before 10.9) take `?code=`, and whether the Jellyfin apps on Android/iOS
  open such a link themselves (they likely leave it to the browser).

### HDMI-CEC

On hold (2026-12-14): no machine can do CEC yet. media-pc (i915) has the TV on DP-1
through an active DP→HDMI adapter that does not pass CEC on: no `/dev/cec*`, although
the kernel has `cec` loaded and `CONFIG_DRM_DISPLAY_DP_AUX_CEC=y`; `cec-client` and `cec-ctl` are installed.
The development laptop (amdgpu) has no CEC device either. Needed first: an adapter with CEC over DP-AUX
(some Club3D) or Pulse-Eight's USB-CEC adapter. Then use the kernel's CEC API (`/dev/cecN`) rather than
libcec; locally testable with the emulated CEC of `vivid` (`modprobe vivid`).

The box tells the TV over HDMI what to do: libcec (`cec-client` for tests), and the box's HDMI port must
support CEC (on Intel often only with an adapter such as Pulse-Eight's; to find out on media-pc).

- Clayfin starts: switch the TV on and its input to the box ("active source").
- Power key or quitting: TV to standby. Probably also ends the HDMI signal problem after quitting.
- Optional: the keys of the TV's own remote arrive as CEC key presses and could act like the other remote.
- Setting in `config.yml` (`cec: on|off`), because some TVs switch their input at the wrong moment.

### Pause screen

- On pause: the title (series, season and episode), the clock, the time the video would end at
  ("ends at 22:41") and the remaining time, quietly at the top, without the controls.
- After a few minutes paused (or idle on the start page) the picture dims, against burn-in on OLED TVs;
  any key brings it back without doing anything else.
- The end time is also useful elsewhere: in the controls next to the remaining time.
- Done this way (`src/pause.zig`, `src/clock.zig`): while paused the controls stay on the screen (they
  hide again 4 s after playback goes on). The line shows while paused and whenever the controls are up, over a shade that fades out downwards; not while the start asks for a track. The clock comes from
  `SDL_TimeToDateTime` (local time) and is redrawn each minute. `dim_after: 5` (minutes, `off`) in
  `config.yml`; the picture dims to about 15 %, also on any page of the browser. A command from the
  phone brings it back as well and is carried out.
- Before the start: below the selected cover (start page, lists, search) "1 h 52 min · ends at 22:41",
  from `RunTimeTicks`; for a started video the remaining time and its end time.

### Wake-on-LAN

Server: if the server does not answer at startup, send a magic packet and wait (with a message "Waking up the
server …") before showing the error. `server_mac: aa:bb:cc:dd:ee:ff` in `config.yml`; without it as now.

TV, if it has no CEC but is on the network: `tv_mac:` in `config.yml`, a magic packet when Clayfin starts.
The TV has to allow it (often "Turn on via Wi-Fi/LAN" or "Quick Start" in its settings) and needs a wired
connection or Wi-Fi that stays awake. Switching it off over the network needs the vendor's API (LG webOS,
Samsung, Android TV), so only switching on at first.

Done this way (`src/wol.zig`): the packet goes as a UDP broadcast to 255.255.255.255, ports 9 and 7. The server
is woken when a start page load (at startup, or "try again") fails with a refused or unreachable connection;
the page shows "Waking up the server …", sends the packet again every 20 s and retries every 2 s (also through
Jellyfin's 503 while it starts) for up to 3 minutes, then shows "Server not reachable." as before. Refreshes
behind a shown start page do not wake it. The TV is woken once per session: `deploy/session.sh` sets
`CLAYFIN_AFTER_APP` when Clayfin comes back from an app, which then sends nothing. Not handled: a server behind
a router that drops packets silently would make the first connect hang (about 2 minutes) before the packet.

### Starting other apps

Goal: from the start page, open apps such as YouTube that run fullscreen in their own Wayland kiosk
compositor (cage), and come back to Clayfin with the remote afterwards.

#### What the user sees

- A row "Apps" on the start page, below My Media, with one card per app (name, optional image).
- Select starts the app. Clayfin disappears, the app shows up after a few seconds.
- A key on the remote ("Home", configurable) leaves the app and brings Clayfin back to its start page.
- The power key still turns everything off, also while an app runs.

#### Configuration

A file `/etc/clayfin/apps.yml` (`--apps FILE`, default `apps.yml`); no file means no row:

    youtube:
      name: YouTube
      image: /etc/clayfin/youtube.png     # optional
      command: [cage, --, google-chrome-stable, --kiosk, --no-first-run, https://www.youtube.com/tv]

The command runs as user `tv`, with the environment of the service (`XDG_RUNTIME_DIR`, PipeWire).

#### Handing over the screen

Clayfin uses DRM directly, and so does cage, so only one of them may run at a time. Instead of
switching back and forth while both run, Clayfin quits and a small launcher runs the app:

- `deploy/session.sh` becomes the service's `ExecStart`. It runs Clayfin in a loop.
- Choosing an app writes its id to `$XDG_RUNTIME_DIR/clayfin-app` and quits Clayfin with a special exit
  code (e.g. 10). The launcher then runs the app's command, waits for it, and starts Clayfin again.
- Any other exit code ends the loop as now, so quitting and the power key work unchanged, and the service
  does not stop between Clayfin and the app (the screen stays on, no `screen-off.sh`).
- Same user, same session and TTY as now: no polkit rules, no extra services.

#### Leaving the app

The app gets all keys, so the way back has to be outside of it:

- While the app runs, the launcher also runs a small key watcher (like `deploy/power-key.sh`, reading the
  remote's evdev device). On the "Home" key it ends the app (SIGTERM to cage, SIGKILL after a few seconds).
- The key is set in `apps.yml` (`exit_key: KEY_HOMEPAGE`), with the same names as in `keys.yml`.
- When the app ends by itself or crashes, Clayfin comes back as well.

#### To find out first

- Which key on the remote is free and suitable for "Home" (`evtest`).
- Whether youtube.com/tv works in Chrome without a TV user agent, or which flag it needs, and whether the
  remote's arrows and Enter control it.
- Whether the existing `tv-kiosk.service` (cage + Chrome with Jellyfin web) should become such an app.
- How long Clayfin takes to come back, and whether it should return to the page it left instead of the
  start page.

#### Testing

Locally with cage nested in a window (cage runs as a Wayland client) and a harmless command such as
`foot`, against the throwaway Jellyfin. Only the final check happens on media-pc, done by the user.

### Display refresh rate

Films run at 23.976 fps; at 60 Hz every fourth frame is shown longer, which makes slow pans judder. Kodi
switches the display mode to match ("adjust display refresh rate").

- Only with `--drm`: while a video plays, pick the mode with the same resolution and the refresh rate that
  fits the video (`container-fps`, e.g. 23.976 → 23.976 or 24 Hz, 25 → 50 Hz), back to the normal mode when
  it stops. Option in `config.yml`, off by default, as the TV goes black for a second or two at each switch.
- SDL's KMSDRM driver changes modes through `SDL_SetWindowFullscreenMode`; to find out whether that works with
  mpv's render context, and which modes the TV offers (`/sys/class/drm/card0-DP-1/modes`).
- HDR output (instead of tone mapping) is related, but depends on the TV and the i915 driver.
