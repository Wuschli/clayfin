# Open checks on the TV

Built and tested locally, but not yet confirmed on `media-pc`. Tick an item off once it was seen working
there, and remove it when the whole section is done. State of media-pc on 2026-12-15, 12:45: checkout at
9283807, built at 12:13 (caef124), installed at 12:41.

## Nothing left after a stop (c1b2d57)

- [x] `install.sh` put `/etc/systemd/logind.conf.d/clayfin.conf` in place and reloaded logind (seen 2026-12-15):
      `systemd-analyze cat-config systemd/logind.conf | grep Kill` shows `KillUserProcesses=yes`, `KillOnlyUsers=tv`.
- [ ] YouTube open, then `sudo systemctl stop clayfin`: it stops within a few seconds, `pgrep -u tv cage` and
      `pgrep -u tv chrome` find nothing, `journalctl _UID=1001` shows `session: stopping`, and
      `loginctl list-sessions` has no session of `tv` left behind (except the `manager` one).
- [x] A stop is no failure any more (dced75c): `Deactivated successfully` after `Stopping` (seen 2026-12-15,
      11:35:41); quitting with Power too, the session of `tv` was removed and the picture went off.
- [x] The next YouTube start is still logged in (Chrome could save its cookies before cage ended).
- [ ] During a video, `sudo systemctl stop clayfin`: the position is kept in Jellyfin, as before.

## Mouse per app (3b59464)

- [ ] `mouse: on` for an app gives it mouse and cursor.
      Cursor, air mouse, wireless mouse and the remote's keys with the mice taken were fine (2026-12-15).

## Not yet on media-pc

- [x] Apps per profile: in `/etc/clayfin/apps.yml`, YouTube's command with
      `--user-data-dir="$HOME/.local/state/clayfin/chrome/{user}"` (see the repo's `apps.yml`), after moving
      `/home/tv/.config/google-chrome` to `/home/tv/.local/state/clayfin/chrome/NAME` (NAME: the Jellyfin
      user, lower case): YouTube is still logged in (seen 2026-12-15).
- [x] Another profile gets its own YouTube login (an empty Chrome at first); an app with `users: NAME` shows
      only for that profile.

- [x] Profiles: only without `username`/`password` in `/etc/clayfin/config.yml` (the login there wins and
      turns them off). The first start takes the existing Quick Connect login as the first profile, with its
      shows removed from Next Up. "My Media" → the picture behind the search button → "Who is watching?" →
      "Add profile" shows a code; entered in the phone app of another user, that user's start page follows.
      With `profile: ask` (default) the page shows at each start of the service, but not when coming back
      from YouTube; `profile: last` / `profile: NAME` start without asking. "Play on" from the phone of the
      user in use works after a switch.

- [x] Wake-on-LAN of the TV: with `tv_mac:` and the TV in standby (its LAN wake-up switched on), the power key
      switches it on (seen 2026-12-15).
- [x] Coming back from an app does not switch the TV on again.

- [x] Quick Connect: with `username` and `password` removed from `/etc/clayfin/config.yml`, Clayfin shows a
      code; entering it on the phone (Settings → Quick Connect) opens the start page, and after a restart of
      the service it starts without a code (`/home/tv/.local/state/clayfin/token` exists, mode 600). The
      code is also in `journalctl _UID=1001`. Optional: with the login kept in the config, nothing changes.

- [x] QR code for Quick Connect: on the Quick Connect page (e.g. "Who is watching?" → add a profile), the
      phone's camera reads the QR code from the sofa, the browser opens the server's Quick Connect page with
      the code filled in (signing in first if needed), and "Authorize" opens Clayfin's start page. Away from
      the LAN, or if `server:` is a name the phone does not know, it needs `external_url:` in
      `/etc/clayfin/config.yml`.

- [x] Default audio and subtitle tracks by language (2d20fda): `git pull`, build, install, then a video
      with several audio tracks starts in the first language of `audio:` in `config.yml`.

- [x] Start with another audio track: on a film with several audio tracks, the context menu (hold OK) has
      "Audio track …"; it lists the tracks with a dot at the one `audio:` would choose, Back returns to the
      menu, and OK on another track starts the film with it (the player's audio menu shows it). A film with
      a single audio track has no such entry. The same on a show card that plays at once (e.g. "Recently
      Added in Shows"): the submenu's title names the episode, and that episode starts with the track.

- [x] Preview while seeking (this commit): `libjpeg62-turbo-dev` is installed (it was on 2026-12-14), so
      the build finds `libjpeg`. Trickplay must be switched on for the library in Jellyfin and the images
      made (scheduled task "Generate Trickplay Images"). Then: Left/Right several times quickly shows a
      thumbnail with the time above the bar, and the video jumps once, 0.75 s after the last key. On a
      film with chapters: gaps in the bar, the chapter's name under the time, and Up/Down while the
      preview shows jump between chapters. A video without trickplay images shows only the time.

- [x] Control from the phone: in the Jellyfin app on the phone, "Play on" lists Clayfin (the host name
      `media-pc`); playing a film there starts it on the TV with "Started by … on another device" at the top.
      Pause, seek, next episode, stop and the volume slider on the phone act on the TV, and the phone shows
      the position, the pause and the audio and subtitle tracks that play. Choosing another audio or subtitle
      track on the phone changes it on the TV. `journalctl _UID=1001` shows `remote: other devices can control
      Clayfin` after the start and `remote: …` for every command. After restarting the Jellyfin server,
      Clayfin is controllable again within a minute (`remote: connected again`).

## Known problem

- [x] After quitting Clayfin, the TV must not get an HDMI signal any more. Seen on 2026-12-13: service
      inactive, but DP-1 still `enabled` and `dpms=On`, although `ExecStopPost` ran `tv-hdmi-power.sh off`.
      Suspected: systemd resets the TTY afterwards, which unblanks the console. Needs `sudo` to test.

## Pause screen (a6fabf4)

- [x] On pause, title, clock and "ends at … · … left" show at the top, and the controls stay until playback
      goes on; the clock is right (time zone of media-pc) and moves on while paused.
- [x] After 5 minutes paused, or on the start page, the picture dims; the next key of the remote only brings
      it back (a paused video stays paused).

## Previous and next (4ee9f92, 9f947bb)

- [x] In a video without chapters, the remote's previous key first goes back to the start (from 3 s on), and
      only a press within the first 3 s goes to the previous episode (0e6a84c; before, it went to the
      previous episode at once).
- [x] The remote's previous/next keys jump between chapters of a video that has some (a preview shows the
      chapter), and after the last / before the first one to the next / previous episode.
- [x] An episode has "Previous episode" at the left end and "Next episode" at the right end of the buttons
      (if there is one), and they start that one; ⏮/⏭ only show in videos with chapters.
- [x] In the credits (Intro Skipper), only "Next episode" shows at the bottom right, OK starts it and the
      episode counts as watched; another key brings the other buttons.
- [x] The phone's fast forward and rewind buttons seek by 10 s.

## Length and end time (1b467d0)

- [x] Below the selected cover on the start page, and in the selected row of lists and search, "1 h 52 min ·
      ends at 22:41" (started videos: "… left"); the end time is right and moves on each minute while idle.

## Surround sound (README, d408ed4)

- [ ] Only for passthrough: `install.sh` keeps `/etc/clayfin/mpv.conf`, so the new line from the repo's
      `mpv.conf` does not reach the TV by itself. Add `audio-spdif=ac3,eac3,dts,dts-hd,truehd` there (only
      the formats the receiver decodes).
- [ ] With a surround profile of the HDMI card (`pactl set-card-profile`), a 5.1 film reaches the TV or
      receiver with all channels, not mixed down to stereo.
- [ ] Only with an AV receiver: passthrough as the README describes it (`audio-spdif`, `set-sink-formats`);
      the receiver shows "Dolby Digital", "DTS" or "TrueHD". Not tried anywhere yet.

## Refresh rate of the video (278f279)

- [ ] `refresh_rate: match` in `/etc/clayfin/config.yml`. At the start, `journalctl _UID=1001` lists the
      rates the TV offers (`refresh rate: 1920×1080 at 60.000 Hz, offered: …`). A film at 23.976 fps:
      the TV goes black once, the film starts only after that (nothing missed), and the log shows
      `refresh rate: 23.976 Hz for 23.976 fps` (or 24 Hz). The TV's info shows 24p / 23.98 Hz.
- [ ] Stop: back to the normal mode (`refresh rate: back to the normal mode`), the start page looks as before.
- [ ] Next episode of a show at the same rate: no further switch; at another rate one switch.
- [ ] `refresh_rate_wait` long enough for the TV (and the DP→HDMI adapter); else raise it.
- [ ] Opening an app and coming back while the mode is switched: the app and Clayfin show at the normal mode.
- [ ] Without the line, or with `refresh_rate: fixed`: everything stays at 60 Hz as before.

## Icons from Lucide (cfe750e)

- [x] The player's buttons, the search button and the volume indicator show Lucide's icons, sharp at the
      TV's resolution (no blur, no cut-off edges).
- [x] In an app, the volume indicator (`--volume-overlay`) shows the same loudspeaker icons.
- [x] Optional: another `icon_font` in `/etc/clayfin/config.yml` changes the icons; nothing to add otherwise.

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
