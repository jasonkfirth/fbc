/*
 * FreeBASIC gfxlib2: tests/gfx/packed-pixels.c
 * Check Windows CE and CyberGraphX pixels, row order and partial updates
 * against scalar component arithmetic. No native graphics calls are used.
 *
 * cc -std=gnu11 -O2 -Wall -Wextra -Werror tests/gfx/packed-pixels.c -o /tmp/packed-pixels
 */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../../src/gfxlib2/drivers/gfx_packed_page.h"

static void check_pixel(const unsigned char *out, enum FB_PACKED_FORMAT format,
    unsigned char red, unsigned char green, unsigned char blue)
{
    if (format == FB_PACKED_DIB) {
        assert(out[0] == blue && out[1] == green && out[2] == red && out[3] == 0);
    } else {
        assert(out[0] == 255 && out[1] == red && out[2] == green && out[3] == blue);
    }
}

/* Cover every halfword, including the ignored high bit in RGB555.
 * Misaligned subregions exercise the byte-safe loads on ARM and 68k. */
static void check_lines(enum FB_PACKED_FORMAT format)
{
    const int depths[] = { 8, 15, 16, 24, 32 };
    unsigned int palette[256];
    unsigned char source[256 * 4 + 4], dest[256 * 4 + 8];

    for (unsigned i = 0; i < 256; ++i)
        palette[i] = i * 0x193761bU;
    for (unsigned d = 0; d < sizeof(depths) / sizeof(depths[0]); ++d) {
        int depth = depths[d];
        for (int offset = 0; offset < 4; ++offset) {
            unsigned char *in = source + offset;
            unsigned char *out = dest + 4 + offset;
            for (unsigned base = 0; base < 65536; base += 256) {
                for (unsigned x = 0; x < 256; ++x) {
                    uint16_t half = base + x;
                    uint32_t word = half * 0x9231587U;
                    if (depth == 8)
                        in[x] = x;
                    else if (depth <= 16)
                        memcpy(in + x * 2, &half, 2);
                    else if (depth == 24) {
                        in[x * 3] = word;
                        in[x * 3 + 1] = word >> 8;
                        in[x * 3 + 2] = word >> 16;
                    } else
                        memcpy(in + x * 4, &word, 4);
                }
                memset(dest, 0xac, sizeof(dest));
                fb_hPackedLine(out, in, 256, depth, palette, format);
                assert(out[-1] == 0xac && out[256 * 4] == 0xac);
                for (unsigned x = 0; x < 256; ++x) {
                    unsigned p = base + x;
                    unsigned char *pixel = out + x * 4;
                    if (depth == 8) {
                        check_pixel(pixel, format, palette[x], palette[x] >> 8, palette[x] >> 16);
                    } else if (depth <= 16) {
                        unsigned mask = depth == 16 ? 63 : 31;
                        check_pixel(pixel, format, ((p >> (depth - 5)) & 31) * 255 / 31,
                            ((p >> 5) & mask) * 255 / mask, (p & 31) * 255 / 31);
                    } else {
                        p *= 0x9231587U;
                        check_pixel(pixel, format, p >> 16, p >> 8, p);
                    }
                }
            }
        }
    }
}

static void check_page(enum FB_PACKED_FORMAT format)
{
    unsigned char source[3][8], page[6][5][4];
    unsigned int palette[256];
    char dirty[3] = { 0 };
    FB_DAMAGE damage = { 0 };
    FBGFX g = { 0 };

    g.w = 5;
    g.h = 3;
    g.pitch = 8;
    g.scanline_size = 2;
    g.depth = 8;
    g.bpp = 1;
    g.device_palette = palette;
    g.framebuffer = &source[0][0];
    g.dirty = dirty;
    for (int i = 0; i < 256; ++i)
        palette[i] = i;
    for (int y = 0; y < 3; ++y)
        memset(source[y], y + 1, sizeof(source[y]));

    fb_hDamageInit(&g);
    assert(g.damage);
    fb_hDamageMark(&g, 1, 0, 4, 1);
    fb_hDamageAdd(&damage, 0, 0, 3, 2);
    memset(page, 0, sizeof(page));
    unsigned char *buffer = (unsigned char *)page;
    assert(!fb_hPackedPage(&g, buffer, sizeof(page) - 1, 5, 6, NULL, format));
    assert(!fb_hPackedPage(&g, buffer, sizeof(page), 5, 5, NULL, format));
    assert(fb_hPackedPage(&g, buffer, sizeof(page), 5, 6, &damage, format));
    for (int y = 0; y < 6; ++y) {
        int row = format == FB_PACKED_DIB ? 5 - y : y;
        for (int x = 0; x < 5; ++x) {
            if (row < 2 && x >= 1 && x < 3)
                check_pixel(page[y][x], format, 1, 0, 0);
            else
                assert(memcmp(page[y][x], "\0\0\0", 4) == 0);
        }
    }
    /* Distant changes on one scanline can be submitted separately.
     * The retained pixels in the gap must survive both conversions. */
    damage.count = 2;
    damage.rect[0] = (FB_DAMAGE_RECT){ 1, 0, 2, 1 };
    damage.rect[1] = (FB_DAMAGE_RECT){ 4, 0, 5, 1 };
    memset(page, 0x7c, sizeof(page));
    assert(fb_hPackedPage(&g, buffer, sizeof(page), 5, 6, &damage, format));
    int first = format == FB_PACKED_DIB ? 4 : 0;
    for (int y = first; y < first + 2; ++y) {
        check_pixel(page[y][1], format, 1, 0, 0);
        check_pixel(page[y][4], format, 1, 0, 0);
        for (int x = 2; x < 4; ++x)
            for (int byte = 0; byte < 4; ++byte)
                assert(page[y][x][byte] == 0x7c);
    }
    damage.rect[0].left = -1;
    assert(!fb_hPackedPage(&g, buffer, sizeof(page), 5, 6, &damage, format));
    damage.count = FB_DAMAGE_LIMIT + 1;
    assert(!fb_hPackedPage(&g, buffer, sizeof(page), 5, 6, &damage, format));
    assert(fb_hPackedPage(&g, buffer, sizeof(page), 5, 6, NULL, format));
    for (int y = 0; y < 6; ++y) {
        int row = format == FB_PACKED_DIB ? 5 - y : y;
        for (int x = 0; x < 5; ++x)
            check_pixel(page[y][x], format, row / 2 + 1, 0, 0);
    }
    fb_hDamageFree(&g);
}

int main(void)
{
    check_lines(FB_PACKED_DIB);
    check_lines(FB_PACKED_ARGB);
    check_page(FB_PACKED_DIB);
    check_page(FB_PACKED_ARGB);
    puts("Packed pixel tests passed");
    return 0;
}

/* end of packed-pixels.c */
