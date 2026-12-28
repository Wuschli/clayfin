#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Installs the finished build. Run as root from the project directory:
#   deploy/install.sh               asks for the user Clayfin runs as: a new one or an existing one
#   deploy/install.sh --user NAME   runs as NAME, creates it if there is none; asks nothing
# On an update, the user of the installed service is the default.
# Starts and enables nothing (clayfin-power is restarted if it runs, for its new
# script); existing settings in /etc/clayfin are kept.
set -eu
usage() { echo "usage: $0 [--user NAME]" >&2; exit 2; }
user=
case $# in
0) ;;
2) [ "$1" = --user ] && [ -n "$2" ] || usage; user=$2 ;;
*) usage ;;
esac
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ -x zig-out/bin/clayfin ] || { echo "build first" >&2; exit 1; }

exists() { id "$1" >/dev/null 2>&1; }
installed=$(sed -n 's/^User=//p' /etc/systemd/system/clayfin.service 2>/dev/null || true)
default=${installed:-tv}

# Asks on the terminal: question, default. Prints the answer.
ask() {
    printf '%s [%s]: ' "$1" "$2" >/dev/tty
    read -r answer </dev/tty || answer=
    echo "${answer:-$2}"
}

# The user Clayfin runs as.
if [ -z "$user" ] && ( : </dev/tty ) 2>/dev/null; then
    if exists "$default"; then kind=existing; else kind=new; fi
    while :; do
        case $(ask "Create a new user for Clayfin, or use an existing one? (new/existing)" "$kind") in
        n | new) kind=new ;;
        e | existing) kind=existing ;;
        *) echo "Please answer new or existing." >/dev/tty; continue ;;
        esac
        name=$(ask "User name" "$default")
        if [ "$kind" = new ] && exists "$name"; then
            echo "The user $name exists already." >/dev/tty
        elif [ "$kind" = existing ] && ! exists "$name"; then
            echo "There is no user $name." >/dev/tty
        elif [ "$kind" = new ] && ! echo "$name" | grep -qE '^[a-z_][a-z0-9_-]*$'; then
            echo "Use lower case letters, digits, - and _." >/dev/tty
        else
            user=$name
            break
        fi
    done
fi
user=${user:-$default}

# Display and GPU (video, render), the remote and the key proxy (input), sound
# (audio). The home keeps the logins (~/.local/state/clayfin); lingering keeps
# the user manager, and with it PipeWire, between sessions.
if exists "$user"; then
    echo "Clayfin runs as $user: adds it to the groups video, render, input and audio, and turns on lingering."
else
    echo "Clayfin runs as $user: creates it, without a login shell."
    useradd --create-home --user-group --shell /usr/sbin/nologin "$user"
fi
groups=
for g in video render input audio; do
    if getent group "$g" >/dev/null; then groups=$groups${groups:+,}$g; else echo "note: there is no group $g"; fi
done
[ -z "$groups" ] || usermod -aG "$groups" "$user"
loginctl enable-linger "$user"
# The group of the same name if there is one, else the user's own.
if getent group "$user" >/dev/null; then group=$user; else group=$(id -gn "$user"); fi

install -d /opt/clayfin/bin /opt/clayfin/lib
install -m 755 zig-out/bin/clayfin deploy/hdmi-power.sh deploy/power-key.sh deploy/screen-off.sh deploy/session.sh \
    deploy/controllers-off.sh /opt/clayfin/bin/
# Replaces the files instead of writing into them: a running Clayfin still uses
# the old ones and would crash.
cp -P --remove-destination mpv-next/lib/*.so* /opt/clayfin/lib/
# Left over from older versions; the key proxy (clayfin --key-proxy) replaces it.
rm -rf /opt/clayfin/xkb
# The program was called tv before.
rm -f /opt/clayfin/bin/tv
chown -R root:root /opt/clayfin

install -d /etc/clayfin
for f in keys.yml mpv.conf apps.yml; do
    [ -e "/etc/clayfin/$f" ] || install -m 644 "$f" /etc/clayfin/
done
if [ ! -e /etc/clayfin/config.yml ]; then
    if [ -e config.yml ]; then
        install -m 640 -o root -g "$group" config.yml /etc/clayfin/
    else
        echo "note: put your login into /etc/clayfin/config.yml (root:$group, mode 640)"
    fi
fi

# The files in deploy/ name the user tv; installed with the chosen one.
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
sed -e "s|^User=tv\$|User=$user|" -e "s|^Group=tv\$|Group=$group|" deploy/clayfin.service >"$tmp"
install -m 644 "$tmp" /etc/systemd/system/clayfin.service
install -m 644 deploy/clayfin-power.service /etc/systemd/system/
systemctl daemon-reload
# Runs all the time, so it would go on with the old script.
systemctl try-restart clayfin-power.service

# Ends what is left of a session of the user when it closes; read again without a restart.
install -d /etc/systemd/logind.conf.d
sed "s|^KillOnlyUsers=tv\$|KillOnlyUsers=$user|" deploy/logind-clayfin.conf >"$tmp"
install -m 644 "$tmp" /etc/systemd/logind.conf.d/clayfin.conf
systemctl reload systemd-logind

# The key proxy for apps needs /dev/uinput.
install -d /etc/udev/rules.d /etc/modules-load.d
install -m 644 deploy/70-clayfin-uinput.rules /etc/udev/rules.d/
echo uinput >/etc/modules-load.d/clayfin.conf
modprobe uinput
udevadm control --reload-rules
udevadm trigger --name-match=uinput
