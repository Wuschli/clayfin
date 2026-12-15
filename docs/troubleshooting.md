# Troubleshooting

The commands assume Clayfin was installed with `deploy/install.sh` for the user `tv`; with another user, put
its name in place of `tv`.

## Where the logs are

    journalctl _UID=$(id -u tv) -e        # Clayfin itself: what it did, warnings, errors
    journalctl -u clayfin -e              # the service: started, stopped, crashed, restarted

Clayfin runs in a login session of its user, so its own messages are logged under that user, not under the
service.

## Running it by hand

To see the messages directly, or to try a change, stop the service and run Clayfin from a text console
(Ctrl+Alt+F2, then log in as a user in the groups `video`, `render` and `input`), in the project directory:

    sudo systemctl stop clayfin
    ./run.sh --drm --config /etc/clayfin/config.yml --keys /etc/clayfin/keys.yml --mpv-config /etc/clayfin/mpv.conf

`Q` quits. That user has its own profiles (in its `~/.local/state/clayfin`), so it signs in once with Quick
Connect. Reading `/etc/clayfin/config.yml` needs the group it belongs to (that of `tv`), or a copy.
`sudo systemctl start clayfin` brings the service back.

## Black screen

- Does it run? `systemctl status clayfin`. With `Restart=on-failure` a crash shows as a restart every few
  seconds; the reason is in the log of Clayfin.
- Is the TV on the right input, and is its output connected? `grep . /sys/class/drm/card*-*/status` lists
  the outputs. Clayfin was only tried with one screen connected.
- Is the signal switched off? `hdmi-power.sh off` runs when Clayfin stops; `sudo /opt/clayfin/bin/hdmi-power.sh on`
  switches it on again. If that goes wrong on your hardware, `HDMI_POWER=off` in
  `/etc/clayfin/hdmi-power.conf` turns it off (see [The TV's signal](setup.md#the-tvs-signal)).
- Another console: the service runs on tty7 and switches to it (`chvt 7`). If something else uses tty7, see
  the comment in `clayfin.service`.
- The menus show, but a video stays black or stutters: hardware decoding. Clayfin asks for VA-API; to rule
  it out, put `hwdec=no` into `/etc/clayfin/mpv.conf`. Video decoding on the GPU through VA-API uses the
  render node `/dev/dri/renderD128`; on a machine with more than one GPU that may be the wrong one.
- During a video, `I` shows the frame times; dropped frames mean the GPU is too slow for the video's
  settings (see the comments in `mpv.conf`).

## No sound, or sound on the wrong device

Clayfin plays through mpv to PipeWire's default output, or ALSA's without PipeWire.

- The user must be in the group `audio`; `install.sh` adds it.
- With PipeWire, list the outputs and choose one, as the user Clayfin runs as:

      sudo -u tv XDG_RUNTIME_DIR=/run/user/$(id -u tv) wpctl status
      sudo -u tv XDG_RUNTIME_DIR=/run/user/$(id -u tv) wpctl set-default <id of the HDMI output>

  WirePlumber keeps the choice. An HDMI output only appears while the TV (or receiver) is on and connected.
- Without PipeWire, or to fix the device for Clayfin alone: `audio-device=` in `mpv.conf`
  (`mpv --audio-device=help` lists the names).
- Surround sound and AV receivers: [usage.md](usage.md#surround-sound-and-an-av-receiver).

## The remote does nothing, or the wrong thing

- Clayfin reads keys through SDL; a remote that shows up as a keyboard (USB or Bluetooth) works. See which
  device it is and what it sends with `sudo evtest`.
- A key without an action is logged (`no action for key '...'`) with the name to use: SDL's name, else the
  Linux name (`KEY_...`), else `raw` and its number. Add it to the action in `/etc/clayfin/keys.yml` and
  restart Clayfin (see [Keys](usage.md#keys)).
- Keys while an app runs are read by `session.sh` directly from the device: these need the Linux names.
- The remote of the TV itself (HDMI-CEC) is not supported.
- The power key switches the machine off: logind does that by default; see step 9 in
  [setup.md](setup.md).

## Sign-in

- Quick Connect must be turned on in the server's dashboard (General).
- The QR code leads the phone to `server:`; if the phone does not reach it there, set `external_url:`.
- A profile disappears when its device is removed in Jellyfin (Dashboard → Devices); sign in again from
  "Who is watching?".
- "Server not reachable": select tries again. With `server_mac:` Clayfin wakes the server and waits for it
  (see [config.md](config.md)).
