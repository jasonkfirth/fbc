/*
 * FreeBASIC gfxlib2: gfx_android_pacing.h
 * Choose between damage tracking and direct full-window posts.
 * The Android display mutex protects one history per screen. The driver
 * supplies monotonic timestamps and owns the buffers and window locks.
 */
#ifndef FB_ANDROID_PACING_H
#define FB_ANDROID_PACING_H

typedef struct FB_ANDROID_POST_COST {
	uint64_t full;
	int calibrated;
	unsigned slow;
	unsigned direct;
} FB_ANDROID_POST_COST;

/* Suppress isolated scheduler stalls. After three costly updates, use a
 * short run of direct posts, then try tracking again for a quieter scene.
 * Counting posts rather than timer ticks avoids waking an idle application. */
#define FB_ANDROID_SLOW_COUNT 3
#define FB_ANDROID_DIRECT_COUNT 24

static void android_record_full(FB_ANDROID_POST_COST *cost, uint64_t elapsed)
{
	cost->slow = 0;
	if (!elapsed)
	{
		/* Losing the clock must not leave direct mode latched. */
		cost->direct = 0;
		return;
	}
	/* During a direct run, replace the estimate from the previous scene.
	 * Thereafter smooth the cost with a weight of 1/4 for each new post. */
	if (!cost->full || cost->direct == FB_ANDROID_DIRECT_COUNT)
		cost->full = elapsed;
	else if (elapsed > cost->full)
		cost->full += (elapsed - cost->full) / 4;
	else
		cost->full -= (cost->full - elapsed) / 4;
	if (cost->direct)
		--cost->direct;
}

static void android_record_damage(FB_ANDROID_POST_COST *cost, uint64_t elapsed, int full)
{
	/* If the whole window must be regenerated, the scan was extra work.
	 * Otherwise allow 12.5% timing noise around the measured full cost. */
	if (full || (cost->full && elapsed > cost->full && elapsed - cost->full > cost->full / 8))
	{
		if (++cost->slow >= FB_ANDROID_SLOW_COUNT)
		{
			cost->direct = FB_ANDROID_DIRECT_COUNT;
			cost->slow = 0;
		}
	}
	else
		cost->slow = 0;
}

#endif
/* end of gfx_android_pacing.h */
