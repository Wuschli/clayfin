# Open checks on the TV

Built and tested locally, but not yet confirmed on `media-pc`. Tick an item off once it was seen working
there, and remove it when the whole section is done. State of media-pc on 2026-12-15, 12:45: checkout at
9283807, built at 12:13 (caef124), installed at 12:41.

## Mouse per app (3b59464)

- [ ] `mouse: on` for an app gives it mouse and cursor.
      Cursor, air mouse, wireless mouse and the remote's keys with the mice taken were fine (2026-12-15).

## Surround sound (README, d408ed4)

- [ ] Only for passthrough: `install.sh` keeps `/etc/clayfin/mpv.conf`, so the new line from the repo's
      `mpv.conf` does not reach the TV by itself. Add `audio-spdif=ac3,eac3,dts,dts-hd,truehd` there (only
      the formats the receiver decodes).
- [ ] With a surround profile of the HDMI card (`pactl set-card-profile`), a 5.1 film reaches the TV or
      receiver with all channels, not mixed down to stereo.
- [ ] Only with an AV receiver: passthrough as the README describes it (`audio-spdif`, `set-sink-formats`);
      the receiver shows "Dolby Digital", "DTS" or "TrueHD". Not tried anywhere yet.

## Refresh rate of the video (278f279)

- [x] `refresh_rate: match` in `/etc/clayfin/config.yml`. At the start, `journalctl _UID=1001` lists the
      rates the TV offers (`refresh rate: 1920×1080 at 60.000 Hz, offered: …`). A film at 23.976 fps:
      the TV goes black once, the film starts only after that (nothing missed), and the log shows
      `refresh rate: 23.976 Hz for 23.976 fps` (or 24 Hz). The TV's info shows 24p / 23.98 Hz.
      Seen 2026-12-15 with a 24 fps video: 24 Hz in the log and on the TV. A 23.976 fps film is still to try.
- [x] Stop: back to the normal mode (`refresh rate: back to the normal mode`), the start page looks as before.
- [x] Next episode of a show at the same rate: no further switch (seen 2026-12-15: no `refresh rate` line
      before the next episode). At another rate one switch: not tried.
- [x] `refresh_rate_wait` long enough for the TV (and the DP→HDMI adapter); else raise it. The default of
      3 s is enough: nothing of the start was missed (seen 2026-12-15).
- [x] Opening an app and coming back: apps start only from the start page, after the video stopped, so the
      mode is the normal one already (seen 2026-12-15).
- [ ] Without the line, or with `refresh_rate: fixed`: everything stays at 60 Hz as before.

## Forced subtitles (b22ba44)

- [ ] A film with forced subtitles in the audio language (e.g. German audio with German signs or foreign
      scenes) and `subtitles: [none]`: the forced ones show at the start, the subtitle menu marks them.
- [ ] The same film with full subtitles in the list: the full ones show, not the forced ones.
- [ ] Optional: `forced_subtitles: off` in `/etc/clayfin/config.yml` starts it without subtitles.

## Later, not urgent

- [ ] Wake-on-LAN of the server (no server that sleeps yet): with `server_mac:` in `/etc/clayfin/config.yml`
      and the server asleep, Clayfin shows "Waking up the server …" and then the start page
      (`journalctl _UID=1001`: `wake-on-lan: sent to the server`).

- [ ] The tilt wheel of the wireless mouse scrolls nothing in YouTube (c87e520, installed on media-pc):
      `journalctl _UID=1001` shows `key-proxy: event2 (event2) (pointer, no mouse)`, the receiver's media
      keys still work. Before, its Consumer Control device (`event2`, only `REL_HWHEEL`) was not taken.
      Not urgent: the receiver is only still plugged in on media-pc, its mouse is not used there.
