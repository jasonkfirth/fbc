/*
 * FreeBASIC gfxlib2: tests/gfx/riscos-pixels.c
 * Check RISC OS pixel packing and page comparison against the original
 * scalar arithmetic. No native screen, SWIs or Wimp task are required.
 *
 * cc -std=gnu11 -O2 -Wall -Wextra -Werror tests/gfx/riscos-pixels.c -o /tmp/riscos-pixels
 */
#include <assert.h>
#include <stdio.h>
#include <string.h>

#define HOST_RISCOS
#include "../../src/gfxlib2/fb_gfx_regions.h"
#include "../../src/gfxlib2/drivers/riscos/gfx_pixels.h"

/* A read of the next word would pass the end of the aligned buffers. */
static void test_compare(void)
{
    uint32_t a[65] = { 0 };
    uint32_t b[65] = { 0 };
    unsigned char *left = (unsigned char *)a;
    unsigned char *right = (unsigned char *)b;

    for (size_t offset = 0; offset < 4; ++offset) {
        for (size_t n = 0; n <= sizeof(a) - offset; ++n) {
            assert(fb_hDamageEqual(left + offset, right + offset, n));
            for (size_t j = 0; j < n; ++j) {
                right[offset + j] = 1;
                assert(!fb_hDamageEqual(left + offset, right + offset, n));
                right[offset + j] = 0;
            }
        }
    }
}

static void check_pixel(const unsigned char *src, int depth,
    const unsigned int *palette, unsigned int rgb)
{
    unsigned int r = rgb & 255U;
    unsigned int g = (rgb >> 8) & 255U;
    unsigned int b = (rgb >> 16) & 255U;
    unsigned int word;
    unsigned short half;
    uint32_t storage[2];
    unsigned char *dst = (unsigned char *)storage;

    assert(riscos_colour_key(rgb) == ((r >> 4) | ((g >> 4) << 4) | ((b >> 4) << 8)));
    for (int offset = 0; offset <= 1; ++offset) {
        memset(dst, 0xa5, sizeof(storage));
        riscos_convert_line_32(dst + offset, src, 1, depth, palette);
        memcpy(&word, dst + offset, sizeof(word));
        assert(word == rgb && dst[offset + 4] == 0xa5);
        memset(dst, 0xa5, sizeof(storage));
        riscos_convert_line_16(dst + offset, src, 1, depth, palette);
        memcpy(&half, dst + offset, sizeof(half));
        assert(half == ((r >> 3) | ((g >> 3) << 5) | ((b >> 3) << 10)));
        assert(dst[offset + 2] == 0xa5);
        if (offset)
            assert(dst[0] == 0xa5);
    }
}

int main(void)
{
    unsigned int palette[256];
    uint32_t storage[2];
    unsigned char *src = (unsigned char *)storage;
    test_compare();
    for (unsigned int p = 0; p < 256; ++p) {
        src[0] = (unsigned char)p;
        palette[p] = p * 0x010203U;
        check_pixel(src, 8, palette, palette[p]);
    }
    for (unsigned int p = 0; p < 65536; ++p) {
        unsigned int r = (p >> 11) * 255U / 31U;
        unsigned int g = ((p >> 5) & 63U) * 255U / 63U;
        unsigned int b = (p & 31U) * 255U / 31U;
        unsigned int rgb = r | (g << 8) | (b << 16);
        uint16_t half = (uint16_t)p;
        uint32_t argb = ((p & 255U) << 24) | (r << 16) | (g << 8) | b;
        assert(riscos_key565(half) == riscos_colour_key(rgb));
        assert(riscos_key32(argb) == riscos_colour_key(rgb));
        for (int offset = 0; offset <= 1; ++offset) {
            memcpy(src + offset, &half, sizeof(half));
            check_pixel(src + offset, 16, NULL, rgb);
            memcpy(src + offset, &argb, sizeof(argb));
            check_pixel(src + offset, 32, NULL, rgb);
        }
    }
    puts("RISCOS_PIXELS_PASS");
    return 0;
}

/* end of riscos-pixels.c */
