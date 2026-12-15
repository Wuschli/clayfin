// SPDX-License-Identifier: GPL-3.0-or-later
// Decodes JPEG with libjpeg, for the trickplay tiles. In C because libjpeg
// reports errors with longjmp.
#include <setjmp.h>
#include <stdio.h>
#include <jpeglib.h>
#include <SDL3/SDL.h>
#include "jpeg.h"

struct failure {
    struct jpeg_error_mgr mgr;
    jmp_buf jump;
};

static void fail(j_common_ptr info) {
    longjmp(((struct failure *)info->err)->jump, 1);
}

static void quiet(j_common_ptr info, int level) {
    (void)info;
    (void)level; // libjpeg would print warnings about damaged data
}

SDL_Surface *clayfin_load_jpeg(const unsigned char *data, size_t len) {
    struct jpeg_decompress_struct info;
    struct failure err;
    SDL_Surface *volatile surface = NULL;
    info.err = jpeg_std_error(&err.mgr);
    err.mgr.error_exit = fail;
    err.mgr.emit_message = quiet;
    if (setjmp(err.jump)) {
        jpeg_destroy_decompress(&info);
        SDL_DestroySurface(surface);
        return NULL;
    }
    jpeg_create_decompress(&info);
    jpeg_mem_src(&info, data, (unsigned long)len);
    jpeg_read_header(&info, TRUE);
    info.out_color_space = JCS_EXT_RGBA; // libjpeg-turbo
    jpeg_start_decompress(&info);
    surface = SDL_CreateSurface((int)info.output_width, (int)info.output_height, SDL_PIXELFORMAT_RGBA32);
    if (!surface) {
        jpeg_destroy_decompress(&info);
        return NULL;
    }
    while (info.output_scanline < info.output_height) {
        JSAMPROW row = (unsigned char *)surface->pixels + (size_t)info.output_scanline * surface->pitch;
        jpeg_read_scanlines(&info, &row, 1);
    }
    jpeg_finish_decompress(&info);
    jpeg_destroy_decompress(&info);
    return surface;
}
