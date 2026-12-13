# Next steps

- [x] Buttons to skip the intro and the outro
- [ ] Option to start the next episode while the outro is running
- [ ] Interface to start other apps, e.g. YouTube in Chrome inside cage

The second one needs the start of the outro. Jellyfin 10.11 provides them at
`/MediaSegments/{itemId}`, but only if a plugin on the server (such as Intro Skipper) creates them. Clayfin already loads them
(`Play.segments`).
