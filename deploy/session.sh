#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs Clayfin, and the apps chosen in it (apps.yml): Clayfin quits with code
# 10 and leaves the command in $CLAYFIN_LAUNCH (on a second line the keys the
# app remaps, on a third "mouse on" or "mouse off", on a fourth "controller
# keys" or "controller app"), then the app gets the
# screen.
# While it runs, the keys of the section `apps` in keys.yml (from --keys, like
# Clayfin) work: `close` ends the app and starts Clayfin again, `quit` ends the
# app and the session, `volume_up`, `volume_down` and `mute` change the volume
# of the system, as Clayfin does, and show it on top of the app. Arguments go
# to Clayfin.
set -u

CLAYFIN=${CLAYFIN:-/opt/clayfin/bin/clayfin}
HOLD_US=500000 # how long `hold` keys are held, as in Clayfin
# Buttons of a controller (BTN_...) longer: the app gets them too, and games and
# Steam use most of them, also held for a moment.
HOLD_PAD_US=1000000
export CLAYFIN_LAUNCH="${XDG_RUNTIME_DIR:-/tmp}/clayfin-launch"
QUIT="$CLAYFIN_LAUNCH.quit"
# Keys the app gets as other keys, by evdev code ("from=to", 0 is none), for
# Clayfin's key proxy. Before those of the app (apps.yml): Back becomes Escape,
# which goes back inside a TV web app instead of in the browser's history, and
# Home does nothing there, as it ends the app.
DEFAULT_KEYS="158=1 172=0"

# Key name (as evtest prints it) -> action, when tapped and when held.
declare -A TAP=() HELD=()

trim() {
    local s=$1
    s=${s#"${s%%[![:space:]\"\']*}"}
    s=${s%"${s##*[![:space:]\"\']}"}
    printf '%s' "$s"
}

# Binds the keys in $2 ("KEY_A, hold KEY_B") to action $1, instead of its old ones.
bind() {
    local action=$1 key name
    local -a names
    for key in "${!TAP[@]}"; do [[ ${TAP[$key]} == "$action" ]] && unset 'TAP[$key]'; done
    for key in "${!HELD[@]}"; do [[ ${HELD[$key]} == "$action" ]] && unset 'HELD[$key]'; done
    IFS=, read -ra names <<<"$2"
    for name in "${names[@]}"; do
        name=$(trim "$name")
        if [[ $name == "hold "* ]]; then
            HELD[$(trim "${name#hold }")]=$action
        elif [[ -n $name ]]; then
            TAP[$name]=$action
        fi
    done
}

# The defaults, then the section `apps` of the keys file $1, if it has one.
load_keys() {
    local section= line
    bind close "KEY_HOMEPAGE, hold KEY_ESC, hold KEY_BACK, hold KEY_RECORD"
    bind quit "KEY_POWER"
    bind volume_up "KEY_VOLUMEUP"
    bind volume_down "KEY_VOLUMEDOWN"
    bind mute "KEY_MUTE"
    [[ -r $1 ]] || return 0
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%%#*}
        [[ $line =~ ^[^[:space:]] ]] && section=${line%%:*}
        [[ $section == apps && $line =~ ^[[:space:]]+([a-z_]+):[[:space:]]*\[?([^]]*) ]] || continue
        case ${BASH_REMATCH[1]} in
        close | quit | volume_up | volume_down | mute) bind "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" ;;
        *) echo "session: $1: unknown app action ${BASH_REMATCH[1]}" >&2 ;;
        esac
    done <"$1"
}

# The keys of all keyboards, also the remote, as evtest prints them. The key
# proxy takes them over and passes them on to the app, changed as $1 says.
# With $2 "off" it also takes the mice, so the app gets none; with $3 "keys"
# also the controllers, which are keyboards for the app.
listen() {
    local -a options=()
    [[ ${2:-on} == off ]] && options+=(--no-mouse)
    [[ ${3:-app} == keys ]] && options+=(--pad-keys)
    "$CLAYFIN" --key-proxy "$1" "${options[@]}"
}

# A cursor theme whose cursor is invisible, for XCURSOR_PATH: the display
# server (cage) draws its cursor as long as there is a mouse, also one the key
# proxy took over. Prints the path.
no_cursor() {
    local dir=${XDG_RUNTIME_DIR:-/tmp}/clayfin-cursor
    local cursors=$dir/default/cursors
    if [[ ! -s $cursors/left_ptr ]]; then
        mkdir -p "$cursors" || return 1
        # Xcursor: header, one table entry, one image of 1x1, nominal size 24,
        # with a transparent pixel.
        printf 'Xcur\x10\0\0\0\0\0\x01\0\x01\0\0\0'\
'\x02\0\xfd\xff\x18\0\0\0\x1c\0\0\0'\
'\x24\0\0\0\x02\0\xfd\xff\x18\0\0\0\x01\0\0\0\x01\0\0\0\x01\0\0\0'\
'\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' >"$cursors/left_ptr" || return 1
        ln -sf left_ptr "$cursors/default"
    fi
    printf '%s' "$dir"
}

# Does action $1 for the app with process group $2, for the key $3 ("KEY_BACK
# held"); says which one ended the app.
act() {
    case $1 in
    quit)
        echo "session: quit ($3)"
        touch "$QUIT"
        end_app "$2"
        ;;
    close)
        echo "session: close ($3)"
        end_app "$2"
        ;;
    volume_up | volume_down | mute) volume "$1" "$2" ;;
    esac
}

# Clayfin's volume overlay changes the volume as Clayfin does and shows its
# indicator on the X display of the app with process group $2 (cage's
# Xwayland). It is started ahead (prepare_overlay), else with the first volume
# key, and gets the next ones.
volume() {
    overlay_runs || start_overlay "$(app_display "$2")"
    echo "$1" >&"${OVERLAY[1]}"
}

overlay_runs() {
    [[ -n ${OVERLAY_PID:-} ]] && kill -0 "$OVERLAY_PID" 2>/dev/null
}

start_overlay() {
    coproc OVERLAY { DISPLAY=$1 exec "$CLAYFIN" --volume-overlay --config "$CLAYFIN_CONFIG"; }
}

# Starts the overlay with the app, as soon as the app with process group $1 has
# its X display: starting it with the first volume key, and with it Xwayland
# (cage starts that for its first X client), took 1 to 2 s on the TV. Gives up
# after PREPARE_UNTIL; the first key then starts it.
prepare_overlay() {
    local display
    ((${EPOCHREALTIME/[.,]/} > PREPARE_UNTIL)) && return 0
    overlay_runs && return 0
    display=$(app_display "$1")
    [[ -n $display ]] || return 1
    start_overlay "$display"
    echo "session: volume overlay ready on $display"
}

# The X display that cage gave its app: one a process of the app's session $1
# has, other than the one all of them got (on a desktop).
app_display() {
    local pid line
    for pid in $(pgrep -s "$1"); do
        while IFS= read -r -d '' line; do
            [[ $line == DISPLAY=* && $line != "DISPLAY=${DISPLAY:-}" ]] && printf '%s' "${line#DISPLAY=}" && return 0
        done 2>/dev/null <"/proc/$pid/environ"
    done
    return 0
}

# Reads evtest lines while the app with process group $1 runs. A key with a
# `hold` binding waits: let go early, it is a tap.
handle_keys() {
    local app=$1 line key status pending= deadline=0 left prepared=
    local -a timeout
    PREPARE_UNTIL=$((${EPOCHREALTIME/[.,]/} + 30000000))
    while true; do
        timeout=()
        if [[ -n $pending ]]; then
            left=$((deadline - ${EPOCHREALTIME/[.,]/}))
            ((left < 1000)) && left=1000
            timeout=(-t "$((left / 1000000)).$(printf %06d $((left % 1000000)))")
        elif [[ -z $prepared ]]; then
            timeout=(-t 0.5) # to look for the app's display
        fi
        read -r "${timeout[@]}" line
        status=$?
        if ((status > 128)); then
            if [[ -n $pending ]]; then # held long enough
                act "${HELD[$pending]}" "$app" "$pending held"
                pending=
            fi
            [[ -z $prepared ]] && prepare_overlay "$app" && prepared=1
            continue
        fi
        ((status == 0)) || return 0
        [[ $line =~ \(((KEY|BTN)_[A-Z0-9_]+)\),\ value\ ([012]) ]] || continue
        key=${BASH_REMATCH[1]}
        # When a key that can be held went down and up, to see in the journal
        # how long it was.
        if [[ -n ${HELD[$key]:-} && ${BASH_REMATCH[3]} != 2 ]]; then
            if [[ ${BASH_REMATCH[3]} == 1 ]]; then echo "session: $key down"; else echo "session: $key up"; fi
        fi
        if [[ ${BASH_REMATCH[3]} == 2 ]]; then # held down: only the volume repeats
            [[ ${TAP[$key]:-} == volume_* && $key != "$pending" ]] && act "${TAP[$key]}" "$app" "$key repeated"
        elif [[ ${BASH_REMATCH[3]} == 1 ]]; then
            pending=
            if [[ -n ${HELD[$key]:-} ]]; then
                pending=$key
                deadline=$((${EPOCHREALTIME/[.,]/} + HOLD_US))
                [[ $key == BTN_* ]] && deadline=$((deadline - HOLD_US + HOLD_PAD_US))
            elif [[ -n ${TAP[$key]:-} ]]; then
                act "${TAP[$key]}" "$app" "$key"
            fi
        elif [[ $key == "$pending" ]]; then
            pending=
            [[ -n ${TAP[$key]:-} ]] && act "${TAP[$key]}" "$app" "$key tapped"
        fi
    done
}

# Asks first, a browser may take a moment. The programs the app's first
# process started (cage's app) go before that process (cage): a browser that
# loses its display first ends as if it had crashed, without saving cookies
# and logins.
end_app() {
    local children
    children=$(programs "$1")
    if [[ -n $children ]]; then
        # shellcheck disable=SC2086
        kill -TERM $children 2>/dev/null
        for ((i = 0; i < 50; i++)); do
            alive $children || break
            sleep 0.1
        done
    fi
    kill -TERM -- "-$1" 2>/dev/null || return 0
    for ((i = 0; i < 50; i++)); do
        kill -0 -- "-$1" 2>/dev/null || return 0
        sleep 0.1
    done
    kill -KILL -- "-$1" 2>/dev/null
    return 0
}

# The programs process $1 started. For a Flatpak those inside its sandbox: bwrap
# around them does not pass a signal on.
programs() {
    local pid name inside
    for pid in $(pgrep -P "$1"); do
        name= inside=
        read -r name 2>/dev/null <"/proc/$pid/comm"
        [[ $name == bwrap ]] && inside=$(programs "$pid")
        echo "${inside:-$pid}"
    done
}

# Whether one of the processes still runs.
alive() {
    local pid
    for pid in "$@"; do kill -0 "$pid" 2>/dev/null && return 0; done
    return 1
}

# Runs command $1 with the keys $2 changed (see DEFAULT_KEYS), and with the
# mouse if $3 is not "off", and controllers as keyboards if $4 is "keys". Returns 1 if `quit` ended it.
run_app() {
    local app watcher mouse=${3:-on} controller=${4:-app} cursor=
    rm -f "$QUIT"
    echo "session: starting $1${2:+ (keys $2)} (mouse $mouse, controller $controller)"
    [[ $mouse == off ]] && cursor=$(no_cursor)
    # Without the capabilities the login session passes on (CAP_WAKE_ALARM, from
    # pam_systemd): with them bwrap, and so every Flatpak, refuses to start.
    local -a start=(setsid setpriv --ambient-caps=-all --inh-caps=-all bash -c "$1")
    if [[ -n $cursor ]]; then
        XCURSOR_PATH=$cursor "${start[@]}" &
    else
        "${start[@]}" &
    fi
    app=$!
    APP=$app
    # The app's display server picks up the proxy's keyboards when they appear.
    setsid "$0" --watch "$app" "$KEYS" "$DEFAULT_KEYS ${2:-}" "$mouse" "$controller" &
    watcher=$!
    WATCHER=$watcher
    wait "$app"
    echo "session: app ended ($?)"
    APP=
    kill -TERM -- "-$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    WATCHER=
    [[ ! -e $QUIT ]]
}

# On SIGTERM (systemctl stop) or SIGHUP, ends what runs: the app as `close`
# does, or Clayfin, which then still reports the position. Nobody else would
# end the app: with PAMName, logind moves the session out of the service's
# cgroup, so systemd signals only this script, and the app has no terminal
# that would give it a SIGHUP.
stop() {
    trap '' TERM HUP INT
    echo "session: stopping"
    [[ -n $APP ]] && end_app "$APP"
    [[ -n $WATCHER ]] && kill -TERM -- "-$WATCHER" 2>/dev/null
    if [[ -n $CLAYFIN_PID ]]; then
        kill -TERM "$CLAYFIN_PID" 2>/dev/null
        wait "$CLAYFIN_PID"
    fi
    exit 143
}

[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0 # sourced by a test

# Runs in its own process group, so it can be ended as a whole.
if [[ ${1:-} == --watch ]]; then
    trap '' PIPE # a volume overlay that ended does not end the watcher
    load_keys "$3"
    listen "$4" "${5:-on}" "${6:-app}" | handle_keys "$2"
    exit 0
fi

# The keys and config files Clayfin gets; the volume overlay takes the icons
# from the config.
KEYS=keys.yml
export CLAYFIN_CONFIG=config.yml
args=("$@")
for ((i = 0; i < ${#args[@]} - 1; i++)); do
    [[ ${args[i]} == --keys ]] && KEYS=${args[i + 1]}
    [[ ${args[i]} == --config ]] && CLAYFIN_CONFIG=${args[i + 1]}
done

APP= WATCHER= CLAYFIN_PID=
trap stop TERM HUP INT
while true; do
    rm -f "$CLAYFIN_LAUNCH"
    # In the background, as bash runs a trap only after the program in the
    # foreground ended; with its standard input, which would be /dev/null.
    "$CLAYFIN" "$@" <&0 &
    CLAYFIN_PID=$!
    wait "$CLAYFIN_PID"
    code=$?
    CLAYFIN_PID=
    [[ $code == 10 && -s $CLAYFIN_LAUNCH ]] || exit "$code"
    # The command, the keys of the app (maybe none), its mouse and controller.
    command= app_keys= app_mouse= app_controller=
    { IFS= read -r command; IFS= read -r app_keys; IFS= read -r app_mouse; IFS= read -r app_controller; } <"$CLAYFIN_LAUNCH"
    run_app "$command" "$app_keys" "${app_mouse#mouse }" "${app_controller#controller }" || exit 0
    # Clayfin then does not wake the TV again (tv_mac).
    export CLAYFIN_AFTER_APP=1
done
