/*
 * FreeBASIC gfxlib2: fb_gfx_damage.h
 * Track changed source pixels under the same driver lock as the dirty bytes.
 * Drawing supplies clipped spans. Page writers can supply whole rows, which
 * a presenter may refine against a saved page. Native transfers, scaling and
 * buffer ownership stay in the platform driver.
 */
#ifndef FB_GFX_DAMAGE_H
#define FB_GFX_DAMAGE_H

#include <stdlib.h>
#include <string.h>
#include <stdint.h>

/* Zero still means clean. TRUE and all unrecognized values force the row,
 * including after exposure, palette changes and software cursor movement.
 * The two private tags also test nonzero in existing blitters. */
#define FB_DAMAGE_SPAN 2
#define FB_DAMAGE_CHECK 3

#include "fb_gfx_regions.h"

typedef struct FB_DAMAGE_STATE {
	FB_DAMAGE_ROW *rows;
	unsigned char *previous;
	int valid, slow, direct, sampled;
	double started, full;
} FB_DAMAGE_STATE;

/* Mode and resize transactions call this only after the new dimensions
 * are committed. Storage is optional, including on memory-limited ports. */
static inline void fb_hDamageFree(FBGFX *g)
{
	if (g->damage) {
		free(g->damage->previous);
		free(g->damage->rows);
		free(g->damage);
		g->damage = NULL;
	}
}

static inline void fb_hDamageInit(FBGFX *g)
{
	fb_hDamageFree(g);
#if !defined(HOST_ANDROID) && !defined(HOST_NUTTX)
	if (g->h <= 0 || (size_t)g->h > SIZE_MAX / sizeof(FB_DAMAGE_ROW))
		return;
	g->damage = (FB_DAMAGE_STATE *)calloc(1, sizeof(FB_DAMAGE_STATE));
	if (g->damage) {
		g->damage->rows = (FB_DAMAGE_ROW *)calloc((size_t)g->h, sizeof(FB_DAMAGE_ROW));
		if (!g->damage->rows)
			fb_hDamageFree(g);
	}
#endif
}

/* The caller has already clipped the operation and selected the visible
 * page. An overlapping narrow draw must never shrink an earlier update. */
static inline void fb_hDamageMark(FBGFX *g, int x, int y, size_t width, size_t height)
{
	if (!g->dirty || y < 0 || y >= g->h || !height)
		return;
	if (height > (size_t)(g->h - y))
		height = (size_t)(g->h - y);
	if (!g->damage) {
		memset(g->dirty + y, TRUE, height);
		return;
	}
	int whole = x < 0 || x >= g->w || !width || width >= (size_t)g->w ||
	            width > (size_t)(g->w - x);
	int end = y + (int)height;
	for (; y < end; ++y) {
		char flag = g->dirty[y];
		if (flag && flag != FB_DAMAGE_SPAN)
			continue;
		if (whole) {
			g->dirty[y] = FB_DAMAGE_CHECK;
		} else {
			FB_DAMAGE_ROW *row = &g->damage->rows[y];
			int right = x + (int)width;
			if (!flag || x < row->left) row->left = x;
			if (!flag || right > row->right) row->right = right;
			g->dirty[y] = FB_DAMAGE_SPAN;
		}
	}
}

/* DOS uses the row bounds in an interrupt. Keep this leaf inline so all
 * executable code remains in the driver's locked update range. */
#if defined(__DJGPP__)
__attribute__((always_inline))
#endif
static inline FB_DAMAGE_ROW fb_hDamageRow(const FBGFX *g, int y, int width)
{
	FB_DAMAGE_ROW row = { 0, width };
	if (g->damage && g->dirty && y >= 0 && y < g->h && g->dirty[y] == FB_DAMAGE_SPAN) {
		row = g->damage->rows[y];
		if (row.left > width) row.left = width;
		if (row.right > width) row.right = width;
	}
	return row;
}

/* Accumulate changes separately for every rotating scanout buffer. A
 * buffer can be several presents behind the current application page. */
static inline void fb_hDamageAccumulate(FB_DAMAGE *pending, int slots, FB_DAMAGE_RECT r)
{
	int i;
	for (i = 0; i < slots; ++i)
		fb_hDamageAdd(&pending[i], r.left, r.top, r.right, r.bottom);
}

/* Invert nearest-neighbour sampling floor(destination * source / output).
 * Rounding both edges up excludes source pixels that are never displayed. */
static inline int fb_hDamageEdge(int edge, int source, int output)
{
	if (edge <= 0 || source <= 0 || output <= 0)
		return 0;
	if (edge >= source)
		return output;
	return (int)(((int64_t)edge * output + source - 1) / source);
}

/* The shared blitters repeat rows in modes 2 and 8. Console scalers
 * sample the first copy, but the staging allocation must hold all copies. */
static inline size_t fb_hDamageStagingPixels(const FBGFX *g)
{
	if (g->w <= 0 || g->h <= 0 || g->scanline_size <= 0 ||
	    (size_t)g->w > SIZE_MAX / sizeof(uint32_t) / (size_t)g->h / (size_t)g->scanline_size)
		return 0;
	return (size_t)g->w * (size_t)g->h * (size_t)g->scanline_size;
}

/* Only automatic presenters may skip a swap. A manual FLIP can also
 * present graphics drawn by the application outside gfxlib. */
static inline int fb_hDamagePending(const FBGFX *g)
{
	int y;
	if (!g->dirty)
		return TRUE;
	for (y = 0; y < g->h; ++y)
		if (g->dirty[y])
			return TRUE;
	return FALSE;
}

/* Coarse callers such as SCREENUNLOCK may mark a page just to move a
 * caret. Allocate a comparison image only on demand. Never read VRAM. */
static inline int fb_hDamageBegin(FBGFX *g, FB_DAMAGE *list)
{
	FB_DAMAGE_STATE *state = g->damage;
	int y, broad = 0;
	size_t covered = 0;
	size_t bytes = 0;
	list->count = 0;
	if (g->w <= 0 || g->h <= 0)
		return 0;
	if (!g->dirty) {
		fb_hDamageAdd(list, 0, 0, g->w, g->h);
		return 1;
	}
	if (state) {
		state->started = 0;
		broad = memchr(g->dirty, FB_DAMAGE_CHECK, (size_t)g->h) != NULL;
		if (g->framebuffer && g->bpp > 0 && g->bpp <= 4 &&
		    g->pitch > 0 && g->w <= g->pitch / g->bpp &&
		    (size_t)g->pitch <= SIZE_MAX / (size_t)g->h)
			bytes = (size_t)g->w * (size_t)g->bpp;
		if (state->direct || !bytes) {
			if (state->direct && broad) --state->direct;
			state->valid = 0;
		} else if (broad && !state->valid) {
			/* Limit optional storage to 8 MiB per screen. */
			if (!state->previous && bytes <= (8u * 1024u * 1024u) / (size_t)g->h)
				state->previous = (unsigned char *)malloc(bytes * (size_t)g->h);
			if (state->previous) {
				if (bytes == (size_t)g->pitch) {
					memcpy(state->previous, g->framebuffer, bytes * (size_t)g->h);
				} else {
					for (y = 0; y < g->h; ++y)
						memcpy(state->previous + (size_t)y * bytes,
						       g->framebuffer + (size_t)y * (size_t)g->pitch, bytes);
				}
				state->valid = 1;
				state->sampled = 0;
				state->full = 0;
			}
		}
		if (broad && state->valid)
			state->started = fb_Timer();
	}

	for (y = 0; y < g->h; ++y) {
		if (!g->dirty[y])
			continue;
		FB_DAMAGE_ROW row = fb_hDamageRow(g, y, g->w);
		/* The initial snapshot already contains every marked span. */
		if (state && state->valid && state->sampled) {
			const unsigned char *src = g->framebuffer + (size_t)y * (size_t)g->pitch;
			unsigned char *dst = state->previous + (size_t)y * bytes;
			size_t bpp = (size_t)g->bpp;
			if (g->dirty[y] == FB_DAMAGE_CHECK) {
				if (fb_hDamageEqual(src, dst, bytes)) {
					g->dirty[y] = 0;
					continue;
				}
				row = fb_hDamageTrim(src, dst, bytes, bpp);
				state->rows[y] = row;
				g->dirty[y] = FB_DAMAGE_SPAN;

				/* Keep one conservative extent for legacy blitters. A second
				 * native transfer must save at least 64 pixels and half the
				 * row span to justify its cost on a busy display. */
				int width = row.right - row.left;
				if (width >= 128) {
					FB_DAMAGE_ROW gap = fb_hDamageGap(src, dst, row, bpp);
					if (gap.right - gap.left >= width / 2) {
						fb_hDamageAdd(list, row.left, y, gap.left, y + 1);
						size_t length = (size_t)(gap.left - row.left);
						memcpy(dst + (size_t)row.left * bpp,
						       src + (size_t)row.left * bpp, length * bpp);
						covered += length;
						row.left = gap.right;
					}
				}
			}
			memcpy(dst + (size_t)row.left * bpp, src + (size_t)row.left * bpp,
			       (size_t)(row.right - row.left) * bpp);
		}
		covered += (size_t)(row.right - row.left);
		fb_hDamageAdd(list, row.left, y, row.right, y + 1);
	}
	/* A slow callback can reflect scheduling or compositor latency.
	 * Require at least half a page of work before counting that cost
	 * against the comparison path. Sparse frames break the streak. */
	if (state && broad && state->valid &&
	    covered < ((size_t)g->w * (size_t)g->h + 1) / 2) {
		state->started = 0;
		state->slow = 0;
	}
	fb_hDamageCompact(list);
	return list->count;
}

/* A failed transfer can leave the destination partially updated. Force
 * reconstruction even if the application submits identical pixels next. */
static inline void fb_hDamageEnd(FBGFX *g, int success)
{
	FB_DAMAGE_STATE *state = g->damage;
	if (g->dirty)
		memset(g->dirty, success ? 0 : TRUE, (size_t)g->h);
	if (!state)
		return;
	if (!success) {
		state->valid = 0;
		return;
	}
	if (state->valid) state->sampled = 1;
	if (state->started > 0) {
		double elapsed = fb_Timer() - state->started;
		/* Ignore clock wrap and suspend. Three slow updates buy 24
		 * comparison-free submissions, as on the Android driver. */
		if (elapsed > 0 && elapsed < 1) {
			if (state->full <= 0)
				state->full = elapsed;
			if (elapsed > state->full * 1.125) {
				if (++state->slow >= 3) {
					state->direct = 24;
					state->slow = 0;
				}
			} else
				state->slow = 0;
		}
	}
}

#endif
/* end of fb_gfx_damage.h */
