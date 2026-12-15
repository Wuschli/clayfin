#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Removes what install.sh installed. Run as root:
#   deploy/uninstall.sh           asks whether to delete the settings (/etc/clayfin) and the user
#   deploy/uninstall.sh --keep    keeps both; asks nothing
#   deploy/uninstall.sh --purge   deletes both, the user with its home; asks nothing
# Without a terminal it keeps both.
set -u
mode=ask
case ${1:-} in
--keep) mode=keep ;;
--purge) mode=purge ;;
"") ;;
*) echo "usage: $0 [--keep | --purge]" >&2; exit 2 ;;
esac
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ "$mode" = ask ] && ! ( : </dev/tty ) 2>/dev/null && mode=keep

# Asks on the terminal: question. Succeeds on yes; the default is no.
confirm() {
    printf '%s [y/N]: ' "$1" >/dev/tty
    read -r answer </dev/tty || answer=
    case $answer in y | Y | yes) return 0 ;; *) return 1 ;; esac
}
# Whether to delete: the question for ask.
wants() {
    case $mode in
    purge) return 0 ;;
    keep) return 1 ;;
    *) confirm "$1" ;;
    esac
}

# The user the installed service runs as.
user=$(sed -n 's/^User=//p' /etc/systemd/system/clayfin.service 2>/dev/null)

systemctl disable --now clayfin-power.service clayfin.service 2>/dev/null
rm -f /etc/systemd/system/clayfin.service /etc/systemd/system/clayfin-power.service
systemctl daemon-reload

rm -f /etc/systemd/logind.conf.d/clayfin.conf
systemctl reload systemd-logind

rm -f /etc/udev/rules.d/70-clayfin-uinput.rules /etc/modules-load.d/clayfin.conf
udevadm control --reload-rules

rm -rf /opt/clayfin
echo "Removed Clayfin from /opt/clayfin, the services, the logind, udev and module files."

if [ -d /etc/clayfin ]; then
    if wants "Also delete the settings in /etc/clayfin?"; then
        rm -rf /etc/clayfin
        echo "Deleted /etc/clayfin."
    else
        echo "Kept /etc/clayfin."
    fi
fi

if [ -n "$user" ] && id "$user" >/dev/null 2>&1; then
    home=$(getent passwd "$user" | cut -d: -f6)
    if wants "Also delete the user $user and its home $home, with all files in it?"; then
        loginctl disable-linger "$user"
        loginctl terminate-user "$user" 2>/dev/null
        sleep 1
        userdel --remove "$user" && echo "Deleted the user $user."
    else
        echo "Kept the user $user (still in the groups video, render, input and audio, lingering on)."
    fi
fi
