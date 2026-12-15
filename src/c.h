// SPDX-License-Identifier: GPL-3.0-or-later
#include <SDL3/SDL.h>
#include <GLES3/gl3.h>
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include <fontconfig/fontconfig.h>
#include "clay.h"
#include "jpeg.h"
#ifdef __linux__
#include <linux/input-event-codes.h> // names of keys SDL does not know
#endif
