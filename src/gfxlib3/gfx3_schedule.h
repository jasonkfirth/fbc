/*
 * FreeBASIC gfxlib3: gfx3_schedule.h
 * Purpose: Share dependency scheduling and disjoint draw admission.
 * Responsibilities: Describe the producer and shader dispatch contracts.
 * This file intentionally does NOT contain queue or GPU state.
 */

#ifndef FB_GFX3_SCHEDULE_H
#define FB_GFX3_SCHEDULE_H

#include "gfx3_protocol.h"

/* Only the producer may reorder these unsubmitted, privately owned records. */
void fb_gfx3_schedule_commands(FB_GFX3_COMMAND **commands, size_t count);
void fb_gfx3_schedule_blits(FB_GFX3_BLIT_COMMAND *output,
	const FB_GFX3_BLIT_COMMAND *input, uint32_t count);

/*
	Streaming proof for row-major tile maps and text. Within a band, every
	box starts to the right of its predecessors. A new band must start below
	the deepest box in the old one. The top may vary within a band, but must
	never reach into a previous one. All bounds are inclusive.

	Start with a zeroed record. After the first rejection the caller must use
	ordered replay for the batch. A rejection need not mean actual overlap.
*/
typedef struct FB_GFX3_DRAW_BAND {
	int32_t top;
	int32_t bottom;
	int32_t right;
	int started;
} FB_GFX3_DRAW_BAND;

static inline int fb_gfx3_band_add(FB_GFX3_DRAW_BAND *band,
	int32_t left, int32_t top, int32_t right, int32_t bottom)
{
	if ((left > right) || (top > bottom))
		return FALSE;
	if (!band->started || (top > band->bottom)) {
		band->top = top;
		band->bottom = bottom;
		band->started = TRUE;
	} else {
		if ((top < band->top) || (left <= band->right))
			return FALSE;
		if (bottom > band->bottom)
			band->bottom = bottom;
	}
	band->right = right;
	return TRUE;
}

int fb_gfx3_glyphs_disjoint(const FB_GFX3_GLYPH *glyphs, uint32_t count);

#endif

/* end of gfx3_schedule.h */
