#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Switches Bluetooth game controllers off once Clayfin has stopped, by
# disconnecting them. An Xbox Series controller then goes off at once; older
# ones blink and search first, and Bluetooth has no command to stop that. They
# stay paired, so switched on again they connect, and clayfin-power.service
# starts Clayfin. Run as root by screen-off.sh. Optional: does nothing without
# bluetoothctl, or with CONTROLLER=off in /etc/clayfin/power-key.conf.
set -u
CONTROLLER=on
conf=${POWER_KEY_CONF:-/etc/clayfin/power-key.conf}
[ -r "$conf" ] && . "$conf"
[ "$CONTROLLER" = off ] && exit 0
command -v bluetoothctl >/dev/null || exit 0

timeout 5 bluetoothctl devices Connected </dev/null 2>/dev/null | while read -r word address name; do
    [ "$word" = Device ] || continue
    timeout 5 bluetoothctl info "$address" </dev/null 2>/dev/null | grep -q 'Icon: input-gaming' || continue
    # Each one takes a moment, and Clayfin may have started again meanwhile.
    case "$(systemctl is-active clayfin.service)" in
    active | activating | reloading) exit 0 ;;
    esac
    echo "controllers-off: $name"
    timeout 10 bluetoothctl disconnect "$address" </dev/null >/dev/null 2>&1 ||
        echo "controllers-off: could not disconnect $name" >&2
done
exit 0
