/*
    Project: FreeBASIC gfxlib3
    --------------------------

    File: gfx3_presentation.h

    Purpose:

        Define the graphics-API-independent layout of a fixed logical screen
        inside a native presentation area.

    Responsibilities:

        - select the largest whole-number scale that fits the client area
        - fit fixed screens inside undersized iOS viewports
        - center the scaled logical page
        - preserve the one-to-one layout when scaling is disabled at build time
        - reject dimensions which cannot be represented by backend coordinates

    This file intentionally does NOT contain:

        - native window-system calls
        - OpenGL or Vulkan commands
        - mouse or touch event state
*/

#ifndef FB_GFX3_PRESENTATION_H
#define FB_GFX3_PRESENTATION_H

#include "fb_gfx3.h"

#include <limits.h>
#ifdef HOST_DARWIN
#include <TargetConditionals.h>
#endif

typedef struct FB_GFX3_PRESENTATION_LAYOUT {
	int32_t x;
	int32_t y;
	uint32_t width;
	uint32_t height;
	uint32_t scale; /* Zero for a fractional fit. */
} FB_GFX3_PRESENTATION_LAYOUT;

static __inline int fb_gfx3_presentation_layout_calculate(
	uint32_t logical_width, uint32_t logical_height, uint32_t client_width,
	uint32_t client_height, FB_GFX3_PRESENTATION_LAYOUT *layout)
{
	uint32_t scale = 1u;
	uint64_t scaled_width;
	uint64_t scaled_height;
	int64_t offset_x;
	int64_t offset_y;

	if ((layout == NULL) || (logical_width == 0u) ||
	    (logical_height == 0u) || (logical_width > INT_MAX) ||
	    (logical_height > INT_MAX) || (client_width > INT_MAX) ||
	    (client_height > INT_MAX))
		return FB_GFX3_INVALID;
#if !defined(GFXLIB_NEVERSCALE)
	if ((client_width >= logical_width) &&
	    (client_height >= logical_height)) {
		uint32_t scale_x = client_width / logical_width;
		uint32_t scale_y = client_height / logical_height;

		scale = (scale_x < scale_y) ? scale_x : scale_y;
		if (scale == 0u)
			scale = 1u;
	}
#endif
	scaled_width = (uint64_t)logical_width * scale;
	scaled_height = (uint64_t)logical_height * scale;
#if defined(HOST_DARWIN) && TARGET_OS_IOS && !defined(GFXLIB_NEVERSCALE)
	/* A phone can be narrower than a fixed game canvas. Fit the entire
	   canvas so the same rectangle contains both the image and its controls. */
	if (client_width > 0u && client_height > 0u &&
	    (client_width < logical_width || client_height < logical_height)) {
		if ((uint64_t)client_width * logical_height <=
		    (uint64_t)client_height * logical_width) {
			scaled_width = client_width;
			scaled_height = (uint64_t)client_width * logical_height / logical_width;
			if (scaled_height == 0u)
				scaled_height = 1u;
		} else {
			scaled_width = (uint64_t)client_height * logical_width / logical_height;
			scaled_height = client_height;
			if (scaled_width == 0u)
				scaled_width = 1u;
		}
		scale = 0u;
	}
#endif
	if ((scaled_width > INT_MAX) || (scaled_height > INT_MAX))
		return FB_GFX3_INVALID;
	offset_x = ((int64_t)client_width - (int64_t)scaled_width) / 2;
	offset_y = ((int64_t)client_height - (int64_t)scaled_height) / 2;
	if ((offset_x < INT32_MIN) || (offset_x > INT32_MAX) ||
	    (offset_y < INT32_MIN) || (offset_y > INT32_MAX))
		return FB_GFX3_INVALID;
	layout->x = (int32_t)offset_x;
	layout->y = (int32_t)offset_y;
	layout->width = (uint32_t)scaled_width;
	layout->height = (uint32_t)scaled_height;
	layout->scale = scale;
	return FB_GFX3_OK;
}

#endif

/* end of gfx3_presentation.h */
