/*
    FreeBASIC gfxlib2 support for AROS
    ----------------------------------

    File: gfx_display.c

    Purpose:

        Present the FreeBASIC software framebuffer in a native AROS window.

    Responsibilities:

        - own the Intuition window and public-screen lock
        - convert every supported gfxlib2 pixel format to byte-order-neutral
          ARGB rows
        - submit dirty row runs through CyberGraphX WritePixelArray()
        - report display handles, desktop geometry and active client size

    This file intentionally does NOT contain:

        - raw keyboard translation
        - generic drawing operations
        - direct access to AROS display memory

    Cursor model:

        Presentation targets a normal Intuition RastPort.  Intuition keeps
        its per-window pointer above pixel updates; a transparent pointer
        image lets GUI libraries draw alternate cursor shapes without a second
        cursor appearing over the software framebuffer.
*/

#include "fb_gfx_aros.h"
#include "../gfx_packed_page.h"

#include <cybergraphx/cybergraphics.h>
#include <exec/memory.h>
#include <graphics/gfx.h>
#include <proto/cybergraphics.h>
#include <proto/exec.h>
#include <proto/graphics.h>
#include <proto/intuition.h>

#include <limits.h>
#include <stdlib.h>
#include <string.h>

FB_AROS_GFX_STATE fb_aros_gfx;

static int aros_write_region(FB_DAMAGE_RECT r)
{
    r.top *= fb_gfx->scanline_size;
    r.bottom *= fb_gfx->scanline_size;
    size_t offset = (size_t)r.top * (size_t)fb_aros_gfx.width + (size_t)r.left;
    unsigned int w = (unsigned int)(r.right - r.left);
    unsigned int h = (unsigned int)(r.bottom - r.top);

    return WritePixelArray(fb_aros_gfx.present_buffer + offset * 4U, 0, 0,
        (UWORD)(fb_aros_gfx.width * 4), fb_aros_gfx.window->RPort,
        (UWORD)(fb_aros_gfx.window->BorderLeft + r.left),
        (UWORD)(fb_aros_gfx.window->BorderTop + r.top),
        (UWORD)w, (UWORD)h, RECTFMT_ARGB) == w * h;
}

int fb_arosGfxDisplayInit(const char *title, int width, int height,
    int refresh_rate, int flags)
{
    size_t pixels;
    int minimum_width;
    int minimum_height;
    int maximum_width;
    int maximum_height;
    int resizable;

    memset(&fb_aros_gfx, 0, sizeof(fb_aros_gfx));

    if (width <= 0 || height <= 0 || width > 16383 || height > 65535)
        return -1;
    if ((size_t)width > (SIZE_MAX / (size_t)height) / 4U)
        return -1;

    fb_aros_gfx.screen = LockPubScreen(NULL);
    if (fb_aros_gfx.screen == NULL)
        return -1;

    resizable = (flags & DRIVER_RESIZABLE) != 0;
    maximum_width = (fb_aros_gfx.screen->Width < 16383)
        ? fb_aros_gfx.screen->Width : 16383;
    maximum_height = fb_aros_gfx.screen->Height;
    minimum_width = (width < 320) ? width : 320;
    minimum_height = (height < 240) ? height : 240;
    if (minimum_width > maximum_width)
        minimum_width = maximum_width;
    if (minimum_height > maximum_height)
        minimum_height = maximum_height;

    fb_aros_gfx.window = OpenWindowTags(NULL,
        WA_CustomScreen, (IPTR)fb_aros_gfx.screen,
        WA_InnerWidth, (IPTR)width,
        WA_InnerHeight, (IPTR)height,
        WA_Title, (IPTR)((title != NULL) ? title : "FreeBASIC"),
        WA_DragBar, TRUE,
        WA_DepthGadget, TRUE,
        WA_CloseGadget, TRUE,
        WA_SizeGadget, resizable ? TRUE : FALSE,
        WA_SizeBRight, resizable ? TRUE : FALSE,
        WA_SizeBBottom, resizable ? TRUE : FALSE,
        WA_MinWidth, (IPTR)minimum_width,
        WA_MinHeight, (IPTR)minimum_height,
        WA_MaxWidth, (IPTR)maximum_width,
        WA_MaxHeight, (IPTR)maximum_height,
        WA_Activate, TRUE,
        WA_RMBTrap, TRUE,
        WA_IDCMP, IDCMP_CLOSEWINDOW | IDCMP_RAWKEY |
            IDCMP_MOUSEBUTTONS | IDCMP_MOUSEMOVE | IDCMP_ACTIVEWINDOW |
            IDCMP_INACTIVEWINDOW | IDCMP_REFRESHWINDOW | IDCMP_NEWSIZE,
        TAG_DONE);

    if (fb_aros_gfx.window == NULL)
    {
        UnlockPubScreen(NULL, fb_aros_gfx.screen);
        fb_aros_gfx.screen = NULL;
        return -1;
    }

    /* Intuition borrows pointer imagery until the window is closed. */
    fb_aros_gfx.blank_pointer =
        AllocMem(6 * sizeof(UWORD), MEMF_CHIP | MEMF_CLEAR);
    if (fb_aros_gfx.blank_pointer == NULL)
    {
        fb_arosGfxDisplayExit();
        return -1;
    }

    pixels = (size_t)width * (size_t)height;
    fb_aros_gfx.present_buffer_size = pixels * 4U;
    fb_aros_gfx.present_buffer =
        (unsigned char *)malloc(fb_aros_gfx.present_buffer_size);
    if (fb_aros_gfx.present_buffer == NULL)
    {
        fb_arosGfxDisplayExit();
        return -1;
    }

    memset(fb_aros_gfx.present_buffer, 0,
        fb_aros_gfx.present_buffer_size);
    fb_aros_gfx.width = width;
    fb_aros_gfx.height = height;
    fb_aros_gfx.refresh_rate = (refresh_rate > 0) ? refresh_rate : 60;
    fb_aros_gfx.cursor_visible = TRUE;
    fb_aros_gfx.active = TRUE;
    ScreenToFront(fb_aros_gfx.screen);
    WindowToFront(fb_aros_gfx.window);
    ActivateWindow(fb_aros_gfx.window);
    return 0;
}

int fb_arosGfxResize(int width, int height)
{
    unsigned char *replacement;
    unsigned char *old_buffer;
    size_t pixels;
    size_t buffer_size;

    if (fb_aros_gfx.window == NULL || width <= 0 || height <= 0 ||
        width > 16383 || height > 65535)
    {
        return -1;
    }
    if ((size_t)width > (SIZE_MAX / (size_t)height) / 4U)
        return -1;

    pixels = (size_t)width * (size_t)height;
    buffer_size = pixels * 4U;
    replacement = (unsigned char *)malloc(buffer_size);
    if (replacement == NULL)
        return -1;
    memset(replacement, 0, buffer_size);

    old_buffer = fb_aros_gfx.present_buffer;
    fb_aros_gfx.present_buffer = replacement;
    fb_aros_gfx.present_buffer_size = buffer_size;
    fb_aros_gfx.width = width;
    fb_aros_gfx.height = height;
    free(old_buffer);
    return 0;
}

void fb_arosGfxDisplayExit(void)
{
    fb_aros_gfx.active = FALSE;

    free(fb_aros_gfx.present_buffer);
    fb_aros_gfx.present_buffer = NULL;
    fb_aros_gfx.present_buffer_size = 0;

    if (fb_aros_gfx.window != NULL)
    {
        CloseWindow(fb_aros_gfx.window);
        fb_aros_gfx.window = NULL;
    }

    if (fb_aros_gfx.blank_pointer != NULL)
    {
        FreeMem(fb_aros_gfx.blank_pointer, 6 * sizeof(UWORD));
        fb_aros_gfx.blank_pointer = NULL;
    }

    if (fb_aros_gfx.screen != NULL)
    {
        UnlockPubScreen(NULL, fb_aros_gfx.screen);
        fb_aros_gfx.screen = NULL;
    }
}

void fb_arosGfxPresent(void)
{
    FB_DAMAGE damage;
    int success = TRUE;

    if (!fb_aros_gfx.active || !fb_aros_gfx.window || !fb_aros_gfx.present_buffer ||
        !fb_hPackedSourceValid(fb_gfx, fb_aros_gfx.width, fb_aros_gfx.height))
        return;

    if (fb_hDamageBegin(fb_gfx, &damage)) {
        int i;
        success = fb_hPackedPage(fb_gfx, fb_aros_gfx.present_buffer,
            fb_aros_gfx.present_buffer_size, fb_aros_gfx.width, fb_aros_gfx.height,
            &damage, FB_PACKED_ARGB);
        for (i = 0; success && i < damage.count; ++i)
            success = aros_write_region(damage.rect[i]);
    }
    fb_hDamageEnd(fb_gfx, success);
}

void fb_arosGfxWaitVSync(void)
{
    WaitTOF();
}

void fb_arosGfxSetWindowTitle(char *title)
{
    if (fb_aros_gfx.window != NULL && title != NULL)
        SetWindowTitles(fb_aros_gfx.window, (CONST_STRPTR)title,
            (CONST_STRPTR)~(IPTR)0);
}

int fb_arosGfxSetWindowPosition(int x, int y)
{
    if (fb_aros_gfx.window == NULL)
        return 0;

    if (x != INT_MIN || y != INT_MIN)
    {
        int target_x;
        int target_y;

        target_x = (x != INT_MIN) ? x : fb_aros_gfx.window->LeftEdge;
        target_y = (y != INT_MIN) ? y : fb_aros_gfx.window->TopEdge;
        MoveWindow(fb_aros_gfx.window,
            target_x - fb_aros_gfx.window->LeftEdge,
            target_y - fb_aros_gfx.window->TopEdge);
    }

    return (fb_aros_gfx.window->LeftEdge & 0xFFFF) |
        (fb_aros_gfx.window->TopEdge << 16);
}

void fb_arosGfxReadScreenInfo(ssize_t *width, ssize_t *height,
    ssize_t *depth, ssize_t *refresh)
{
    struct Screen *screen;

    screen = (fb_aros_gfx.screen != NULL)
        ? fb_aros_gfx.screen
        : LockPubScreen(NULL);

    if (screen == NULL)
    {
        *width = *height = *depth = *refresh = 0;
        return;
    }

    *width = screen->Width;
    *height = screen->Height;
	{
		IPTR bitmap_depth = GetBitMapAttr(screen->RastPort.BitMap, BMA_DEPTH);
		*depth = (bitmap_depth > (IPTR)SSIZE_MAX)
			? SSIZE_MAX
			: (ssize_t)bitmap_depth;
	}
    *refresh = 0;

    if (screen != fb_aros_gfx.screen)
        UnlockPubScreen(NULL, screen);
}

/* Intuition's Window dimensions include borders; gfxlib metrics use the
   client area where the BASIC program draws. */
void fb_arosGfxReadWindowSize(ssize_t *width, ssize_t *height)
{
    struct Window *window = fb_aros_gfx.window;
    ssize_t horizontal_borders;
    ssize_t vertical_borders;

    *width = 0;
    *height = 0;
    if (window == NULL)
        return;

    horizontal_borders = (ssize_t)window->BorderLeft +
        (ssize_t)window->BorderRight;
    vertical_borders = (ssize_t)window->BorderTop +
        (ssize_t)window->BorderBottom;
    if ((ssize_t)window->Width <= horizontal_borders ||
        (ssize_t)window->Height <= vertical_borders)
    {
        return;
    }

    *width = (ssize_t)window->Width - horizontal_borders;
    *height = (ssize_t)window->Height - vertical_borders;
}

/* end of gfx_display.c */
