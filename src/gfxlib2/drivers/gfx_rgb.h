/*
 * FreeBASIC gfxlib2: gfx_rgb.h
 * Expand five- and six-bit components for software display drivers.
 * These read-only tables contain no palette or native byte order policy.
 */
#ifndef FB_GFX_RGB_H
#define FB_GFX_RGB_H

#include <stdint.h>

/* Preserve the original integer truncation of channel * 255 / maximum.
   This avoids three divisions per RGB565 pixel on CPUs without a divider. */
static const unsigned char fb_gfx_expand5[32] =
{
      0,   8,  16,  24,  32,  41,  49,  57,
     65,  74,  82,  90,  98, 106, 115, 123,
    131, 139, 148, 156, 164, 172, 180, 189,
    197, 205, 213, 222, 230, 238, 246, 255
};

static const unsigned char fb_gfx_expand6[64] =
{
      0,   4,   8,  12,  16,  20,  24,  28,
     32,  36,  40,  44,  48,  52,  56,  60,
     64,  68,  72,  76,  80,  85,  89,  93,
     97, 101, 105, 109, 113, 117, 121, 125,
    129, 133, 137, 141, 145, 149, 153, 157,
    161, 165, 170, 174, 178, 182, 186, 190,
    194, 198, 202, 206, 210, 214, 218, 222,
    226, 230, 234, 238, 242, 246, 250, 255
};

#endif
/* end of gfx_rgb.h */
