/*
    FreeBASIC gfxlib2 Haiku backend
    --------------------------------

    File: haiku_platform.cpp

    Purpose:

        Platform-level helpers and shared state management.

    Responsibilities:

        • initialize/reset backend state
        • query desktop dimensions
        • provide coordinate conversion helpers

    Mouse logic lives in haiku_mouse.cpp
    Mode enumeration lives in haiku_modes.cpp
*/

#ifndef DISABLE_HAIKU

#include "fb_gfx_haiku.h"
#include "haiku_render.h"
#include "haiku_debug.h"

#include <Screen.h>

#include <string.h>

/* ------------------------------------------------------------------------- */
/* Global platform objects                                                   */
/* ------------------------------------------------------------------------- */

BBitmap *g_bmp = NULL;
BWindow *g_win = NULL;
BView   *g_view = NULL;
#ifndef DISABLE_OPENGL
BGLView *g_gl_view = NULL;
#endif

/* ------------------------------------------------------------------------- */
/* Reset backend state                                                       */
/* ------------------------------------------------------------------------- */

void fb_hHaikuResetState(void)
{
    fb_haiku = FB_HAIKU_STATE();

    /* Zero is a valid kernel object ID. Uncreated synchronization objects
       must remain negative, including between successive SCREENRES calls. */
    fb_haiku.gui_ready_sem = -1;
    fb_haiku.gui_exit_sem = -1;
    fb_haiku.gui_thread = -1;

    fb_haiku.mouse_visible = 1;

    g_bmp = NULL;
    g_win = NULL;
    g_view = NULL;
#ifndef DISABLE_OPENGL
    g_gl_view = NULL;
#endif
}

/* ------------------------------------------------------------------------- */
/* Query desktop size                                                        */
/* ------------------------------------------------------------------------- */

static void fb_hHaikuReadDesktopFrame(void)
{
    BScreen screen;
    if (!screen.IsValid())
        return;

    BRect frame = screen.Frame();
    if (!frame.IsValid())
        return;

    fb_haiku.desktop_width  = frame.IntegerWidth() + 1;
    fb_haiku.desktop_height = frame.IntegerHeight() + 1;
}

extern "C" void fb_hHaikuQueryDesktop(void)
{
    /*
        Before the first SCREENRES, BScreen has no app_server connection.
        Its invalid Frame() looks like a one-pixel desktop, causing callers
        that fit a window to the screen to collapse it to the minimum size.

        The graphics lock serializes these queries. Borrow the application's
        connection if present. Otherwise keep a temporary connection only
        until the BScreen has been destroyed, so the GUI thread can create
        its normal BApplication later. Zero means the query failed.
    */
    fb_haiku.desktop_width = 0;
    fb_haiku.desktop_height = 0;
    if (be_app) {
        fb_hHaikuReadDesktopFrame();
    } else {
        status_t status;
        BApplication application("application/x-vnd.FreeBASIC-gfx", &status);
        if (status == B_OK)
            fb_hHaikuReadDesktopFrame();
    }

    HAIKU_DEBUG(
        "Desktop size: %dx%d",
        fb_haiku.desktop_width,
        fb_haiku.desktop_height
    );
}

/* ------------------------------------------------------------------------- */
/* Window → framebuffer coordinate conversion                                */
/* ------------------------------------------------------------------------- */

void fb_hHaikuWindowToFramebuffer(int wx, int wy, int *fx, int *fy)
{
    if (!fx || !fy)
        return;

    *fx = wx;
    *fy = wy;

    if (*fx < 0) *fx = 0;
    if (*fy < 0) *fy = 0;

    if (*fx >= fb_haiku.width)
        *fx = fb_haiku.width - 1;

    if (*fy >= fb_haiku.height)
        *fy = fb_haiku.height - 1;
}

#endif

/* end of haiku_platform.cpp */
