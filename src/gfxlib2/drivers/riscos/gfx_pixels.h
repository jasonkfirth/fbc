/*
    FreeBASIC gfxlib2 support for RISC OS
    File: gfx_pixels.h

    Convert logical page pixels to RISC OS RGB values for sprites and
    direct screen memory. The display driver owns clipping, palette
    selection, cursor handling and cache maintenance.
*/
#ifndef FB_RISCOS_GFX_PIXELS_H
#define FB_RISCOS_GFX_PIXELS_H

#include "../gfx_rgb.h"

/* The GCCSDK targets little-endian ARM, including CPUs which cannot load
   a halfword or word at an arbitrary byte address. Tell GCC when it must
   use byte accesses. The ordinary word type is only used after alignment
   has been checked. The pages and sprite areas are raw byte storage. */
typedef uint16_t RISCOS_HALF __attribute__((__aligned__(1), __may_alias__));
typedef uint32_t RISCOS_WORD __attribute__((__aligned__(1), __may_alias__));
typedef uint32_t RISCOS_ALIGNED_WORD __attribute__((__may_alias__));

static inline unsigned int riscos_rgb565(uint16_t pixel)
{
    return fb_gfx_expand5[pixel >> 11] |
        ((unsigned int)fb_gfx_expand6[(pixel >> 5) & 63U] << 8) |
        ((unsigned int)fb_gfx_expand5[pixel & 31U] << 16);
}

static inline unsigned int riscos_swap_rb(unsigned int pixel)
{
    /* The native 32-bit layout is 0x00BBGGRR. Drop BASIC's alpha byte. */
    return ((pixel & 255U) << 16) | (pixel & 0xFF00U) | ((pixel >> 16) & 255U);
}

static inline unsigned int riscos_source_rgb(const unsigned char *source,
    int x, int depth, const unsigned int *palette)
{
    if (depth <= 8)
        return palette[source[x]];
    if (depth == 16)
        return riscos_rgb565(((const RISCOS_HALF *)source)[x]);
    return riscos_swap_rb(((const RISCOS_WORD *)source)[x]);
}

static inline void riscos_convert_line_32(unsigned char *destination,
    const unsigned char *source, int width, int depth, const unsigned int *palette)
{
    int x;

    if (depth == 32 && (((uintptr_t)source | (uintptr_t)destination) & 3U) == 0)
    {
        const RISCOS_ALIGNED_WORD *src = __builtin_assume_aligned(source, 4);
        RISCOS_ALIGNED_WORD *dst = __builtin_assume_aligned(destination, 4);
        for (x = 0; x < width; ++x)
            dst[x] = riscos_swap_rb(src[x]);
        return;
    }

    for (x = 0; x < width; ++x)
        ((RISCOS_WORD *)destination)[x] = riscos_source_rgb(source, x, depth, palette);
}

static inline void riscos_convert_line_16(unsigned char *destination,
    const unsigned char *source, int width, int depth, const unsigned int *palette)
{
    RISCOS_HALF *dst = (RISCOS_HALF *)destination;
    int x;

    for (x = 0; x < width; ++x)
    {
        /* VIDC 15-bit colour uses five bits per channel, red in bits 0..4. */
        unsigned int rgb = riscos_source_rgb(source, x, depth, palette);
        dst[x] = (unsigned short)(((rgb >> 3) & 31U) |
            ((rgb >> 6) & 0x03E0U) | ((rgb >> 9) & 0x7C00U));
    }
}

static inline unsigned int riscos_colour_key(unsigned int rgb)
{
    /* ColourTrans uses the upper four bits of each channel in our cache. */
    return ((rgb >> 4) & 15U) | ((rgb >> 8) & 0xF0U) | ((rgb >> 12) & 0xF00U);
}

/* Taking the top four bits after expanding a 5- or 6-bit channel
   gives exactly the top four bits of the original channel. This avoids
   expanding RGB565 or swapping red and blue just to discard those bits. */
static inline unsigned int riscos_key565(uint16_t pixel)
{
    return (pixel >> 12) | ((pixel >> 3) & 0xF0U) | (((unsigned int)pixel << 7) & 0xF00U);
}

static inline unsigned int riscos_key32(uint32_t pixel)
{
    return ((pixel >> 20) & 15U) | ((pixel >> 8) & 0xF0U) | ((pixel << 4) & 0xF00U);
}

#endif
/* end of gfx_pixels.h */
