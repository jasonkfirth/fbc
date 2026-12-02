/*
    Project: FreeBASIC gfxlib3
    --------------------------

    File: gfx3_ellipse.h

    Purpose:

        Walk gfxlib2's midpoint ellipse and emit clipped horizontal spans.

    Responsibilities:

        - preserve the order of writes, including repeated outline endpoints
        - keep midpoint arithmetic exact for the accepted radius range

    This file intentionally does NOT contain:

        - surface storage, blending, or GPU submission
*/

#ifndef FB_GFX3_ELLIPSE_H
#define FB_GFX3_ELLIPSE_H

#include "gfx3_protocol.h"

typedef int (*FB_GFX3_ELLIPSE_SPAN)(void *context, int32_t y,
	int32_t first, int32_t last);

static inline int fb_gfx3_ellipse_scanline(const FB_GFX3_RECT *clip,
	FB_GFX3_ELLIPSE_SPAN emit, void *context, int64_t y,
	int64_t x1, int64_t x2, int filled)
{
	int result;

	if ((y < clip->y1) || (y > clip->y2))
		return FB_GFX3_OK;
	if (filled) {
		if (x1 < clip->x1)
			x1 = clip->x1;
		if (x2 > clip->x2)
			x2 = clip->x2;
		if (x1 > x2)
			return FB_GFX3_OK;
		return emit(context, (int32_t)y, (int32_t)x1, (int32_t)x2);
	}
	if ((x1 >= clip->x1) && (x1 <= clip->x2)) {
		result = emit(context, (int32_t)y, (int32_t)x1, (int32_t)x1);
		if (result != FB_GFX3_OK)
			return result;
	}
	/* Even coincident endpoints are separate writes with alpha blending. */
	if ((x2 >= clip->x1) && (x2 <= clip->x2))
		return emit(context, (int32_t)y, (int32_t)x2, (int32_t)x2);
	return FB_GFX3_OK;
}

/* Callers validate radii in [0, 32767] as required by the ellipse command. */
static inline int fb_gfx3_ellipse_walk(const FB_GFX3_RECT *clip,
	int32_t center_x, int32_t center_y, float radius_x, float radius_y,
	int filled, FB_GFX3_ELLIPSE_SPAN emit, void *context)
{
	/* Match the shader's float seeding. Wide coordinates stay safe when a
	   center is near an integer limit and only its clipped spans are drawn. */
	int64_t x1 = (int64_t)((float)center_x - radius_x);
	int64_t x2 = (int64_t)((float)center_x + radius_x);
	int64_t y1 = center_y;
	int64_t y2 = center_y;
	int64_t aq = (int64_t)(radius_x * radius_x);
	int64_t bq = (int64_t)(radius_y * radius_y);
	int64_t dx = aq * 2;
	int64_t dy = bq * 2;
	int64_t r = (int64_t)(radius_x * (float)bq);
	int64_t rx = r * 2;
	int64_t ry = 0;
	int d = (int)radius_x;
	int result;

	result = fb_gfx3_ellipse_scanline(clip, emit, context, y1, x1, x2,
		filled || (radius_y == 0.0f));
	if ((result != FB_GFX3_OK) || (radius_y == 0.0f))
		return result;
	while (d > 0) {
		if (r > 0) {
			y1++;
			y2--;
			ry += dx;
			r -= ry;
		}
		if (r <= 0) {
			d--;
			x1++;
			x2--;
			rx -= dy;
			r += rx;
		}
		result = fb_gfx3_ellipse_scanline(clip, emit, context, y1, x1, x2,
			filled);
		if (result != FB_GFX3_OK)
			return result;
		result = fb_gfx3_ellipse_scanline(clip, emit, context, y2, x1, x2,
			filled);
		if (result != FB_GFX3_OK)
			return result;
	}
	return FB_GFX3_OK;
}

#endif

/* end of gfx3_ellipse.h */
