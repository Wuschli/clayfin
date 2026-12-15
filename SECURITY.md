# Security

## Reporting a problem

Please do not open a public issue for a security problem. Report it privately through GitHub instead:
[Report a vulnerability](https://github.com/Wuschli/clayfin/security/advisories/new) (Security tab of the
repository). Describe what can happen, how to reproduce it, and the version (`clayfin --version`).

Clayfin is a personal project; there is no fixed time for an answer, but security reports come first.

## Supported versions

Only the latest release gets fixes.

## What matters

Clayfin runs on a box in a home network and can be controlled from it. Of interest are, for example:

- the logins: the tokens of the profiles in `~/.local/state/clayfin/profiles`, a password in `config.yml`
- what reaches Clayfin from the network: the Jellyfin server's answers, the websocket for remote control,
  the QR code for signing in
- the installation: `deploy/install.sh` and `deploy/uninstall.sh` run as root; the services, the udev rule
  for `/dev/uinput` and the logind settings they install
- the scripts that start apps (`deploy/session.sh`) and the key proxy (`clayfin --key-proxy`)

Known and documented, not a vulnerability: with an `http://` server address, logins go unencrypted through
the network, and other Jellyfin devices of the same user can start videos on Clayfin (see the README).
