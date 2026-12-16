/*
 * FreeBASIC Android OpenGL
 * File: osmesa/provider.h
 * Share the optional CPU context interface with the Android driver.
 * The provider owns GL state and its image. The driver owns the window.
 * No EGL or desktop GL headers are shared across this boundary.
 */
#ifndef FB_ANDROID_OSMESA_PROVIDER_H
#define FB_ANDROID_OSMESA_PROVIDER_H

#include <stddef.h>

typedef struct FB_ANDROID_OSMESA
{
	int (*create)(int width, int height, int depth, int stencil,
	              char *extensions, size_t capacity);
	void (*destroy)(void);
	const unsigned char *(*finish)(void);
	void *(*get_proc)(const char *name);
} FB_ANDROID_OSMESA;

const FB_ANDROID_OSMESA *fb_android_osmesa_provider(void);

#endif
/* end of osmesa/provider.h */
