/*
 * FreeBASIC gfxlib2: tests/gfx/x11-scale.c
 * Verify XImage span expansion independently of Xlib. Check unaligned
 * origins, pixel byte order and preservation of other rows and columns.
 * No native window or server is required.
 *
 * cc -std=gnu11 -O2 -Wall -Wextra -Werror tests/gfx/x11-scale.c -o /tmp/x11-scale
 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../../src/gfxlib2/drivers/unix/gfx_x11_scale.h"

int main(void)
{
	enum { WIDTH = 37, MAX_SCALE = 7, PITCH = WIDTH * MAX_SCALE * 4 + 5 };
	unsigned char src[WIDTH * 4 + 1];
	unsigned char dst[MAX_SCALE * PITCH];
	unsigned char expected[sizeof(dst)];

	for (size_t i = 0; i < sizeof(src); ++i)
		src[i] = (unsigned char)(i * 73);
	for (int scale = 2; scale <= MAX_SCALE; ++scale) {
		for (size_t bytes = 1; bytes <= 4; ++bytes) {
			for (int left = 0; left < WIDTH; ++left) {
				size_t offset = 1 + (size_t)left * (size_t)scale * bytes;
				size_t count = WIDTH - left;
				memset(dst, 0xa5, sizeof(dst));
				memset(expected, 0xa5, sizeof(expected));
				fb_hX11ScaleRow(dst + offset, PITCH, src + 1 + left * bytes,
					count, bytes, scale);
				for (int y = 0; y < scale; ++y) {
					for (int x = left * scale; x < WIDTH * scale; ++x) {
						memcpy(expected + y * PITCH + 1 + x * bytes,
							src + 1 + (x / scale) * bytes, bytes);
					}
				}
				assert(!memcmp(dst, expected, sizeof(dst)));
			}
		}
	}
	puts("X11_SCALE_PASS");
	return 0;
}

/* end of x11-scale.c */
