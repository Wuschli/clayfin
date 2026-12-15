# Open checks on the TV

Built and tested locally, but not yet confirmed on `media-pc`. Tick an item off once it was seen working
there, and remove it when the whole section is done. State of media-pc on 2026-12-15, 12:45: checkout at
9283807, built at 12:13 (caef124), installed at 12:41.

## Controls during a video (f9378d0, 89342c3, 4030b58)

- [ ] With the controls hidden, the remote's play/pause key pauses and shows them with play/pause focused;
      OK continues. With the controls visible the focus stays where it is.
- [ ] With the controls hidden, Up and Down show them with play/pause focused (near the end: "Next episode").
- [ ] Play/pause sits in the middle, the chapter buttons beside it, audio and subtitles further right, all
      smaller than play/pause; the row's gap to the bottom looks right on the TV (overscan).
- [ ] A film without chapters: previous goes to the start, next to the end, and the film counts as watched.
- [ ] With the mouse: an arrow left of the title shows after moving it, and a click stops the video.

## Surround sound (README, d408ed4)

- [ ] Only for passthrough: `install.sh` keeps `/etc/clayfin/mpv.conf`, so the new line from the repo's
      `mpv.conf` does not reach the TV by itself. Add `audio-spdif=ac3,eac3,dts,dts-hd,truehd` there (only
      the formats the receiver decodes).
- [ ] With a surround profile of the HDMI card (`pactl set-card-profile`), a 5.1 film reaches the TV or
      receiver with all channels, not mixed down to stereo.
- [ ] Only with an AV receiver: passthrough as the README describes it (`audio-spdif`, `set-sink-formats`);
      the receiver shows "Dolby Digital", "DTS" or "TrueHD". Not tried anywhere yet.

## Forced subtitles (b22ba44)

- [ ] A film with forced subtitles in the audio language (e.g. German audio with German signs or foreign
      scenes) and `subtitles: [none]`: the forced ones show at the start, the subtitle menu marks them.
- [ ] The same film with full subtitles in the list: the full ones show, not the forced ones.
- [ ] Optional: `forced_subtitles: off` in `/etc/clayfin/config.yml` starts it without subtitles.

## Later, not urgent

- [ ] Refresh rate (278f279, otherwise seen working on 2026-12-15): a film at 23.976 fps switches to
      23.976 Hz (`refresh rate: 23.976 Hz for 23.976 fps`, the TV shows 23.98 Hz), and the next episode at
      another rate (e.g. 25 fps) switches once more.

- [ ] Wake-on-LAN of the server (no server that sleeps yet): with `server_mac:` in `/etc/clayfin/config.yml`
      and the server asleep, Clayfin shows "Waking up the server …" and then the start page
      (`journalctl _UID=1001`: `wake-on-lan: sent to the server`).

- [ ] The tilt wheel of the wireless mouse scrolls nothing in YouTube (c87e520, installed on media-pc):
      `journalctl _UID=1001` shows `key-proxy: event2 (event2) (pointer, no mouse)`, the receiver's media
      keys still work. Before, its Consumer Control device (`event2`, only `REL_HWHEEL`) was not taken.
      Not urgent: the receiver is only still plugged in on media-pc, its mouse is not used there.
