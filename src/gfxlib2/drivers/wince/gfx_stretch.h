/*
    FreeBASIC gfxlib2 for Windows CE
    File: gfx_stretch.h

    Scale the retained DIB into a client DC and restrict drawing to
    damaged pixels. The display driver owns the DC, page and window.
*/
#ifndef FB_GFX_WINCE_STRETCH_H
#define FB_GFX_WINCE_STRETCH_H

#include "fb_gfx_wince.h"

/* The DIB is bottom-up, but both damage and the DC clip use top-left
   coordinates. Round outwards and include the neighbouring source pixel
   so GDI's sampling at fractional boundaries is covered on either side. */
static int wince_clip_edge(int edge, int source, int target, int upper)
{
    if (upper) {
        if (edge >= source - 1) return target;
        return (int)(((int64_t)(edge + 1) * target + source - 1) / source);
    }
    if (edge <= 1) return 0;
    return (int)((int64_t)(edge - 1) * target / source);
}

static int wince_stretch(HDC device, int width, int height)
{
    return StretchDIBits(device, 0, 0, width, height,
        0, 0, fb_wince_gfx.width, fb_wince_gfx.height,
        fb_wince_gfx.present_buffer, &fb_wince_gfx.bitmap_info,
        DIB_RGB_COLORS, SRCCOPY) > 0;
}

/* Keep one transform for the entire page. Stretching each source rectangle
   separately restarts GDI's rounding and can leave seams. Even a clipped
   stretch has a per-page cost on CE, so bound all changes with one clip.
   The caller holds the graphics lock and has updated the retained DIB. */
static int wince_stretch_damage(HDC device, int width, int height,
    const FB_DAMAGE *damage, int repeat)
{
    FB_DAMAGE_RECT bounds = damage->rect[0];
    int i, saved, clip, success;
    int w = fb_wince_gfx.width;
    int h = fb_wince_gfx.height;

    for (i = 1; i < damage->count; ++i)
        bounds = fb_hDamageUnion(bounds, damage->rect[i]);
    bounds.top *= repeat;
    bounds.bottom *= repeat;

    /* A nearly full repaint saves too little to justify changing the DC. */
    if (fb_hDamageArea(bounds) >= (int64_t)w * h * 3 / 4)
        return wince_stretch(device, width, height);

    saved = SaveDC(device);
    if (!saved)
        return wince_stretch(device, width, height);
    clip = IntersectClipRect(device,
        wince_clip_edge(bounds.left, w, width, FALSE),
        wince_clip_edge(bounds.top, h, height, FALSE),
        wince_clip_edge(bounds.right, w, width, TRUE),
        wince_clip_edge(bounds.bottom, h, height, TRUE));
    if (clip == ERROR) {
        if (!RestoreDC(device, saved)) return FALSE;
        return wince_stretch(device, width, height);
    }
    success = clip == NULLREGION || wince_stretch(device, width, height);
    if (!RestoreDC(device, saved)) return FALSE;
    return success;
}

#endif
/* end of gfx_stretch.h */
