#!/usr/bin/env bash
# Runs Clayfin, and the apps chosen in it (apps.yml): Clayfin quits with code
# 10 and leaves the command in $CLAYFIN_LAUNCH, then the app gets the screen.
# Holding Back for a second ends the app and starts Clayfin again; Power ends
# the app and the session. Arguments go to Clayfin.
set -u

CLAYFIN=${CLAYFIN:-/opt/clayfin/bin/tv}
HOLD=1 # seconds
export CLAYFIN_LAUNCH="${XDG_RUNTIME_DIR:-/tmp}/clayfin-launch"
QUIT="$CLAYFIN_LAUNCH.quit"

# All keyboards, also the remote, as evtest prints them.
listen() {
    local devices=(/dev/input/by-id/*-event-kbd)
    for dev in "${devices[@]}"; do stdbuf -oL evtest "$dev" 2>/dev/null & done
    wait
}

# Reads evtest lines while the app with process group $1 runs.
handle_keys() {
    local app=$1 timer=
    while read -r line; do
        case $line in
        *"(KEY_BACK), value 1"* | *"(KEY_ESC), value 1"*)
            [[ -n $timer ]] && kill "$timer" 2>/dev/null
            (sleep "$HOLD" && end_app "$app") &
            timer=$!
            ;;
        *"(KEY_BACK), value 0"* | *"(KEY_ESC), value 0"*)
            [[ -n $timer ]] && kill "$timer" 2>/dev/null
            timer=
            ;;
        *"(KEY_POWER), value 1"*)
            touch "$QUIT"
            end_app "$app"
            ;;
        esac
    done
}

# Asks first, a browser may take a moment.
end_app() {
    kill -TERM -- "-$1" 2>/dev/null || return 0
    sleep 5
    kill -KILL -- "-$1" 2>/dev/null
    return 0
}

# Returns 1 if Power ended it.
run_app() {
    local app watcher
    rm -f "$QUIT"
    echo "session: starting $1"
    setsid bash -c "$1" &
    app=$!
    setsid "$0" --watch "$app" &
    watcher=$!
    wait "$app"
    echo "session: app ended ($?)"
    kill -TERM -- "-$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    [[ ! -e $QUIT ]]
}

[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0 # sourced by a test

# Runs in its own process group, so it can be ended as a whole.
if [[ ${1:-} == --watch ]]; then
    listen | handle_keys "$2"
    exit 0
fi

while true; do
    rm -f "$CLAYFIN_LAUNCH"
    "$CLAYFIN" "$@"
    code=$?
    [[ $code == 10 && -s $CLAYFIN_LAUNCH ]] || exit "$code"
    run_app "$(<"$CLAYFIN_LAUNCH")" || exit 0
done
