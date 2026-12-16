/*
 * FreeBASIC gfxlib2: gfx_packed_page.h
 * Update a retained 32-bit DIB or ARGB window image under the driver lock.
 * The native driver allocates the image and submits the resulting regions.
 */
#ifndef FB_GFX_PACKED_PAGE_H
#define FB_GFX_PACKED_PAGE_H

#include "../fb_gfx.h"
#include "gfx_packed.h"

/* The physical height includes any repeated scanlines. Validate the
 * mapping before computing source offsets, including during native resize. */
static inline int fb_hPackedSourceValid(const FBGFX *g, int width, int height)
{
    if (!g || !g->framebuffer || width <= 0 || width != g->w ||
        height <= 0 || g->h <= 0 || g->scanline_size <= 0 ||
        g->h > height / g->scanline_size || g->h * g->scanline_size != height ||
        g->bpp < 1 || g->bpp > 4 || g->pitch <= 0 ||
        width > g->pitch / g->bpp || (size_t)g->h > SIZE_MAX / (size_t)g->pitch)
        return FALSE;

    if (g->depth <= 0)
        return FALSE;
    if (g->depth <= 8)
        return g->bpp == 1 && g->device_palette != NULL;
    if (g->depth == 15 || g->depth == 16)
        return g->bpp == 2;
    return (g->depth == 24 && g->bpp == 3) || (g->depth == 32 && g->bpp == 4);
}

/* A null list means a native repaint. The entire page must be available
 * even if the application has not marked anything since the last frame. */
static inline int fb_hPackedPage(const FBGFX *g, unsigned char *page, size_t size,
    int width, int height, const FB_DAMAGE *damage, enum FB_PACKED_FORMAT format)
{
    size_t stride;
    int count, i, y, copy;

    if (!page || !fb_hPackedSourceValid(g, width, height) ||
        (size_t)width > size / (size_t)height / 4U)
        return FALSE;
    stride = (size_t)width * 4U;
    count = damage ? damage->count : 1;
    if (count < 0 || count > FB_DAMAGE_LIMIT)
        return FALSE;
    for (i = 0; i < count; ++i) {
        FB_DAMAGE_RECT r = { 0, 0, width, g->h };
        if (damage)
            r = damage->rect[i];
        if (r.left < 0 || r.top < 0 || r.right > width || r.bottom > g->h ||
            r.right <= r.left || r.bottom <= r.top)
            return FALSE;
        for (y = r.top; y < r.bottom; ++y) {
            FB_DAMAGE_ROW span = { 0, width };
            const unsigned char *source;
            unsigned char *destination;
            int row, pixels;

            /* The planner may combine adjacent rows or split one row
             * across two rectangles. Convert only the intersection. */
            if (damage && g->dirty) {
                if (!g->dirty[y])
                    continue;
                span = fb_hDamageRow(g, y, width);
            }
            if (span.left < r.left) span.left = r.left;
            if (span.right > r.right) span.right = r.right;
            pixels = span.right - span.left;
            if (pixels <= 0)
                continue;

            source = g->framebuffer + (size_t)y * (size_t)g->pitch +
                (size_t)span.left * (size_t)g->bpp;
            row = y * g->scanline_size;
            /* Positive-height DIBs store the bottom row first. Use the
             * lowest address of the group so copies always move forward. */
            if (format == FB_PACKED_DIB)
                row = height - row - g->scanline_size;
            destination = page + (size_t)row * stride + (size_t)span.left * 4U;
            fb_hPackedLine(destination, source, pixels, g->depth, g->device_palette, format);
            for (copy = 1; copy < g->scanline_size; ++copy)
                memcpy(destination + (size_t)copy * stride, destination, (size_t)pixels * 4U);
        }
    }
    return TRUE;
}

#endif
/* end of gfx_packed_page.h */
