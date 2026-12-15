#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Starts Clayfin with the power key. Quitting is up to Clayfin itself
# (quit: [Power] in keys.yml); this only helps out if it hangs.
# Watches every keyboard device (the remote is one) with evtest, also ones
# plugged in later. To watch only some, set DEVICES in
# /etc/clayfin/power-key.conf, e.g. DEVICES="/dev/input/by-id/usb-MyRemote-*-event-kbd".
set -u

UNIT=clayfin.service
DEVICES="/dev/input/by-id/*-event-kbd"
CONF=/etc/clayfin/power-key.conf
[[ -r $CONF ]] && . "$CONF"

on_power() {
    local state id stopped now
    state=$(systemctl show -P ActiveState "$UNIT")
    if [[ $state != inactive && $state != failed ]]; then
        id=$(systemctl show -P InvocationID "$UNIT")
        (
            sleep 10
            if [[ $(systemctl show -P InvocationID "$UNIT") == "$id" ]] && systemctl is-active --quiet "$UNIT"; then
                systemctl stop "$UNIT"
            fi
        ) &
        return
    fi
    # Clayfin may have quit because of this very key press.
    stopped=$(systemctl show -P InactiveEnterTimestampMonotonic "$UNIT")
    now=$(awk '{printf "%d", $1 * 1000000}' /proc/uptime)
    (( now - stopped < 2000000 && stopped > 0 )) && return
    systemctl start --no-block "$UNIT"
}

# One device, until it goes away.
watch_device() {
    while read -r line; do
        [[ $line == *"(KEY_POWER), value 1"* ]] && on_power
    done < <(stdbuf -oL evtest "$1" 2>/dev/null)
}

if ! command -v evtest >/dev/null; then
    echo "power-key: evtest not found (package evtest)" >&2
    exit 1
fi
declare -A watching
while true; do
    for dev in $DEVICES; do
        [[ -e $dev ]] || continue
        pid=${watching[$dev]:-}
        [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null && continue
        watch_device "$dev" &
        watching[$dev]=$!
    done
    sleep 3
done
