/*
 * Project: FreeBASIC gfxlib3
 * File: ios/gfx3_ios.h
 * Purpose: Connect the application's UIKit scene to the gfxlib3 driver.
 * The graphics library does not own application or scene startup.
 */
#ifndef FB_GFX3_IOS_H
#define FB_GFX3_IOS_H
#include <sys/types.h>

/* Register a borrowed UIWindow from the UIKit main thread. */
void fb_gfx3_ios_register_window(void *window);
void fb_gfx3_ios_set_focus(int focused);
void fb_gfx3_ios_mobile_control(int what, ssize_t *p1, ssize_t *p2,
    ssize_t *p3, ssize_t *p4);

#endif

/* end of ios/gfx3_ios.h */
