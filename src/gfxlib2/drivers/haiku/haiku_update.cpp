/*
    FreeBASIC gfxlib2 Haiku backend
    File: haiku_update.cpp
    Purpose: Convert and present software frames through the native view.
    Responsibilities: Serialize bitmap access with native drawing and resizing.
    This file contains no software page allocation or input event handlers.
*/

#ifndef DISABLE_HAIKU

#include "fb_gfx_haiku.h"
#include "haiku_window.h"

#include <Bitmap.h>
#include <View.h>
#include <Window.h>
#include <Screen.h>

#include <OS.h>

#include <limits.h>
#include <stdint.h>
#include <string.h>

/* ------------------------------------------------------------------------- */

extern BBitmap *g_bmp;
extern BView   *g_view;

/* ------------------------------------------------------------------------- */
/* Framebuffer copy                                                          */
/* ------------------------------------------------------------------------- */

/* A narrow edit should not convert every pixel on each affected line.
   Match the BGR blitters exactly. Palette entries store red first, and
   RGB565 channels are left-aligned with zeroes in the unused low bits. */
static bool fb_hHaikuCopySpan(uint8_t *dst, int pitch, FB_DAMAGE_RECT r)
{
    bool indexed = fb_gfx->depth <= 8;
    int bytes = indexed ? 1 : 2;
    if ((!indexed && fb_gfx->depth != 16) || fb_gfx->bpp != bytes ||
        (indexed && !fb_gfx->device_palette) || fb_gfx->pitch < fb_gfx->w * bytes ||
        r.left < 0 || r.right > fb_gfx->w || r.left >= r.right)
        return false;

    for (int y = r.top; y < r.bottom; ++y) {
        if (!fb_gfx->dirty[y])
            continue;
        const uint8_t *source = fb_gfx->framebuffer +
            static_cast<size_t>(y) * fb_gfx->pitch;
        uint8_t *line = dst + static_cast<size_t>(y) * pitch;
        for (int x = r.left; x < r.right; ++x) {
            uint32_t rgb;
            if (indexed) {
                uint32_t c = fb_gfx->device_palette[source[x]];
                rgb = __builtin_bswap32(c) >> 8;
            } else {
                uint16_t c;
                memcpy(&c, source + x * 2, sizeof(c));
                rgb = ((c & 0xf800U) << 8) | ((c & 0x07e0U) << 5) | ((c & 31U) << 3);
            }
            memcpy(line + x * 4, &rgb, sizeof(rgb));
        }
    }
    return true;
}

static bool fb_hHaikuCopyFramebuffer(BRect *damage, const FB_DAMAGE& regions, int index)
{
    FB_DAMAGE_RECT r = regions.rect[index];
    int first_line = r.top;
    int last_line = r.bottom - 1;
    if (!fb_gfx || !fb_gfx->framebuffer || !g_bmp || !damage ||
        fb_gfx->w <= 0 || fb_gfx->h <= 0 ||
        fb_gfx->scanline_size <= 0 || !fb_gfx->dirty)
        return false;

    uint8_t *dst = (uint8_t*)g_bmp->Bits();
    int dst_pitch = g_bmp->BytesPerRow();
    *damage = BRect(0, 0, -1, -1);
    /* All color conversions share the same 32-bit native destination. */
    if (!dst || dst_pitch <= 0 || g_bmp->BitsLength() <= 0 ||
        fb_gfx->w > INT_MAX / 4 || dst_pitch < fb_gfx->w * 4 ||
        fb_gfx->h > INT_MAX / fb_gfx->scanline_size ||
        g_bmp->Bounds().IntegerWidth() + 1 != fb_gfx->w ||
        g_bmp->Bounds().IntegerHeight() + 1 !=
            fb_gfx->h * fb_gfx->scanline_size ||
        (size_t)(fb_gfx->h * fb_gfx->scanline_size) >
            (size_t)g_bmp->BitsLength() / (size_t)dst_pitch ||
        first_line < 0 || last_line < first_line || last_line >= fb_gfx->h)
        return false;

    if (fb_gfx->depth == 32)
    {
        /*
            B_RGB32 and gfxlib's 32-bit framebuffer both store BGR bytes.
            Compare marked rows against the last presented bitmap before
            copying. SCREENCOPY can mark an entire page even when only the
            caret changed; this recovers precise damage without changing the
            drawing API or requiring applications to report horizontal bounds.

            The driver mutex and BWindow lock are held throughout. Pitched
            source and destination storage are validated independently because
            native bitmap row alignment need not match gfxlib's alignment.
        */
        if (fb_gfx->pitch < fb_gfx->w * 4)
            return false;

        /* If both corners changed, this band already needs its entire
           bounding box drawn. Copy packed rows together, but never include
           gaps or a partially marked row in the bulk transfer. */
        if (fb_gfx->scanline_size == 1 && dst_pitch == fb_gfx->w * 4 &&
            fb_gfx->pitch == dst_pitch && first_line < last_line) {
            size_t offset = static_cast<size_t>(first_line) * dst_pitch;
            size_t bytes = static_cast<size_t>(last_line - first_line + 1) * dst_pitch;
            const uint8_t *src = fb_gfx->framebuffer + offset;
            uint8_t *target = dst + offset;
            if (memcmp(src, target, 4) && memcmp(src + bytes - 4, target + bytes - 4, 4)) {
                int y = first_line;
                while (y <= last_line && fb_gfx->dirty[y] &&
                       fb_gfx->dirty[y] != FB_DAMAGE_SPAN)
                    ++y;
                if (y > last_line) {
                    memcpy(target, src, bytes);
                    damage->Set(0, static_cast<float>(first_line),
                        static_cast<float>(fb_gfx->w - 1), static_cast<float>(last_line));
                    return true;
                }
            }
        }

        for (int y = first_line; y <= last_line; y++)
        {
            if (!fb_gfx->dirty[y])
                continue;
            const uint8_t *source = fb_gfx->framebuffer +
                (size_t)y * (size_t)fb_gfx->pitch;
            for (int repeat = 0; repeat < fb_gfx->scanline_size; repeat++)
            {
                int physical_y = y * fb_gfx->scanline_size + repeat;
                uint8_t *target = dst + (size_t)physical_y * (size_t)dst_pitch;
                FB_DAMAGE_ROW span = fb_hDamageRow(fb_gfx, y, fb_gfx->w);
                size_t start = static_cast<size_t>(span.left) * 4;
                size_t bytes = static_cast<size_t>(span.right - span.left) * 4;
                if (fb_hDamageEqual(source + start, target + start, bytes))
                    continue;
                /* For a short marked span, finding the exact endpoints
                   can cost more than copying one cache line. */
                FB_DAMAGE_ROW changed = { 0, span.right - span.left };
                if (bytes > 64)
                    changed = fb_hDamageTrim(source + start, target + start, bytes, 4);
                int first_x = span.left + changed.left;
                int last_x = span.left + changed.right - 1;
                memcpy(target + (size_t)first_x * 4,
                    source + (size_t)first_x * 4,
                    static_cast<size_t>(changed.right - changed.left) * 4);
                BRect row_damage(static_cast<float>(first_x),
                    static_cast<float>(physical_y), static_cast<float>(last_x),
                    static_cast<float>(physical_y));
                *damage = damage->IsValid() ? (*damage | row_damage) : row_damage;
            }
        }
        return true;
    }

    /* For a single narrow rectangle, avoid setting up a full-row blit.
       A half-width cutoff leaves large transfers to the optimized blitters. */
    if (regions.count == 1 && fb_gfx->scanline_size == 1 &&
        r.right - r.left <= fb_gfx->w / 2)
        return fb_hHaikuCopySpan(dst, dst_pitch, r);

    /* The shared blitter converts all marked rows in one pass. Its
       caller sends only the affected rectangles to the view. */
    BLITTER *blitter = fb_hGetBlitter(32, FALSE);
    if (!blitter)
        return false;
    blitter(dst, dst_pitch);
    return true;
}

/* ------------------------------------------------------------------------- */
/* Frame presentation                                                        */
/* ------------------------------------------------------------------------- */

void fb_hHaikuUpdate(void)
{
    if (!fb_gfx || !g_view || !g_bmp || !fb_gfx->dirty ||
        fb_gfx->h <= 0)
        return;

    /* The driver mutex protects the source page and dirty bytes. Plan
       the update before locking the window so app_server can draw the
       previous bitmap during comparisons, including unchanged frames. */
    FB_DAMAGE damage = {};
    bool copied = true;
    if (fb_gfx->depth == 32) {
        /* BBitmap already retains the exact source bytes. Avoid allocating
           a second comparison page for this mode. */
        for (int row = 0; row < fb_gfx->h; ++row) {
            if (!fb_gfx->dirty[row])
                continue;
            FB_DAMAGE_ROW span = fb_hDamageRow(fb_gfx, row, fb_gfx->w);
            fb_hDamageAdd(&damage, span.left, row, span.right, row + 1);
        }
        fb_hDamageCompact(&damage);
    } else {
        /* Indexed and RGB565 bytes cannot be compared to B_RGB32.
           Refine broad SCREENUNLOCK writes against the source page.
           Palette changes force rows even if their indices are unchanged. */
        fb_hDamageBegin(fb_gfx, &damage);
    }

    if (!damage.count) {
        fb_hDamageEnd(fb_gfx, TRUE);
        return;
    }

    /* Draw() and bitmap replacement share the BWindow lock. A failed
       lock must discard any snapshot advanced by fb_hDamageBegin(). */
    BWindow *win = g_view->Window();
    if (!win || !win->Lock()) {
        fb_hDamageEnd(fb_gfx, FALSE);
        return;
    }

    for (int i = 0; i < damage.count; ++i) {
        FB_DAMAGE_RECT r = damage.rect[i];
        BRect changed;
        if (fb_gfx->depth == 32 || i == 0) {
            copied = fb_hHaikuCopyFramebuffer(&changed, damage, i);
            if (!copied)
                break;
        }
        if (fb_gfx->depth != 32) {
            /* BRect includes the final pixel on both axes. */
            int repeat = fb_gfx->scanline_size;
            changed.Set(static_cast<float>(r.left), static_cast<float>(r.top * repeat),
                static_cast<float>(r.right - 1), static_cast<float>(r.bottom * repeat - 1));
        }
        if (changed.IsValid())
            static_cast<FBHaikuView*>(g_view)->InvalidateFramebufferRect(changed);
    }
    fb_hDamageEnd(fb_gfx, copied);
    win->Unlock();
}

/* ------------------------------------------------------------------------- */
/* Event polling                                                             */
/* ------------------------------------------------------------------------- */

void fb_hHaikuPollEvents(void)
{
    /* BApplication and BWindow already dispatch input on their own threads.
       Polling from GETMOUSE/INKEY must not yield for every query. SLEEP owns
       the caller's scheduling delay, independently of this notification hook. */
}

/* ------------------------------------------------------------------------- */
/* Palette                                                                   */
/* ------------------------------------------------------------------------- */

void fb_hHaikuSetPalette(int index, int r, int g, int b)
{
    if (!fb_gfx)
        return;

    if (index < 0 || index >= 256)
        return;

    fb_gfx->palette[index] =
        ((r & 255) << 16) |
        ((g & 255) << 8) |
        (b & 255);
}

/* ------------------------------------------------------------------------- */
/* Vertical sync                                                             */
/* ------------------------------------------------------------------------- */

void fb_hHaikuWaitVSync(void)
{
    BScreen screen;
    screen.WaitForRetrace();
}

#endif

/* end of haiku_update.cpp */
