/*
 * FreeBASIC Android graphics tests
 * File: dirty-rect.c
 * Check retained images, changed rectangles and the decision to bypass
 * comparisons. Native window behavior and timing are tested in the APK.
 */
#include <assert.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

/* Mirror the native window header so the detector can run on the host. */
typedef struct { int32_t left, top, right, bottom; } ARect;
#include "../../src/gfxlib2/drivers/android/gfx_android_damage.h"
#include "../../src/gfxlib2/drivers/android/gfx_android_pacing.h"

enum { WIDTH = 97, HEIGHT = 53, PITCH = WIDTH * 4 + 7 };

static int contains(ARect r, int x, int y)
{
	return x >= r.left && x < r.right && y >= r.top && y < r.bottom;
}

static void check_frame(unsigned char *saved, const unsigned char *source)
{
	unsigned char before[HEIGHT * WIDTH * 4];
	FB_ANDROID_DAMAGE damage;
	int changed = 0;

	memcpy(before, saved, sizeof(before));
	int posted = android_find_damage(saved, source, PITCH, WIDTH, HEIGHT, NULL, &damage);
	assert(damage.count >= 0 && damage.count <= FB_ANDROID_MAX_RECTS);
	for (int y = 0; y < HEIGHT; ++y)
	{
		int row = y * WIDTH * 4;
		assert(!memcmp(saved + row, source + y * PITCH, WIDTH * 4));
		for (int x = 0; x < WIDTH; ++x)
		{
			int offset = row + x * 4;
			if (!memcmp(before + offset, saved + offset, 4))
				continue;
			int covered = 0;
			changed = 1;
			assert(contains(damage.bounds, x, y));
			for (int i = 0; i < damage.count; ++i)
				covered |= contains(damage.rects[i], x, y);
			assert(covered);
		}
	}
	assert(posted == changed);
}

static void check_downsampling(void)
{
	/* The odd pitch leaves the last sampled pixel unaligned. A factor of
	 * three includes the trailing partial groups at x=6 and y=3. */
	enum { STRIDE = 29 };
	unsigned char source[4 * STRIDE] = { 0 };
	uint32_t saved[6];
	ARect area;

	assert(android_sample_damage(saved, source, STRIDE, 3, 2, 3, 1, NULL, 0, &area));
	assert(area.left == 0 && area.top == 0 && area.right == 3 && area.bottom == 2);
	assert(saved[5] == 0xff000000u);

	/* Changes between sampled pixels and changes to the ignored alpha
	 * byte must not cause a post. */
	source[4] = 1;
	source[STRIDE] = 1;
	source[3] = 1;
	assert(!android_sample_damage(saved, source, STRIDE, 3, 2, 3, 1, NULL, 1, &area));

	char rows[] = { 0, 0, 0, 1 };
	source[3 * STRIDE + 24] = 17;
	assert(android_sample_damage(saved, source, STRIDE, 3, 2, 3, 1, rows, 1, &area));
	assert(area.left == 2 && area.top == 1 && area.right == 3 && area.bottom == 2);
	assert(saved[5] == 0xff110000u);

	/* OSMesa supplies RGBA, so its first byte is already red. */
	assert(android_sample_damage(saved, source, STRIDE, 3, 2, 3, 0, NULL, 0, &area));
	assert(saved[5] == 0xff000011u);
	assert(!android_sample_damage(saved, source, STRIDE, 3, 2, 3, 0, NULL, 1, &area));
}

static void check_post_cost(void)
{
	FB_ANDROID_POST_COST cost = { 0 };
	android_record_full(&cost, 800);
	android_record_damage(&cost, 2000, 0);
	android_record_damage(&cost, 900, 0);
	assert(!cost.slow && !cost.direct);

	for (unsigned i = 0; i < FB_ANDROID_SLOW_COUNT; ++i)
	{
		assert(!cost.direct);
		android_record_damage(&cost, 901, 0);
	}
	assert(cost.direct == FB_ANDROID_DIRECT_COUNT);
	for (unsigned i = 0; i < FB_ANDROID_DIRECT_COUNT; ++i)
		android_record_full(&cost, 600);
	assert(!cost.direct && cost.full == 600);
	android_record_damage(&cost, 50, 0);
	assert(!cost.slow);
	for (unsigned i = 0; i < FB_ANDROID_SLOW_COUNT; ++i)
		android_record_damage(&cost, 400, 1);
	assert(cost.direct == FB_ANDROID_DIRECT_COUNT);
	android_record_full(&cost, 0);
	assert(!cost.direct);
}

int main(void)
{
	check_downsampling();
	check_post_cost();

	unsigned char saved[HEIGHT * WIDTH * 4] = { 0 };
	unsigned char source[HEIGHT * PITCH] = { 0 };
	FB_ANDROID_DAMAGE damage;

	/* Split objects on the same scanlines as well as opposite corners. */
	for (int y = 0; y < HEIGHT; ++y)
	{
		source[y * PITCH] = 1;
		source[y * PITCH + WIDTH * 4 - 1] = 2;
	}
	assert(android_find_damage(saved, source, PITCH, WIDTH, HEIGHT, NULL, &damage));
	assert(damage.count == 2 && android_sparse_damage(&damage));
	assert(damage.rects[0].right == 1 && damage.rects[1].left == WIDTH - 1);

	/* A marked row must remain sufficient for narrow primitives. The
	 * next direct page update must also discover unmarked changes. */
	char rows[HEIGHT] = { 0 };
	rows[3] = 1;
	source[3 * PITCH + 4]++;
	source[5 * PITCH + 12]++;
	assert(android_find_damage(saved, source, PITCH, WIDTH, HEIGHT, rows, &damage));
	assert(damage.bounds.left == 1 && damage.bounds.right == 2);
	assert(damage.bounds.top == 3 && damage.bounds.bottom == 4);
	check_frame(saved, source);

	/* Exercise unaligned rows, clean frames and list overflow. Changing
	 * pitch padding alone must never trigger a post. */
	srand(1);
	for (int frame = 0; frame < 500; ++frame)
	{
		source[PITCH - 1]++;
		for (int i = 0; i < frame % 67; ++i)
			source[rand() % sizeof(source)] ^= 1;
		check_frame(saved, source);
	}
	return 0;
}

/* end of dirty-rect.c */
