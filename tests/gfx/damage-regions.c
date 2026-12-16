/*
 * FreeBASIC gfxlib2: tests/gfx/damage-regions.c
 * Check clipped spans, animation fallback and unsynchronized buffer reuse.
 * Uses the production planner with a deterministic clock. Native window
 * creation and actual device timings belong to platform tests.
 */
#include "../../src/gfxlib2/fb_gfx.h"
#include <assert.h>
#include <limits.h>
#include <stdio.h>

enum { WIDTH = 79, HEIGHT = 51, SLOTS = 3 };

/* Each test advances this clock explicitly while the mock driver owns the page. */
static double seconds = 1.0;
FBCALL double fb_Timer(void)
{
	return seconds;
}

static void finish(FBGFX *g, double elapsed)
{
	seconds += elapsed;
	fb_hDamageEnd(g, TRUE);
}

/* Exercise byte differences on both sides of the vector and block
 * boundaries, including changes within a packed pixel. */
static void test_trim(void)
{
	unsigned char reference[WIDTH * 4] = { 0 };
	unsigned char pixels[WIDTH * 4] = { 0 };
	for (size_t bpp = 1; bpp <= 4; ++bpp) {
		size_t bytes = WIDTH * bpp;
		for (size_t first = 0; first < bytes; ++first) {
			for (size_t last = first; last < bytes; ++last) {
				pixels[first] = pixels[last] = 1;
				FB_DAMAGE_ROW row = fb_hDamageTrim(pixels, reference, bytes, bpp);
				assert(row.left == (int)(first / bpp));
				assert(row.right == (int)(last / bpp) + 1);
				pixels[first] = pixels[last] = 0;
			}
		}
	}
}

static void test_bands(void)
{
	FB_DAMAGE list = { 0 };
	/* Ragged text edges can share a transfer. The distant caret must
	 * remain independent of the text even when the list fills up. */
	for (int y = 0; y < 12; ++y)
		fb_hDamageAdd(&list, 30 + y % 2, y, 220, y + 1);
	assert(list.count == 1);
	assert(list.rect[0].left == 30 && list.rect[0].bottom == 12);
	for (int i = 0; i < FB_DAMAGE_LIMIT; ++i)
		fb_hDamageAdd(&list, 900, 600 + i * 3, 901, 601 + i * 3);
	assert(list.count == FB_DAMAGE_LIMIT);
	assert(list.rect[0].right == 220 && list.rect[0].bottom == 12);
	for (int i = 1; i < list.count; ++i)
		assert(list.rect[i].left == 900);

	/* A small gap inside a large band fits the final pass budget.
	 * A short strip at the other end of the page does not. */
	list.count = 0;
	fb_hDamageAdd(&list, 0, 0, 512, 5);
	fb_hDamageAdd(&list, 0, 10, 512, 110);
	fb_hDamageAdd(&list, 0, 300, 512, 301);
	fb_hDamageCompact(&list);
	assert(list.count == 2);
	assert(list.rect[0].top == 0 && list.rect[0].bottom == 110);
	assert(list.rect[1].top == 300);

	/* A pending page repair already covers later smaller writes. */
	list.count = 0;
	fb_hDamageAdd(&list, 0, 0, INT_MAX, INT_MAX);
	fb_hDamageAdd(&list, 8, 4, 32, 24);
	assert(list.count == 1);
	assert(fb_hDamageCost(list.rect[0], list.rect[0]) ==
	       -(int64_t)INT_MAX * INT_MAX);
}

static void test_columns(int bpp)
{
	enum { W = 640, H = 12 };
	char dirty[H] = { 0 };
	unsigned char page[H * (W * 4 + 3)] = { 0 };
	FBGFX g = { 0 };
	FB_DAMAGE list;
	g.w = W;
	g.h = H;
	g.bpp = bpp;
	g.pitch = W * bpp + 3;
	g.framebuffer = page;
	g.dirty = dirty;
	fb_hDamageInit(&g);
	fb_hDamageMark(&g, 0, 0, W, H);
	assert(fb_hDamageBegin(&g, &list) == 1);
	finish(&g, 0.01);

	/* Two narrow objects on the same rows, with only the last byte
	 * of the right pixel changed. Padding is never part of a gap. */
	for (int y = 0; y < H; ++y) {
		page[y * g.pitch] = 1;
		page[y * g.pitch + W * bpp - 1] = 2;
	}
	fb_hDamageMark(&g, 0, 0, W, H);
	assert(fb_hDamageBegin(&g, &list) == 2);
	assert(list.rect[0].left == 0 && list.rect[0].right == 1);
	assert(list.rect[1].left == W - 1 && list.rect[1].right == W);
	assert(list.rect[0].bottom == H && list.rect[1].bottom == H);
	assert(fb_hDamageRow(&g, 0, W).right == W);
	finish(&g, 0.001);
	fb_hDamageMark(&g, 0, 0, W, H);
	assert(!fb_hDamageBegin(&g, &list));
	finish(&g, 0.001);

	/* Native exposure must repaint the clean middle as well. */
	memset(dirty, TRUE, H);
	assert(fb_hDamageBegin(&g, &list) == 1);
	assert(list.rect[0].left == 0 && list.rect[0].right == W);
	finish(&g, 0.001);
	fb_hDamageFree(&g);
}

static void test_bounds(FBGFX *g)
{
	FB_DAMAGE list;
	fb_hDamageMark(g, 31, 3, 7, 4);
	fb_hDamageMark(g, 6, 3, 3, 4);
	fb_hDamageMark(g, 40, 48, 10, 3);
	assert(fb_hDamageBegin(g, &list) == 2);
	assert(list.rect[0].left == 6 && list.rect[0].right == 38);
	assert(list.rect[0].top == 3 && list.rect[0].bottom == 7);
	assert(list.rect[1].top == 48 && list.rect[1].bottom == HEIGHT);
	finish(g, 0.001);

	/* A repaint request wins over both an earlier and a later narrow draw. */
	fb_hDamageMark(g, 4, 8, 1, 1);
	g->dirty[8] = TRUE;
	fb_hDamageMark(g, 21, 8, 1, 1);
	assert(fb_hDamageBegin(g, &list) == 1);
	assert(list.rect[0].left == 0 && list.rect[0].right == WIDTH);
	finish(g, 0.001);
}

static void test_page(FBGFX *g)
{
	FB_DAMAGE list;
	fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
	assert(fb_hDamageBegin(g, &list) == 1);
	finish(g, 0.01);
	fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
	assert(!fb_hDamageBegin(g, &list));
	finish(g, 0.001);

	/* A partial failure must restore the entire image on the retry. */
	g->framebuffer[5 * g->pitch + 9 * g->bpp]++;
	fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
	assert(fb_hDamageBegin(g, &list) == 1);
	assert(list.rect[0].left == 9 && list.rect[0].right == 10);
	assert(list.rect[0].top == 5 && list.rect[0].bottom == 6);
	fb_hDamageEnd(g, FALSE);
	assert(fb_hDamageBegin(g, &list) == 1);
	assert(list.rect[0].right == WIDTH && list.rect[0].bottom == HEIGHT);
	finish(g, 0.01);

	for (int frame = 0; frame < 4; ++frame) {
		g->framebuffer[0]++;
		fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
		assert(fb_hDamageBegin(g, &list));
		finish(g, frame ? 0.03 : 0.01);
	}
	assert(!g->damage->direct);
	/* Only sustained expensive, dense presentations justify bypassing
	 * the comparison. Each frame below replaces every source pixel. */
	for (int frame = 0; frame < 4; ++frame) {
		for (int y = 0; y < HEIGHT; ++y)
			memset(g->framebuffer + y * g->pitch, frame + 1, WIDTH * g->bpp);
		fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
		assert(fb_hDamageBegin(g, &list));
		finish(g, frame ? 0.03 : 0.01);
	}
	assert(g->damage->direct == 24);
	for (int frame = 0; frame < 25; ++frame) {
		fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
		assert(fb_hDamageBegin(g, &list));
		finish(g, 0.01);
	}
	fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
	assert(!fb_hDamageBegin(g, &list));
	finish(g, 0.001);
}

static void test_rotation(FBGFX *g)
{
	FB_DAMAGE pending[SLOTS] = { 0 };
	size_t bytes = (size_t)g->pitch * HEIGHT;
	unsigned char *pages = (unsigned char *)calloc(SLOTS, bytes);
	assert(pages);
	for (int frame = 0; frame < 500; ++frame) {
		FB_DAMAGE list;
		int slot = frame % SLOTS;
		unsigned char *page = pages + (size_t)slot * bytes;
		/* The initial contents of each scanout buffer are unknown. */
		if (frame == 0)
			memset(g->dirty, TRUE, HEIGHT);
		for (int k = 0; k < (frame % 31) + 1; ++k) {
			int x = rand() % WIDTH, y = rand() % HEIGHT;
			g->framebuffer[y * g->pitch + x * g->bpp]++;
			fb_hDamageMark(g, x, y, 1, 1);
		}
		if (frame % 5 == 0)
			fb_hDamageMark(g, 0, 0, WIDTH, HEIGHT);
		fb_hDamageBegin(g, &list);
		assert(list.count <= FB_DAMAGE_LIMIT);
		for (int i = 0; i < list.count; ++i)
			fb_hDamageAccumulate(pending, SLOTS, list.rect[i]);
		for (int i = 0; i < pending[slot].count; ++i) {
			FB_DAMAGE_RECT r = pending[slot].rect[i];
			assert(r.left >= 0 && r.right <= WIDTH && r.top >= 0 && r.bottom <= HEIGHT);
			for (int y = r.top; y < r.bottom; ++y) {
				int offset = y * g->pitch + r.left * g->bpp;
				memcpy(page + offset, g->framebuffer + offset,
				       (size_t)(r.right - r.left) * (size_t)g->bpp);
			}
		}
		pending[slot].count = 0;
		assert(!memcmp(page, g->framebuffer, bytes));
		finish(g, 0.001);
	}
	free(pages);
}

int main(void)
{
	FBGFX g = { 0 };
	char dirty[HEIGHT] = { 0 };
	test_trim();
	test_bands();
	g.dirty = dirty;
	g.w = WIDTH;
	g.h = HEIGHT;
	for (int bpp = 1; bpp <= 4; ++bpp) {
		test_columns(bpp);
		g.bpp = bpp;
		g.pitch = WIDTH * bpp + 3;
		g.framebuffer = (unsigned char *)calloc(HEIGHT, (size_t)g.pitch);
		assert(g.framebuffer);
		fb_hDamageInit(&g);
		assert(g.damage);
		g.scanline_size = 2;
		assert(fb_hDamageStagingPixels(&g) == 2 * WIDTH * HEIGHT);
		g.scanline_size = 1;
		test_bounds(&g);
		test_page(&g);
		test_rotation(&g);
		fb_hDamageFree(&g);
		free(g.framebuffer);
	}
	for (int out = 1; out < 200; ++out)
		for (int x = 0; x < out; ++x) {
			int sampled = x * WIDTH / out;
			assert(fb_hDamageEdge(sampled, WIDTH, out) <= x);
			assert(fb_hDamageEdge(sampled + 1, WIDTH, out) > x);
		}
	puts("DAMAGE_REGIONS_PASS");
	return 0;
}

/* end of damage-regions.c */
