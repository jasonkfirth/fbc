/*
 * FreeBASIC gfxlib2: tests/gfx/fbdev-damage.c
 * Check the byte ranges submitted for two dirty columns and a distant row.
 * The mock records pwrite requests without accessing a framebuffer device.
 *
 * cc -std=gnu11 -Wall -Wextra -Werror -ffunction-sections -fdata-sections \
 *    -pthread tests/gfx/fbdev-damage.c -Wl,--gc-sections -o /tmp/fbdev-damage
 */
#define pwrite record_write
#include "../../src/gfxlib2/drivers/linux/gfx_driver_fbdev.c"
#undef pwrite
#include <assert.h>

FBGFX *fb_gfx;
static int writes;
static size_t offsets[2], lengths[2];

ssize_t record_write(int fd, const void *data, size_t length, off_t offset)
{
	assert(fd == device_fd && offset >= 0);
	assert(data == framebuffer + offset && writes < 2);
	offsets[writes] = (size_t)offset;
	lengths[writes] = length;
	++writes;
	return (ssize_t)length;
}

int main(void)
{
	/* Six 32-bit pixels per row with two pixels of pitch padding. */
	unsigned char pixels[32 * 10] = { 0 };
	FBGFX screen = { 0 };
	FB_DAMAGE list = { 0 };
	fb_gfx = &screen;
	screen.scanline_size = 1;
	framebuffer = pixels;
	device_info.smem_len = sizeof(pixels);
	device_info.type = FB_TYPE_PACKED_PIXELS;
	device_info.line_length = 32;
	mode.bits_per_pixel = 32;

	fb_hDamageAdd(&list, 0, 0, 1, 3);
	fb_hDamageAdd(&list, 5, 0, 6, 3);
	fb_hDamageAdd(&list, 2, 8, 3, 9);
	assert(fbdev_write_damage(&list) == 0);
	assert(writes == 2);
	assert(offsets[0] == 0 && lengths[0] == 2 * 32 + 24);
	assert(offsets[1] == 8 * 32 + 8 && lengths[1] == 4);

	/* Repeated scanlines must also share one output range. */
	screen.scanline_size = 2;
	list.count = 2;
	writes = 0;
	assert(fbdev_write_damage(&list) == 0);
	assert(writes == 1 && offsets[0] == 0 && lengths[0] == 5 * 32 + 24);
	device_info.smem_len = 5 * 32;
	writes = 0;
	assert(fbdev_write_damage(&list) < 0 && writes == 0);
	puts("FBDEV_DAMAGE_PASS");
	return 0;
}

/* end of fbdev-damage.c */
