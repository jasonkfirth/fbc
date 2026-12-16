/*
 * FreeBASIC gfxlib2: gfx_packed.h
 * Convert software screen rows for Windows CE DIBs and CyberGraphX.
 * Input pixels are native integers, except for packed 24-bit BGR.
 * The caller owns buffer sizing, clipping, synchronization and presentation.
 */
#ifndef FB_GFX_PACKED_H
#define FB_GFX_PACKED_H

#include "gfx_rgb.h"
#include <string.h>

/* On ARM and 68k, typed loads from odd addresses can fault. GCC must
 * allow byte alignment here, even when the caller supplied a subregion. */
typedef uint16_t FB_PACKED_HALF __attribute__((__aligned__(1), __may_alias__));
typedef uint32_t FB_PACKED_WORD __attribute__((__aligned__(1), __may_alias__));
typedef uint32_t FB_ALIGNED_WORD __attribute__((__may_alias__));

enum FB_PACKED_FORMAT {
    FB_PACKED_DIB,     /* B, G, R, zero */
    FB_PACKED_ARGB     /* Opaque alpha, R, G, B */
};

static inline uint32_t fb_hExpand565(unsigned int pixel)
{
    return ((uint32_t)fb_gfx_expand5[pixel >> 11] << 16) |
           ((uint32_t)fb_gfx_expand6[(pixel >> 5) & 63U] << 8) |
           fb_gfx_expand5[pixel & 31U];
}

static inline uint32_t fb_hPackedWord(uint32_t rgb, enum FB_PACKED_FORMAT format)
{
    const uint16_t one = 1;
    int little = *(const unsigned char *)&one;

    /* CyberGraphX describes a byte sequence even on little-endian AROS.
     * BASIC alpha must not make the composited desktop transparent. */
    if (format == FB_PACKED_ARGB)
        rgb |= 0xff000000U;
    else
        rgb &= 0x00ffffffU;
    if (little == (format == FB_PACKED_ARGB))
        return __builtin_bswap32(rgb);
    return rgb;
}

static inline void fb_hPackedLine(unsigned char *destination, const unsigned char *source,
    int width, int depth, const unsigned int *palette, enum FB_PACKED_FORMAT format)
{
    FB_PACKED_WORD *out = (FB_PACKED_WORD *)destination;
    int x;

    /* Dispatch once per row. Palette entries have red in the low byte,
     * while true-colour page words have blue in the low byte. */
    if (depth <= 8) {
        const uint16_t one = 1;
        int little = *(const unsigned char *)&one;

        /* Shifting 0x00BBGGRR leaves room for the leading ARGB byte.
         * The same word with zero alpha, reversed, gives a DIB pixel. */
        if (format == FB_PACKED_ARGB) {
            for (x = 0; x < width; ++x) {
                uint32_t p = (palette[source[x]] << 8) | 255U;
                out[x] = little ? p : __builtin_bswap32(p);
            }
        } else {
            for (x = 0; x < width; ++x) {
                uint32_t p = palette[source[x]] << 8;
                out[x] = little ? __builtin_bswap32(p) : p;
            }
        }
    } else if (depth == 16) {
        const FB_PACKED_HALF *pixels = (const FB_PACKED_HALF *)source;
        for (x = 0; x < width; ++x)
            out[x] = fb_hPackedWord(fb_hExpand565(pixels[x]), format);
    } else if (depth == 15) {
        const FB_PACKED_HALF *pixels = (const FB_PACKED_HALF *)source;
        for (x = 0; x < width; ++x) {
            unsigned int p = pixels[x];
            uint32_t rgb = ((uint32_t)fb_gfx_expand5[(p >> 10) & 31U] << 16) |
                           ((uint32_t)fb_gfx_expand5[(p >> 5) & 31U] << 8) |
                           fb_gfx_expand5[p & 31U];
            out[x] = fb_hPackedWord(rgb, format);
        }
    } else if (depth == 24) {
        for (x = 0; x < width; ++x, source += 3) {
            uint32_t rgb = ((uint32_t)source[2] << 16) |
                           ((uint32_t)source[1] << 8) | source[0];
            out[x] = fb_hPackedWord(rgb, format);
        }
    } else if ((((uintptr_t)source | (uintptr_t)destination) & 3U) == 0) {
        const FB_ALIGNED_WORD *pixels = __builtin_assume_aligned(source, 4);
        FB_ALIGNED_WORD *words = __builtin_assume_aligned(destination, 4);
        for (x = 0; x < width; ++x)
            words[x] = fb_hPackedWord(pixels[x], format);
    } else {
        const FB_PACKED_WORD *pixels = (const FB_PACKED_WORD *)source;
        for (x = 0; x < width; ++x)
            out[x] = fb_hPackedWord(pixels[x], format);
    }
}

#endif
/* end of gfx_packed.h */
