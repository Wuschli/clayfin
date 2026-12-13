# Next steps

- [ ] Buttons to skip the intro and the outro
- [ ] Option to start the next episode while the outro is running
- [ ] Interface to start other apps, e.g. YouTube in Chrome inside cage

The first two need the start and end of intro and outro. Jellyfin 10.11 provides them at
`/MediaSegments/{itemId}`, but only if a plugin on the server (such as Intro Skipper) creates them.

# To fix

- [ ] The TV must not get an HDMI signal any more after Clayfin was quit

`tv-hdmi-power.sh off` runs when the service stops, but the output stays on. Probably systemd turns the
console on again when it resets the terminal (`TTYReset`, `TTYVTDisallocate`), which happens afterwards.
