/*
 * FreeBASIC gfxlib2: fb_gfx_regions.h
 * Collect source spans into a bounded list of display rectangles.
 * The caller owns the page, synchronization and native transfers. These
 * routines do not allocate memory or depend on any window system.
 */
#ifndef FB_GFX_REGIONS_H
#define FB_GFX_REGIONS_H

#include <stdint.h>
#include <string.h>

#define FB_DAMAGE_LIMIT 8

typedef struct FB_DAMAGE_RECT {
	int left, top, right, bottom;  /* exclusive right and bottom */
} FB_DAMAGE_RECT;

typedef struct FB_DAMAGE {
	FB_DAMAGE_RECT rect[FB_DAMAGE_LIMIT];
	int count;
} FB_DAMAGE;

typedef struct FB_DAMAGE_ROW {
	int left, right;
} FB_DAMAGE_ROW;

static inline FB_DAMAGE_RECT fb_hDamageUnion(FB_DAMAGE_RECT a, FB_DAMAGE_RECT b)
{
	if (b.left < a.left) a.left = b.left;
	if (b.top < a.top) a.top = b.top;
	if (b.right > a.right) a.right = b.right;
	if (b.bottom > a.bottom) a.bottom = b.bottom;
	return a;
}

/* Coordinates are nonnegative and clipped to the source page. The sum
 * of two areas therefore fits in a signed 64-bit value even on 32-bit hosts. */
static inline int64_t fb_hDamageArea(FB_DAMAGE_RECT r)
{
	return (int64_t)(r.right - r.left) * (r.bottom - r.top);
}

static inline int64_t fb_hDamageCost(FB_DAMAGE_RECT a, FB_DAMAGE_RECT b)
{
	return fb_hDamageArea(fb_hDamageUnion(a, b)) - fb_hDamageArea(a) - fb_hDamageArea(b);
}

/* Input normally arrives from top to bottom. When the list is full,
 * compare only neighbouring pairs, including the incoming rectangle.
 * This bounds the search at eight comparisons and retains distant bands.
 * A negative cost means the two transfers would duplicate pixels. */
static inline void fb_hDamageMakeRoom(FB_DAMAGE *list, FB_DAMAGE_RECT next)
{
	int i, best = list->count - 1;
	int64_t cost = fb_hDamageCost(list->rect[best], next);
	for (i = 0; i < list->count - 1; ++i) {
		int64_t other = fb_hDamageCost(list->rect[i], list->rect[i + 1]);
		if (other < cost) {
			best = i;
			cost = other;
		}
	}
	if (best == list->count - 1) {
		list->rect[best] = fb_hDamageUnion(list->rect[best], next);
		return;
	}
	list->rect[best] = fb_hDamageUnion(list->rect[best], list->rect[best + 1]);
	for (i = best + 1; i < list->count - 1; ++i)
		list->rect[i] = list->rect[i + 1];
	list->rect[list->count - 1] = next;
}

static inline void fb_hDamageAdd(FB_DAMAGE *list, int left, int top, int right, int bottom)
{
	int i;
	if (left < 0 || top < 0 || left >= right || top >= bottom)
		return;
	FB_DAMAGE_RECT next = { left, top, right, bottom };
	/* Try the most recent band first. Solid fills and vertical strokes
	 * extend it without area calculations. Separate columns may alternate. */
	for (i = list->count - 1; i >= 0; --i) {
		FB_DAMAGE_RECT *r = &list->rect[i];
		/* A rotating buffer may already owe a larger copy here. */
		if (r->bottom >= bottom && r->top <= top &&
		    r->left <= left && r->right >= right)
			return;
		if (r->bottom != top || r->right <= left || r->left >= right)
			continue;
		if (r->left == left && r->right == right) {
			r->bottom = bottom;
			return;
		}
		/* Slightly ragged glyph edges need not cost one call per row.
		 * Allow up to 256 extra source pixels (1 KiB at 32 bpp) per
		 * saved call. Keep the original row extents for conversion. */
		/* A narrow tail below a wide strip may continue for many rows.
		 * Keep it separate until both heights are known. */
		int width = right - left;
		int previous = r->right - r->left;
		if (width >= previous / 2 && previous >= width / 2 &&
		    fb_hDamageCost(*r, next) <= 256) {
			*r = fb_hDamageUnion(*r, next);
			return;
		}
	}
	if (list->count == FB_DAMAGE_LIMIT)
		fb_hDamageMakeRoom(list, next);
	else
		list->rect[list->count++] = next;
}

/* When a large transfer is already pending, a few more rows may cost
 * less than several calls to the window system. Walk back from the last
 * band since the overflow path often leaves the largest rectangle there.
 * Spend at most one eighth of the planned area on this final pass. Each
 * term is divided first to keep the sum safe for eight maximum-size areas. */
static inline void fb_hDamageCompact(FB_DAMAGE *list)
{
	int i;
	if (list->count < 2)
		return;
	int64_t budget = 0;
	for (i = 0; i < list->count; ++i)
		budget += fb_hDamageArea(list->rect[i]) / 8;

	int end = list->count - 1;
	for (i = end - 1; i >= 0; --i) {
		FB_DAMAGE_RECT a = list->rect[i];
		FB_DAMAGE_RECT b = list->rect[end];
		int64_t cost = fb_hDamageCost(a, b);
		if (cost <= budget && a.left < b.right && b.left < a.right) {
			list->rect[end] = fb_hDamageUnion(a, b);
			if (cost > 0)
				budget -= cost;
		} else {
			list->rect[--end] = a;
		}
	}
	if (end > 0) {
		list->count -= end;
		memmove(list->rect, list->rect + end, (size_t)list->count * sizeof(list->rect[0]));
	}
}

/* Long equal runs are costly in UnixLib, OpenBSD and Haiku x86 memcmp.
 * Most of a SCREENUNLOCK comparison is equal, so compare four native
 * words per iteration. Only equality matters. Leave misaligned and
 * trailing bytes to libc. Never read pitch padding or past a row. */
static inline int fb_hDamageEqual(const unsigned char *a, const unsigned char *b,
                                  size_t bytes)
{
#if defined(HOST_RISCOS) || defined(HOST_OPENBSD) || (defined(HOST_HAIKU) && defined(HOST_X86))
	typedef uint32_t FB_DAMAGE_WORD __attribute__((__may_alias__));
	if ((((uintptr_t)a | (uintptr_t)b) & 3u) == 0) {
		const FB_DAMAGE_WORD *left = (const FB_DAMAGE_WORD *)__builtin_assume_aligned(a, 4);
		const FB_DAMAGE_WORD *right = (const FB_DAMAGE_WORD *)__builtin_assume_aligned(b, 4);
		while (bytes >= 16) {
			if (left[0] != right[0] || left[1] != right[1] ||
			    left[2] != right[2] || left[3] != right[3])
				return 0;
			left += 4;
			right += 4;
			bytes -= 16;
		}
		return !bytes || !memcmp(left, right, bytes);
	}
#endif
	return !memcmp(a, b, bytes);
}

/* A moving sprite can leave hundreds of unchanged pixels on either
 * side. Compare fixed-size blocks so the compiler can use wide loads,
 * then round the differing byte range out to complete pixels. No load
 * crosses a row boundary, including for packed three-byte pixels. */
static inline FB_DAMAGE_ROW fb_hDamageTrim(const unsigned char *src,
                                         const unsigned char *dst,
                                         size_t bytes, size_t bpp)
{
	size_t left = 0, right = bytes;
	/* Skip long runs two cache lines at a time, then vector-size runs. */
	while (right - left >= 128 && fb_hDamageEqual(src + left, dst + left, 128))
		left += 128;
	while (right - left >= 16 && fb_hDamageEqual(src + left, dst + left, 16))
		left += 16;
	while (left < right && src[left] == dst[left])
		++left;
	while (right - left >= 128 && fb_hDamageEqual(src + right - 128, dst + right - 128, 128))
		right -= 128;
	while (right - left >= 16 && fb_hDamageEqual(src + right - 16, dst + right - 16, 16))
		right -= 16;
	while (right > left && src[right - 1] == dst[right - 1])
		--right;
	FB_DAMAGE_ROW row = { (int)(left / bpp), (int)((right + bpp - 1) / bpp) };
	return row;
}

/* Two distant changes often share a scanline. Look for one clean gap
 * through the midpoint, never more than two spans per row. Both outer
 * pixels differ, so each half has at least one changed byte. Rounding
 * done by fb_hDamageTrim keeps partial pixel changes on the correct side. */
static inline FB_DAMAGE_ROW fb_hDamageGap(const unsigned char *src,
                                         const unsigned char *dst,
                                         FB_DAMAGE_ROW row, size_t bpp)
{
	int mid = row.left + (row.right - row.left) / 2;
	size_t start = (size_t)row.left * bpp;
	size_t center = (size_t)mid * bpp;
	size_t end = (size_t)row.right * bpp;
	FB_DAMAGE_ROW gap = { mid, mid };
	if (mid > row.left && mid < row.right && fb_hDamageEqual(src + center, dst + center, bpp)) {
		FB_DAMAGE_ROW a = fb_hDamageTrim(src + start, dst + start, center - start, bpp);
		FB_DAMAGE_ROW b = fb_hDamageTrim(src + center, dst + center, end - center, bpp);
		gap.left = row.left + a.right;
		gap.right = mid + b.left;
	}
	return gap;
}

#endif
/* end of fb_gfx_regions.h */
