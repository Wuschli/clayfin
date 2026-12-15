# Clayfin on the Xbox

Evaluated on 2026-12-15, not started. Settings would have to move into the app (no config files there);
apps (`apps.yml`, cage, key proxy) are not needed on the Xbox.

## GDK: not a way

- The public GDK (GitHub, WinGet, NuGet) is for Windows PCs only: the Xbox app on Windows, the Store on
  PC, Game Pass for PC. A GDK title on PC is a normal Win32 app; a Windows build of Clayfin does not need it.
- The console part (GDKX: D3D12.X, the game OS, tools, docs) needs a partnership with NDA (ID@Xbox), also
  with XRAD (a retail Xbox as dev kit, said to be possible since December 2026, not checked). ID@Xbox is
  for game studios.
- Technically it would also be hard: the Xbox Series only has D3D12, no OpenGL or Vulkan, and ANGLE has no
  D3D12 backend. The libmpv render API only offers OpenGL and software, libplacebo has no D3D12 backend.
  This means a player of its own (FFmpeg with D3D12 decoding, colour conversion, HDR, libass, A/V sync,
  XAudio2): months of work.

## UWP in Dev Mode: possible

Any retail Xbox can run UWP apps in Dev Mode. There is D3D11, and ANGLE gives GLES 3 on top of it, so
Clayfin's GLES renderer and libmpv's OpenGL render API could mostly stay. mpv (checkout of October 2026)
already has what it takes:

- a `uwp` build option (`mpv/meson.build`, around line 504),
- ANGLE as EGL context,
- `hwdec_d3d11egl.c`: D3D11VA decoding handed to ANGLE without a copy; it needs D3D and ANGLE, not
  `win32-desktop`.

### Effort, roughly

| Step | Content | Effort |
|---|---|---|
| 0. Prototype | Small C++/WinRT UWP app with ANGLE and libmpv, plays a 4K HDR and a Dolby Vision file on the Xbox in Dev Mode | 1–3 weeks, the main risk |
| 1. Replace SDL3 | SDL3 dropped UWP. Clayfin uses about 70 SDL functions; a thin layer of its own: CoreWindow, gamepad through `Windows.Gaming.Input`, on-screen keyboard | 1–2 weeks |
| 2. Zig in the sandbox | Clayfin as a static library, linked with MSVC. Open whether `std.Io` and `std.http` work in the AppContainer; otherwise HTTP through `Windows.Web.Http` | 1–2 weeks, uncertain |
| 3. App parts | Settings screen, storage in the LocalFolder instead of config files, built-in fonts instead of Fontconfig, suspend and resume by the system | 1–2 weeks |

About 1.5 to 3 months in spare time. The risk of step 0 is the build: FFmpeg, libplacebo, mpv and ANGLE
for UWP, with MSVC or llvm-mingw, which hardly anyone does. Not checked whether current ANGLE still
supports UWP; an older version would do. Start with the prototype: if it plays 4K Dolby Vision smoothly,
the rest is routine work. It needs a Windows machine with Visual Studio.

### Performance

media-pc (Intel UHD 630) decodes 4K HEVC Main10 in hardware and tone-maps HDR and Dolby
Vision to SDR in shaders, with `profile=fast` and `gamut-mapping-mode=clip` because the GPU is short. No
HDR output yet.

| | media-pc (UHD 630) | Xbox Series S | Xbox Series X |
|---|---|---|---|
| GPU | about 0.4 TFLOPS | about 4 TFLOPS | about 12 TFLOPS |
| 4K HEVC 10 bit, hardware | yes | yes | yes |
| AV1, hardware | no | yes | yes |

Even with only a part of the GPU, the Xbox reaches at least media-pc's level (4K, HDR and Dolby Vision
tone-mapped to SDR), probably with more expensive mpv settings.

- Set the app to "Game", not "App", in Dev Mode (per app). As "App" it only gets D3D feature level 10 and
  a small share of GPU and memory.
- Real HDR or Dolby Vision output to the TV does not work through ANGLE (8-bit SDR swapchain); it stays
  tone mapping as on media-pc. HDR output would need a D3D11 path of its own; native Dolby Vision output is
  probably not open to own players at all.

### In daily use

- Dev Mode and retail mode exclude each other: bought games and Store apps only run in retail mode, and
  switching restarts the console.
- Dev Mode needs a Partner Center developer account; the app is sideloaded and runs only on that console.
- Passing TrueHD, DTS-HD or Atmos through to a receiver from a UWP app on the Xbox: unknown, probably not or
  only partly.
