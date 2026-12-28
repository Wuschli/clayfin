#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Turns the TV's input and the controllers off once Clayfin has stopped. Runs a little later than
# the service's own stop, because systemd resets the console after that, which
# turns the picture on again. Does nothing if Clayfin was started meanwhile.
case "$(systemctl is-active clayfin.service)" in
active | activating | reloading) exit 0 ;;
esac
/opt/clayfin/bin/hdmi-power.sh off
exec /opt/clayfin/bin/controllers-off.sh
