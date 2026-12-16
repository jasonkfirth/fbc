/*
 * FreeBASIC gfxlib2: gfx_android_damage.h
 * Compare packed 32-bit pages and OSMesa frames with the last posted image.
 * Group changed spans using Android's exclusive right and bottom edges.
 * The driver owns window locks, image storage and synchronization.
 */
#ifndef FB_ANDROID_DAMAGE_H
#define FB_ANDROID_DAMAGE_H

#include "../../fb_gfx_regions.h"

/* The BASIC page stores AARRGGBB words. Android's RGBA_8888 buffer is
 * byte ordered, so red and blue exchange places on little-endian ARM.
 * A fixed-size copy also handles rows without natural word alignment. */
static inline uint32_t android_opaque_pixel(const unsigned char *row, int x, int swap_rb)
{
	uint32_t pixel;

	memcpy(&pixel, row + (size_t)x * sizeof(pixel), sizeof(pixel));
	if (swap_rb)
		pixel = ((pixel >> 16) & 0xffu) | (pixel & 0xff00u) | (pixel << 16);
	return pixel | 0xff000000u;
}

/* For integer downsampling only one source pixel in each skip by skip
 * square reaches the window. Retain those pixels in Android byte order.
 * Filling this cache also performs the conversion, so an expanded window
 * lock can be serviced without a second pass over the large source. */
static int android_sample_damage(uint32_t *saved, const unsigned char *source,
                                 size_t pitch, int width, int height, int skip,
                                 int swap_rb, const char *dirty, int valid, ARect *area)
{
	*area = (ARect){ width, height, 0, 0 };
	for (int y = 0; y < height; ++y)
	{
		int source_y = y * skip;
		if (valid && dirty && !dirty[source_y])
			continue;
		const unsigned char *row = source + (size_t)source_y * pitch;
		uint32_t *dst = saved + (size_t)y * (size_t)width;
		int left = width, right = 0;
		for (int x = 0; x < width; ++x)
		{
			uint32_t pixel = android_opaque_pixel(row, x * skip, swap_rb);
			if (valid && pixel == dst[x])
				continue;
			dst[x] = pixel;
			if (left == width)
				left = x;
			right = x + 1;
		}
		if (right)
		{
			if (left < area->left) area->left = left;
			if (right > area->right) area->right = right;
			if (y < area->top) area->top = y;
			area->bottom = y + 1;
		}
	}
	return area->bottom > area->top;
}

#define FB_ANDROID_MAX_RECTS FB_DAMAGE_LIMIT
/* Avoid splitting a span just to save less than 64 bytes of conversion. */
#define FB_ANDROID_MIN_GAP 16

typedef struct FB_ANDROID_DAMAGE {
	ARect bounds;
	ARect rects[FB_ANDROID_MAX_RECTS];
	int count;
} FB_ANDROID_DAMAGE;

/* Source pitch may include padding. The saved page is tightly packed.
 * Updating it during comparison avoids a second walk through clean rows.
 * A failed post must invalidate the saved page before the next call. */
static int android_find_damage(unsigned char *previous, const unsigned char *source,
                              size_t pitch, int width, int height, const char *dirty,
                              FB_ANDROID_DAMAGE *damage)
{
	const size_t bytes = (size_t)width * 4;
	const size_t size = bytes * (size_t)height;
	const size_t center = (size_t)(height / 2) * bytes + (size_t)(width / 2) * 4;
	FB_DAMAGE regions;
	regions.count = 0;
	damage->bounds = (ARect){ width, height, 0, 0 };
	damage->count = 0;

	/* A full clear or scroll often changes the center and both corners.
	 * Sampling may elect a full redraw, never skip a changed pixel. */
	if (pitch == bytes && (!dirty || (dirty[0] && dirty[height / 2] && dirty[height - 1])) &&
	    memcmp(previous, source, 4) &&
	    memcmp(previous + center, source + center, 4) &&
	    memcmp(previous + size - 4, source + size - 4, 4))
	{
		memcpy(previous, source, size);
		damage->bounds = (ARect){ 0, 0, width, height };
		damage->rects[damage->count++] = damage->bounds;
		return 1;
	}

	for (int y = 0; y < height; ++y)
	{
		const unsigned char *src = source + (size_t)y * pitch;
		unsigned char *dst = previous + (size_t)y * bytes;

		if ((dirty && !dirty[y]) || !memcmp(src, dst, bytes))
			continue;

		FB_DAMAGE_ROW row = fb_hDamageTrim(src, dst, bytes, 4);
		int left = row.left, right = row.right;
		if (left < damage->bounds.left) damage->bounds.left = left;
		if (right > damage->bounds.right) damage->bounds.right = right;
		if (y < damage->bounds.top) damage->bounds.top = y;
		damage->bounds.bottom = y + 1;

		/* Two objects can also occupy the same rows. Split at a clean
		 * middle pixel only when the gap saves at least a cache line. */
		if (right - left > FB_ANDROID_MIN_GAP)
		{
			FB_DAMAGE_ROW gap = fb_hDamageGap(src, dst, row, 4);
			if (gap.right - gap.left >= FB_ANDROID_MIN_GAP)
			{
				fb_hDamageAdd(&regions, left, y, gap.left, y + 1);
				memcpy(dst + (size_t)left * 4, src + (size_t)left * 4,
				       (size_t)(gap.left - left) * 4);
				left = gap.right;
			}
		}
		fb_hDamageAdd(&regions, left, y, right, y + 1);
		memcpy(dst + left * 4, src + left * 4, (size_t)(right - left) * 4);
	}
	/* The native window lock takes one enclosing ARect. Conversion can
	 * use the smaller regions without assuming the two C types alias. */
	fb_hDamageCompact(&regions);
	for (int i = 0; i < regions.count; ++i)
	{
		FB_DAMAGE_RECT r = regions.rect[i];
		damage->rects[i] = (ARect){ r.left, r.top, r.right, r.bottom };
	}
	damage->count = regions.count;
	return damage->count != 0;
}

static size_t android_rect_pixels(ARect r)
{
	return (size_t)(r.right - r.left) * (size_t)(r.bottom - r.top);
}

static int android_sparse_damage(const FB_ANDROID_DAMAGE *damage)
{
	size_t pixels = 0;
	if (damage->count < 2)
		return 0;
	for (int i = 0; i < damage->count; ++i)
		pixels += android_rect_pixels(damage->rects[i]);
	/* A retained output image is worth maintaining only if at least half
	 * the pixels inside the native lock can reuse their previous color. */
	return pixels <= android_rect_pixels(damage->bounds) / 2;
}

#endif
/* end of gfx_android_damage.h */
