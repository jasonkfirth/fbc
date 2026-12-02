/*
    Project: FreeBASIC gfxlib3
    File: darwin/gfx3_main_thread.h
    Purpose: Hand AppKit work from the renderer to the process main thread.
    Responsibilities: Run a main-thread callback and service the private
        run-loop source while the main thread waits for the renderer.
    This file intentionally does NOT contain: window or Vulkan calls.
*/

#ifndef FB_GFX3_DARWIN_MAIN_THREAD_H
#define FB_GFX3_DARWIN_MAIN_THREAD_H

#include "../../fb_gfx3.h"

int fb_gfx3_darwin_main_call(void (*callback)(void *), void *context);
void fb_gfx3_darwin_main_poll(void);
int fb_gfx3_darwin_main_wait(void);
void fb_gfx3_darwin_main_condition_wait(FBCOND *condition, FBMUTEX *mutex);

#endif

/* end of darwin/gfx3_main_thread.h */
