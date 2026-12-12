Zig 0.16.0, SDL3 (3.4 or newer), libmpv, GLES 3.0, FreeType, Fontconfig, Clay v0.14 (in vendor/).

Put your login into `config.yml` (plain text, so `chmod 600`):

    server: http://192.168.1.10:8096
    username: name
    password: "secret"

Build libmpv once, and again whenever mpv changes:

    ./build-mpv.sh

mpv is a submodule, currently at PR #18607 (gpu-next in the render API). To update it:

    git -C mpv fetch origin pull/18607/head    # or: master, once the PR is merged
    git -C mpv checkout FETCH_HEAD
    ./build-mpv.sh                             # then test
    git add mpv && git commit -m "Update mpv"

On other machines: `git pull && git submodule update --init`, then `./build-mpv.sh`.

Run:

    ./run.sh            # window
    ./run.sh --drm      # DRM/KMS (from a TTY without a desktop)

Options: `--config FILE` (default `config.yml`), `--keys FILE`.

Start page: My Media, Continue Watching, Next Up and Recently Added per library. Arrows select, Enter opens.
Started videos resume where you left off. The position is sent to Jellyfin every 10 s, on stop and at the end.

Library: Up/Down move, Left/Right page (both wrap around at the ends), Enter opens or plays, Esc/Backspace goes back.
Playback: Left/Right seek by 10 s, Enter or Space pauses. Down goes to the buttons, Up back to the progress bar.
The controls hide after 4 s without a key press, or at once with Esc/Backspace.
Episodes have buttons for the previous and next episode.
The CC button opens the subtitle menu. Every video starts without subtitles.
Stopping or the end of the video leads back to where you were. F fullscreen, Q quit.
Controller: D-pad, A, B, Start.
