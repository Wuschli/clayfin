// SPDX-License-Identifier: GPL-3.0-or-later
#include <stddef.h>
#include <SDL3/SDL.h>

/// RGBA, or NULL if `data` is no JPEG it can read.
SDL_Surface *clayfin_load_jpeg(const unsigned char *data, size_t len);
