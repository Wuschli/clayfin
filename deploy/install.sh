#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Installs the finished build. Run as root from the project directory.
# Starts and enables nothing; existing settings in /etc/clayfin are kept.
set -eu
[ -x zig-out/bin/clayfin ] || { echo "build first" >&2; exit 1; }

install -d /opt/clayfin/bin /opt/clayfin/lib
install -m 755 zig-out/bin/clayfin deploy/hdmi-power.sh deploy/power-key.sh deploy/screen-off.sh deploy/session.sh \
    /opt/clayfin/bin/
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
        install -m 640 -o root -g tv config.yml /etc/clayfin/
    else
        echo "note: put your login into /etc/clayfin/config.yml (root:tv, mode 640)"
    fi
fi

install -m 644 deploy/clayfin.service deploy/clayfin-power.service /etc/systemd/system/
systemctl daemon-reload

# Ends what is left of a session of tv when it closes; read again without a restart.
install -d /etc/systemd/logind.conf.d
install -m 644 deploy/logind-clayfin.conf /etc/systemd/logind.conf.d/clayfin.conf
systemctl reload systemd-logind

# The key proxy for apps needs /dev/uinput.
install -m 644 deploy/70-clayfin-uinput.rules /etc/udev/rules.d/
echo uinput >/etc/modules-load.d/clayfin.conf
modprobe uinput
udevadm control --reload-rules
udevadm trigger --name-match=uinput
