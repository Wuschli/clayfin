#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# hdmi-power.sh on|off: switches the signal to the TV on or off, so that the TV goes to standby or shows
# "no signal" while Clayfin is not running, instead of a black console. Run as root: by clayfin.service
# (on, before Clayfin starts) and by screen-off.sh (off, after it stopped).
#
# Optional. It needs modetest (Debian: libdrm-tests) and does nothing without it. Settings, all optional,
# in /etc/clayfin/hdmi-power.conf (shell syntax):
#   HDMI_POWER=off      # do nothing
#   CONNECTOR=HDMI-A-1  # the output of the TV, as in /sys/class/drm/card*-NAME (default: the first
#                       # connected one)
set -u
mode=${1:-on}
HDMI_POWER=on
CONNECTOR=
conf=/etc/clayfin/hdmi-power.conf
[ -r "$conf" ] && . "$conf"
[ "$HDMI_POWER" = off ] && exit 0
case $mode in
on | off) ;;
*) echo "usage: $0 on|off" >&2; exit 2 ;;
esac

log() { echo "hdmi-power: $*" >&2; }

# The output, its card and the card's driver, from sysfs.
out=
for status in /sys/class/drm/card*-*/status; do
    [ -r "$status" ] || continue
    dir=${status%/status}
    base=${dir##*/}
    name=${base#*-}
    if [ -n "$CONNECTOR" ]; then
        [ "$name" = "$CONNECTOR" ] && { out=$base; break; }
    elif [ "$(cat "$status")" = connected ]; then
        out=$base
        break
    fi
done
if [ -z "$out" ]; then
    log "no ${CONNECTOR:-connected} output found, skipped"
    exit 0
fi
card=${out%%-*}
name=${out#*-}
driver=$(basename "$(readlink -f "/sys/class/drm/$card/device/driver")")

# The console: blanked as well, as it would otherwise switch the picture on again.
tty=$(cat /sys/class/tty/tty0/active 2>/dev/null)
console() {
    [ -w /sys/class/graphics/fb0/blank ] && echo "$1" >/sys/class/graphics/fb0/blank 2>/dev/null
    [ -n "$tty" ] && [ -w "/dev/$tty" ] && setterm "$2" "$3" --powerdown "$4" <"/dev/$tty" >/dev/null 2>&1
    return 0
}

if ! command -v modetest >/dev/null 2>&1; then
    log "modetest not found (Debian: libdrm-tests), skipped"
    exit 0
fi
# modetest names the outputs like sysfs (DP-1, HDMI-A-1); its first column is the connector's id.
id=$(modetest -M "$driver" -c 2>/dev/null | awk -F'\t' -v n="$name" '
    /^Connectors:/ { f = 1; next }
    f && /^$/ { exit }
    f && $1 ~ /^[0-9]+$/ { sub(/ +$/, "", $4); if ($4 == n) { print $1; exit } }')
if [ -z "$id" ]; then
    log "output $name not found by modetest -M $driver, skipped"
    exit 0
fi

# DPMS: On=0, Off=3. modetest takes the property by its name.
if [ "$mode" = off ]; then
    modetest -M "$driver" -w "$id:DPMS:3" >/dev/null 2>&1 || log "could not switch $name off"
    console 4 --blank force 1
else
    console 0 --blank poke 0
    modetest -M "$driver" -w "$id:DPMS:0" >/dev/null 2>&1 || log "could not switch $name on"
fi
exit 0
