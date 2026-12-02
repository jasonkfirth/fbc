/*
    FreeBASIC graphics library
    -------------------------
    File: gfx_multikey.c
    Purpose: Query the current pressed state of a graphics scan code.
    Responsibilities: Poll foreground input drivers and read protected key state.
    This file intentionally does NOT contain native event translation.
*/

#include "../fb_gfx.h"

int fb_GfxMultikey(int scancode)
{
	int result = FB_FALSE;

	if ((scancode < 0) || (scancode >= 128))
		return FB_FALSE;

	FB_GRAPHICS_LOCK( );

	/* Some drivers receive events on the calling thread. Match GETMOUSE and
	   INKEY so MULTIKEY-only loops observe queued presses and releases, even
	   when SLEEP uses its delay-only form. Poll before taking the driver lock. */
	if ((fb_gfx) && (fb_gfx->driver->poll_events))
		fb_gfx->driver->poll_events();

	if (fb_gfx) {
		DRIVER_LOCK();
		result = (fb_gfx->key[scancode]? FB_TRUE : FB_FALSE);
		DRIVER_UNLOCK();
	}

	FB_GRAPHICS_UNLOCK( );

	return result;
}

/* end of gfx_multikey.c */
