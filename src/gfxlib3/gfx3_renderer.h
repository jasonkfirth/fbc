/*
    Project: FreeBASIC gfxlib3
    --------------------------

    File: gfx3_renderer.h

    Purpose:

        Define the common render-thread owner that connects API submissions,
        the command queue, the resource registry, and one renderer backend.

    Responsibilities:

        - create and join the dedicated render thread
        - initialize and shut down the backend on that thread
        - transfer command ownership after successful submission
        - wake synchronous callers after execution or renderer failure

    This file intentionally does NOT contain:

        - FreeBASIC graphics entry points
        - primitive command payload definitions
        - window-system event handling
*/

#ifndef FB_GFX3_RENDERER_H
#define FB_GFX3_RENDERER_H

#include "gfx3_backend.h"
#include "gfx3_resource.h"

#include "gfx3_atomic.h"

#define FB_GFX3_DEFAULT_QUEUE_CAPACITY 1024u

typedef struct FB_GFX3_RENDERER_CONFIG {
	const FB_GFX3_BACKEND_VTABLE *backend;
	FB_GFX3_BACKEND_CONFIG backend_config;
	size_t queue_capacity;
	size_t resource_capacity;
	uint32_t idle_poll_milliseconds;
#if defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ == 8)
	/* Preserve the existing 8-byte-aligned size. */
	unsigned char tail_padding[4];
#endif
} FB_GFX3_RENDERER_CONFIG;

typedef struct FB_GFX3_RENDERER {
	FB_GFX3_COMMAND_QUEUE queue;
	FB_GFX3_RESOURCE_REGISTRY resources;
	const FB_GFX3_BACKEND_VTABLE *backend_vtable;
	FB_GFX3_BACKEND backend;
	FB_GFX3_BACKEND_CONFIG backend_config;
#if defined(__arm__)
	/* Keep the completion's native 64-bit sequence alignment on ARM32. */
	uint32_t startup_alignment_padding;
#endif
	FB_GFX3_COMPLETION startup;
	FBTHREAD *thread;
	FBTHREAD *idle_pump_thread;
	_Atomic int idle_pump_stop;
	/*
		The idle pump samples this counter before sleeping. Normal renderer work
		already processes platform events, so a changed counter suppresses the
		redundant periodic PLATFORM_POLL command for that interval.
	*/
#if defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ == 8)
	/* Preserve the native atomic sequence field's original offset. */
	unsigned char activity_epoch_alignment_padding[4];
#elif defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ == 4)
	/* GCC aligns 64-bit atomics to eight bytes on 32-bit targets. */
	uint32_t activity_epoch_alignment_padding;
#endif
	_Atomic uint64_t activity_epoch;
	uint32_t idle_poll_milliseconds;
	int backend_initialized;
#ifdef HOST_DARWIN
	_Atomic int thread_finished;
	/* Keep the renderer struct's tail aligned for its 64-bit members. */
	uint32_t thread_finished_padding;
#endif
} FB_GFX3_RENDERER;

int fb_gfx3_renderer_init(FB_GFX3_RENDERER *renderer,
	const FB_GFX3_RENDERER_CONFIG *config);
int fb_gfx3_renderer_submit(FB_GFX3_RENDERER *renderer,
	FB_GFX3_COMMAND *command, uint64_t *sequence);
int fb_gfx3_renderer_submit_many(FB_GFX3_RENDERER *renderer,
	FB_GFX3_COMMAND *const *commands, size_t count, uint64_t *sequence);
int fb_gfx3_renderer_shutdown(FB_GFX3_RENDERER *renderer);

/*
	SCREENGLPROC is intentionally available only while this render thread is
	executing an explicit interop callback.  Returning a live procedure pointer
	to ordinary BASIC code would invite calls from the wrong thread.
*/
void *fb_gfx3_renderer_callback_gl_proc(const char *name);

#endif

/* end of gfx3_renderer.h */
