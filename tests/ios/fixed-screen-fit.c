/*
    Project: FreeBASIC gfxlib3 tests
    File: fixed-screen-fit.c
    Purpose: Check both presentation geometry and touch mapping on iOS.
    Build with the iOS Simulator SDK and link gfx3_platform_common.c.
    UIKit and Vulkan presentation are exercised by the graphical smoke tests.
*/

#include "gfx3_platform.h"

#include <assert.h>
#include <stdio.h>

int main(void)
{
    FB_GFX3_PRESENTATION_LAYOUT layout;
    int x, y;

    /* A portrait viewport is narrower than this fixed landscape screen. */
    assert(fb_gfx3_platform_presentation_layout(800, 600, 400, 800,
        &layout) == FB_GFX3_OK);
    assert(layout.x == 0 && layout.y == 250 && layout.width == 400 &&
        layout.height == 300);
    assert(fb_gfx3_platform_client_to_logical(&layout, 800, 600, 100, 325,
        &x, &y) == FB_GFX3_OK);
    assert(x == 200 && y == 150);
    assert(fb_gfx3_platform_logical_to_client(&layout, 800, 600, x, y,
        &x, &y) == FB_GFX3_OK);
    assert(x == 100 && y == 325);

    assert(fb_gfx3_platform_presentation_layout(320, 200, 800, 600,
        &layout) == FB_GFX3_OK);
    assert(layout.x == 80 && layout.y == 100 && layout.width == 640 &&
        layout.height == 400);
    assert(fb_gfx3_platform_client_to_logical(&layout, 320, 200, 721, 501,
        &x, &y) == FB_GFX3_OK);
    assert(x == 319 && y == 199);

    puts("PASS iOS fixed-screen presentation and touch mapping");
    return 0;
}

/* end of fixed-screen-fit.c */
