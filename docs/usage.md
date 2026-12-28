# User guide

How to use Clayfin with a remote, a keyboard, a mouse or a controller, and how to set up apps, keys and
surround sound.

## Profiles

- The picture at the right end of "My Media" (behind the search button) opens a menu; "Switch profile" there
  leads to "Who is watching?": a card for each profile, and one to add another with Quick Connect.
- Select switches to a profile; the menu key (or the right mouse button) removes one from this box.
- Each profile has its own start page and its own shows removed from Next Up; other devices control Clayfin
  as that user.
- The logins are kept in `~/.local/state/clayfin/profiles` (only readable by the user), so each code is
  needed only once. A profile whose device was removed in Jellyfin disappears.
- Coming back from an app, Clayfin always continues with the profile that was in use.
- Which profile starts is set with `profile:` in [config.md](config.md).

## Controllers

The profile's picture on the start page or the Xbox button, then "Controllers", lists the Bluetooth game
controllers and searches for new ones while it is open:
- To add one, hold its pair button until the light blinks fast; it appears as "New". Select pairs it, and lets
  it connect by itself from then on whenever it is switched on ("trusted").
- Select on a paired one: connect, disconnect (this switches an Xbox Series controller off), trust, or remove.
- One that was paired with another device since has to be removed and paired again.

It needs `bluetoothctl` (package `bluez`). Controllers with a cable or their own dongle need none of this.

## Using Clayfin

**Start page:** My Media, Continue Watching, Next Up, the apps, and Recently Added per library.
- The profile's picture opens a menu to quit Clayfin, switch the profile or manage the controllers; so does the
  Xbox button of a controller (`quit_menu` in `keys.yml`), during a video as well. With `back_opens_menu: on` in
  `config.yml`, Esc/Backspace (B on a controller) does it too.
- Arrows select, Enter opens. In "Recently Added", Enter on a show starts its first unwatched episode.
- Started videos resume where you left off. The position is sent to Jellyfin every 10 s, on stop, at the
  end, and at once after a seek, a pause or a change of track or volume.

**Library:** Up/Down move, Left/Right page (both wrap around at the ends), Enter opens or plays,
Esc/Backspace goes back.

**Menu** (menu key, or holding Enter: `hold Return` in `keys.yml`, see [Keys](#keys)) for the
selected video or show:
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
  (`next_episode_before`, see [config.md](config.md)).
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

**Controller:** D-pad or left stick (held, it repeats), A, B, X (search), Y (menu), Xbox button (menu to quit).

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
      controller: keys             # a controller is a keyboard; default: app, the app gets it as it is
      users: alice, bob            # only for these Jellyfin users; default: everyone

- `{user}` in the command is the user in use, made safe for the shell and for paths (lower case; other
  characters than letters, digits, `-` and `_` become `_`); `{user_id}` is the user's id. So each profile can
  have its own browser profile, and with it its own YouTube login. With a login in `config.yml`, both are
  that user.
- An app needs its own display server, such as `cage`.
- `controller: keys` is for apps that only know a keyboard, such as YouTube, not for games. The D-pad and the
  left stick are the arrow keys, A is Enter, B Escape, Start play/pause, LB and RB rewind and fast forward.
  `keys:` changes that and gives other buttons a key, with the names evtest shows:
  `keys: KEY_SELECT=KEY_ENTER, BTN_NORTH=KEY_SPACE, BTN_TL=none`. Holding the share button still ends the app.
- Flatpak programs work too: `cage -- flatpak run <id>`. If one ends at once with "Can't find source path
  /run/user/.../doc/...: Permission denied" in the journal, the service's group is not the main group of its
  user; `flatpak run --no-documents-portal <id>` avoids that. If one starts only after a minute when it was
  ended shortly before, it waits for a desktop portal that ended with its display; `--no-session-bus` avoids
  that, for programs that do not need D-Bus (Moonlight does not).
- Moonlight passes the share button on, and Sunshine makes it the Xbox button. An `SDL_GAMECONTROLLERCONFIG`
  mapping without `misc1` (Moonlight logs the one in use) keeps it for returning to Clayfin.
- Clayfin cannot hand over the screen itself: `deploy/session.sh` runs Clayfin, starts the app when Clayfin
  quits with code 10, and Clayfin again when the app ends. Without the script (as with `./run.sh`) the apps
  are hidden. On the desktop, `./run-apps.sh` runs Clayfin through the script with `apps-local.yml`, whose
  apps open as windows.
- Stopping the service (SIGTERM or SIGHUP to the script) ends a running app as Back does, or Clayfin; as the
  login session moves them out of the service's cgroup, systemd would not. `install.sh` also has logind end
  whatever is left in a session of the user Clayfin runs as when it closes (`deploy/logind-clayfin.conf`).

Keys while an app runs (section `apps` of `keys.yml`), by default:
- Home (on the remote a long press of Back), or holding Escape or Back: end the app.
- Holding the share button of an Xbox Series controller: end the app. For a controller without one, `close` can
  have another button, such as `hold BTN_MODE` (the Xbox button, held for a second). The app gets the buttons
  too, and Steam opens a menu of its own when the Xbox button is held.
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
- `controller: keys`: the key proxy takes the controllers over too (the app does not see them any more) and
  passes them on through a virtual keyboard each.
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

**Not tested on hardware yet.** This section describes how it should work; it has not been tried with a real
AV receiver. Reports of what works and what does not are welcome.

Clayfin plays the file as it is on the server, so the original audio track reaches mpv. mpv decodes it and
PipeWire sends PCM to the HDMI output. Its default profile is stereo, which mixes 5.1 and 7.1 down to two
channels. For all channels, choose a surround profile of the card once; WirePlumber keeps it. Run it as
the user of the session: on the TV `sudo -u tv XDG_RUNTIME_DIR=/run/user/$(id -u tv) pactl …`
(with the user chosen at the installation instead of `tv`; `pactl` is in `pulseaudio-utils`, it talks to
`pipewire-pulse`):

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
