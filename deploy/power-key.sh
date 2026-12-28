#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Starts Clayfin with the power key. Quitting is up to Clayfin itself
# (quit: [Power] in keys.yml); this only helps out if it hangs.
# Watches every keyboard device (the remote is one) with evtest, also ones
# plugged in later. To watch only some, set DEVICES in
# /etc/clayfin/power-key.conf, e.g. DEVICES="/dev/input/by-id/usb-MyRemote-*-event-kbd".
# A game controller starts it too, when it connects (is switched on) or when its
# guide button (the Xbox button) is tapped. CONTROLLER=off there turns that
# off, and controllers-off.sh as well.
set -u

UNIT=clayfin.service
DEVICES="/dev/input/by-id/*-event-kbd"
CONTROLLER=on
CONF=${POWER_KEY_CONF:-/etc/clayfin/power-key.conf}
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

# A controller appeared or its guide button was tapped ($1). Not within $2
# seconds after Clayfin stopped: a controller may connect again on its own then.
on_controller() {
    local state stopped now
    state=$(systemctl show -P ActiveState "$UNIT")
    [[ $state == inactive || $state == failed ]] || return
    stopped=$(systemctl show -P InactiveEnterTimestampMonotonic "$UNIT")
    now=$(awk '{printf "%d", $1 * 1000000}' /proc/uptime)
    (( now - stopped < $2 * 1000000 && stopped > 0 )) && return
    echo "power-key: controller $1, starting Clayfin"
    systemctl start --no-block "$UNIT"
}

# The guide button of one controller, until it goes away. Held, it switches the
# controller off, so only a tap counts.
watch_controller() {
    local line down=0
    while read -r line; do
        case $line in
        *"(BTN_MODE), value 1"*) down=${EPOCHREALTIME/[.,]/} ;;
        *"(BTN_MODE), value 0"*)
            (( ${EPOCHREALTIME/[.,]/} - down < 1000000 )) && on_controller "button tapped" 2
            ;;
        esac
    done < <(stdbuf -oL evtest "$1" 2>/dev/null)
}

# Looks for controllers that came or went. The kernel gives each one a js node,
# and a new input number every time it connects. $1: "first" for those that
# were there before this script.
declare -A controllers
find_controllers() {
    local js input id event
    local -A now=()
    for js in /sys/class/input/js*; do
        input=$(readlink -f "$js/device") || continue
        id=${input##*/}
        event=$(cd "$input" 2>/dev/null && echo event*)
        [[ -e /dev/input/$event ]] || continue # also without any controller
        now[$id]=1
        [[ -n ${controllers[$id]:-} ]] && continue
        controllers[$id]=1
        watch_controller "/dev/input/$event" &
        [[ ${1:-} == first ]] || on_controller connected 10
    done
    for id in "${!controllers[@]}"; do
        [[ -n ${now[$id]:-} ]] || unset "controllers[$id]"
    done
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
round=0
[[ $CONTROLLER == off ]] || find_controllers first
while true; do
    sleep 1
    [[ $CONTROLLER == off ]] || find_controllers
    # Keyboards every 3 s, and at once at the start.
    (( round++ % 3 == 0 )) || continue
    for dev in $DEVICES; do
        [[ -e $dev ]] || continue
        pid=${watching[$dev]:-}
        [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null && continue
        watch_device "$dev" &
        watching[$dev]=$!
    done
done
