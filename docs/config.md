# Configuration

`config.yml`; everything but `server` is optional. `config.example.yml` has all of them, commented out:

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
- Tracks chosen on a phone (see [Control from other devices](usage.md#control-from-other-devices)) win over these.

**Forced subtitles** (only translate foreign parts: signs, a scene in another language)
- Shown whenever no full subtitles were chosen (`none`, no `subtitles`, or "Off" in the menu at the start),
  if they are in the language of the audio track.
- Files and Jellyfin mark them; files next to the video by `.forced` in the name (`Film (2023).de.forced.srt`).
- `forced_subtitles: off`: videos without full subtitles start without any.

**Dimming:** paused or on the start page, the picture dims after `dim_after` minutes without a key (against
burn-in); the next key only brings it back.

**Menu to quit:** `back_opens_menu: on` opens it with back too, on the start page and others without a page to go
back to. Off by default: then only with the profile's picture and the key `quit_menu` in `keys.yml`.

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
