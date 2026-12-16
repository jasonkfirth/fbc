/*
    FreeBASIC gfxlib2 X11 driver
    File: gfx_x11_scale.h

    Expand one horizontal span of an XImage and duplicate it vertically.
    The driver supplies validated pitches and clipped spans. Pixel format
    conversion, image ownership and native transfers stay with the caller.
*/
#ifndef FB_GFX_X11_SCALE_H
#define FB_GFX_X11_SCALE_H

#include <stddef.h>
#include <string.h>

static inline void fb_hX11ScaleRow(unsigned char *dst, size_t pitch,
                                  const unsigned char *src, size_t pixels,
                                  size_t bytes, int scale)
{
	unsigned char *out = dst;
	size_t x;
	int i;

	/* The image is already in server byte order. Keep the copies fixed
	 * size so the compiler can use unaligned loads where supported.
	 * Most 24-bit visuals actually store four bytes per pixel. */
	for (x = 0; x < pixels; ++x, src += bytes) {
		if (bytes == 4) {
			memcpy(out, src, 4);
			memcpy(out + 4, src, 4);
			out += 8;
			for (i = 2; i < scale; ++i, out += 4)
				memcpy(out, src, 4);
		} else {
			for (i = 0; i < scale; ++i, out += bytes)
				memcpy(out, src, bytes);
		}
	}

	/* Only the expanded span belongs to this update. Preserve the rest
	 * of the row, including any padding supplied by XCreateImage. */
	for (i = 1; i < scale; ++i)
		memcpy(dst + (size_t)i * pitch, dst, (size_t)(out - dst));
}

#endif
/* end of gfx_x11_scale.h */
