/*
 * FreeBASIC gfxlib2: gfx_access.c
 * Purpose: Pair direct framebuffer access with graphics and driver locks.
 * Responsibilities: driver selection, pages and mode queries.
 * This file intentionally does NOT contain drawing algorithms or native presentation.
 */

/* low level screen access routines */

#include "../fb_gfx.h"
#ifdef HOST_ANDROID
#include "../drivers/android/fb_gfx_android.h"
#endif

FBCALL void fb_GfxLock(void)
{
	FB_GRAPHICS_LOCK( );

	if (!fb_gfx)
		return;

	if (fb_gfx->lock_count == 0)
		fb_gfx->driver->lock();

	++fb_gfx->lock_count;
}

FBCALL void fb_GfxUnlock(int start_line, int end_line)
{
	FB_GFXCTX *context = fb_hGetContext();

	if (!fb_gfx) {
		FB_GRAPHICS_UNLOCK( );
		return;
	}

	if (start_line < 0)
		start_line = 0;
	if (end_line < 0)
		end_line = fb_gfx->h - 1;
	if ((fb_gfx->visible_page == context->work_page) && (start_line <= end_line) && (end_line < fb_gfx->h)) {
		size_t lines = (size_t)(end_line - start_line) + 1;
		fb_hDamageMark(fb_gfx, 0, start_line, (size_t)fb_gfx->w, lines);
	}

	if (fb_gfx->lock_count != 0) {
		--fb_gfx->lock_count;
		if (fb_gfx->lock_count == 0)
		{
#ifdef HOST_ANDROID
			/* Only the software Android driver can hand a primitive's
			   pending update to the NativeActivity event loop. */
			if (start_line > end_line && fb_gfx->driver->unlock == fb_hAndroidUnlock)
				fb_hAndroidUnlockDrawing();
			else
#endif
				fb_gfx->driver->unlock();
			/* SCREENUNLOCK ends a caller-owned frame. Internal driver
			   unlocks pass an empty range and may occur inside a draw. */
			if (start_line <= end_line)
				fb_hApplyPendingResize();
		}
	}

	FB_GRAPHICS_UNLOCK( );
}

FBCALL void *fb_GfxScreenPtr(void)
{
	FB_GFXCTX *context;
	void *p;

	FB_GRAPHICS_LOCK( );

	if (!fb_gfx) {
		FB_GRAPHICS_UNLOCK( );
		return NULL;
	}

	context = fb_hGetContext( );
	fb_hPrepareTarget(context, NULL);
	fb_hSetPixelTransfer(context, MASK_A_32);
	p = context->line[0];

	FB_GRAPHICS_UNLOCK( );
	return p;
}

/* end of gfx_access.c */
