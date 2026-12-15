#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Starts Clayfin with the power key. Quitting is up to Clayfin itself
# (quit: [Power] in keys.yml); this only helps out if it hangs.
set -u

UNIT=clayfin.service
DEV="/dev/input/by-id/usb-ZhenYe_Tech_BLE_Remote-if02-event-kbd"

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

while true; do
    if [[ -e $DEV ]]; then
        while read -r line; do
            [[ $line == *"(KEY_POWER), value 1"* ]] && on_power
        done < <(stdbuf -oL evtest "$DEV" 2>/dev/null)
    fi
    sleep 3
done
