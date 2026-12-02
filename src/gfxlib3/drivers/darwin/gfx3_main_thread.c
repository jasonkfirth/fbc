/*
    Project: FreeBASIC gfxlib3
    File: darwin/gfx3_main_thread.c
    Purpose: Run AppKit requests on the process main thread without moving
        Vulkan commands off the renderer thread.
    Responsibilities: Queue synchronous requests and service them during
        FreeBASIC's renderer waits or an existing AppKit run loop.
    This file intentionally does NOT contain: AppKit or renderer operations.
*/

#include "gfx3_main_thread.h"
#include "../../gfx3_atomic.h"

#include <CoreFoundation/CoreFoundation.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <pthread.h>

typedef struct FB_GFX3_DARWIN_REQUEST {
	struct FB_GFX3_DARWIN_REQUEST *next;
	void (*callback)(void *);
	void *context;
	int complete;
#if defined(__LP64__)
	uint32_t padding;
#endif
} FB_GFX3_DARWIN_REQUEST;

/* One process-wide source serves any renderer. Each caller owns its request
   until the main thread marks it complete under the queue mutex. */
static pthread_once_t main_source_once = PTHREAD_ONCE_INIT;
static pthread_mutex_t main_request_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t main_request_finished = PTHREAD_COND_INITIALIZER;
static FB_GFX3_DARWIN_REQUEST *main_request_head;
static FB_GFX3_DARWIN_REQUEST *main_request_tail;
static _Atomic int main_request_pending;
static CFRunLoopSourceRef main_source;

static void darwin_main_invoke(void (*callback)(void *), void *context)
{
	id pool_class = (id)objc_getClass("NSAutoreleasePool");
	id pool = ((id (*)(id, SEL))objc_msgSend)(pool_class,
		sel_registerName("alloc"));

	/* A pool must be drained in this callback. Core Foundation can drain
	   its own surrounding pool before the next main-thread request. */
	pool = ((id (*)(id, SEL))objc_msgSend)(pool, sel_registerName("init"));
	callback(context);
	((void (*)(id, SEL))objc_msgSend)(pool, sel_registerName("release"));
}

static void darwin_main_perform(void *info)
{
	FB_GFX3_DARWIN_REQUEST *request;

	(void)info;
	for (;;) {
		pthread_mutex_lock(&main_request_mutex);
		request = main_request_head;
		if (request == NULL) {
			pthread_mutex_unlock(&main_request_mutex);
			return;
		}
		main_request_head = request->next;
		if (main_request_head == NULL) {
			main_request_tail = NULL;
			atomic_store_explicit(&main_request_pending, FALSE,
				memory_order_release);
		}
		pthread_mutex_unlock(&main_request_mutex);

		darwin_main_invoke(request->callback, request->context);

		pthread_mutex_lock(&main_request_mutex);
		request->complete = TRUE;
		pthread_cond_broadcast(&main_request_finished);
		pthread_mutex_unlock(&main_request_mutex);
	}
}

static void darwin_main_source_init(void)
{
	CFRunLoopSourceContext context = {0};
	CFRunLoopRef loop = CFRunLoopGetMain();

	context.perform = darwin_main_perform;
	main_source = CFRunLoopSourceCreate(NULL, 0, &context);
	if (main_source != NULL) {
		CFRunLoopAddSource(loop, main_source, CFSTR("FreeBASICGraphicsWait"));
		CFRunLoopAddSource(loop, main_source, kCFRunLoopCommonModes);
	}
}

int fb_gfx3_darwin_main_call(void (*callback)(void *), void *context)
{
	FB_GFX3_DARWIN_REQUEST request = {0};

	if (pthread_main_np()) {
		darwin_main_invoke(callback, context);
		return FB_GFX3_OK;
	}
	if ((pthread_once(&main_source_once, darwin_main_source_init) != 0) ||
	    (main_source == NULL))
		return FB_GFX3_FAILED;
	request.callback = callback;
	request.context = context;
	pthread_mutex_lock(&main_request_mutex);
	if (main_request_tail != NULL)
		main_request_tail->next = &request;
	else
		main_request_head = &request;
	main_request_tail = &request;
	atomic_store_explicit(&main_request_pending, TRUE, memory_order_release);
	CFRunLoopSourceSignal(main_source);
	CFRunLoopWakeUp(CFRunLoopGetMain());
	while (!request.complete)
		pthread_cond_wait(&main_request_finished, &main_request_mutex);
	pthread_mutex_unlock(&main_request_mutex);
	return FB_GFX3_OK;
}

void fb_gfx3_darwin_main_poll(void)
{
	/* Games may draw and flip continuously without entering a synchronous
	   renderer wait. Service pending AppKit work between their submissions
	   so the Vulkan thread can continue presenting those frames. */
	if (atomic_load_explicit(&main_request_pending, memory_order_acquire) &&
	    pthread_main_np())
		CFRunLoopRunInMode(CFSTR("FreeBASICGraphicsWait"), 0, true);
}

int fb_gfx3_darwin_main_wait(void)
{
	if (!pthread_main_np() ||
	    (pthread_once(&main_source_once, darwin_main_source_init) != 0) ||
	    (main_source == NULL))
		return FALSE;
	/* Recheck the caller's predicate after 1 ms even when GPU work finishes
	   without issuing an AppKit request. Only the private source is serviced. */
	CFRunLoopRunInMode(CFSTR("FreeBASICGraphicsWait"), 0.001, true);
	return TRUE;
}

void fb_gfx3_darwin_main_condition_wait(FBCOND *condition, FBMUTEX *mutex)
{
	if (!pthread_main_np()) {
		fb_CondWait(condition, mutex);
		return;
	}
	fb_MutexUnlock(mutex);
	if (!fb_gfx3_darwin_main_wait())
		fb_Delay(1);
	fb_MutexLock(mutex);
}

/* end of darwin/gfx3_main_thread.c */
