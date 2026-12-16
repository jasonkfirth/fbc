/*
 * FreeBASIC Android desktop OpenGL support
 * File: osmesa/provider.c
 * Purpose: Render desktop OpenGL into memory on devices without a suitable EGL config.
 * Responsibilities: Select a Mesa context, resolve GL entry points and finish frames.
 * The NativeActivity driver owns window changes, input and display scaling.
 *
 * This object is linked only for applications requesting the Mesa backend.
 */
#define GL_GLEXT_PROTOTYPES
#include <GL/osmesa.h>
#include <android/log.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "provider.h"

/* Mesa 20.3.5 exports this query from its static GL dispatch archive.
 * OSMesaGetProcAddress alone can create a stub for an unknown function.
 * Checking the offset first keeps ScreenGLProc useful as a feature test. */
extern int _glapi_get_proc_offset(const char *name);

/* One context per BASIC graphics screen. The thread that sets the video
 * mode must also render, flip and close it. Never pass the current context
 * to the Android UI thread when a surface is replaced. */
static OSMesaContext context;
static unsigned char *pixels;

static void destroy_context(void)
{
	if (context)
		OSMesaDestroyContext(context);
	context = NULL;
	free(pixels);
	pixels = NULL;
}

static void read_extensions(char *buffer, size_t capacity, int core)
{
	GLint count = 0;
	size_t used = 0;

	buffer[0] = '\0';
	/* A core profile rejects glGetString(GL_EXTENSIONS). Keep whole names
	 * when filling gfxlib's fixed size extension buffer. */
	if (core)
		glGetIntegerv(GL_NUM_EXTENSIONS, &count);
	else
		count = 1;

	for (GLint i = 0; i < count; ++i)
	{
		const GLubyte *name = core ? glGetStringi(GL_EXTENSIONS, (GLuint)i) :
		                              glGetString(GL_EXTENSIONS);
		if (!name)
			break;
		size_t len = strlen((const char *)name);
		if (len >= capacity - used)
		{
			if (!core)
			{
				len = capacity - 1;
				while (len && name[len] != ' ')
					--len;
				memcpy(buffer, name, len);
				buffer[len] = '\0';
			}
			break;
		}
		if (used)
		{
			if (len + 1 >= capacity - used)
				break;
			buffer[used++] = ' ';
		}
		memcpy(buffer + used, name, len);
		used += len;
		buffer[used] = '\0';
	}
}

static int create_context(int width, int height, int depth, int stencil,
                          char *extensions, size_t capacity)
{
	const char *profile = getenv("FB_ANDROID_GL_PROFILE");
	int core = profile && strcmp(profile, "core") == 0;
	/* Compatibility retains matrix stacks and immediate mode. Core 3.3
	 * supplies the desktop shader language and vertex array objects. */
	const int attributes[] = {
		OSMESA_FORMAT, OSMESA_RGBA,
		OSMESA_DEPTH_BITS, depth,
		OSMESA_STENCIL_BITS, stencil,
		OSMESA_PROFILE, core ? OSMESA_CORE_PROFILE : OSMESA_COMPAT_PROFILE,
		OSMESA_CONTEXT_MAJOR_VERSION, core ? 3 : 2,
		OSMESA_CONTEXT_MINOR_VERSION, core ? 3 : 1,
		0
	};

	if (context || width <= 0 || height <= 0 || width > INT_MAX / 4 ||
	    (size_t)height > SIZE_MAX / ((size_t)width * 4u) || !extensions || !capacity)
		return -1;

	pixels = calloc((size_t)height, (size_t)width * 4u);
	if (!pixels)
		return -1;
	context = OSMesaCreateContextAttribs(attributes, NULL);
	if (!context || !OSMesaMakeCurrent(context, pixels, GL_UNSIGNED_BYTE, width, height))
	{
		destroy_context();
		return -1;
	}

	/* The first output row of an Android buffer is at the top. Let Mesa
	 * invert rows during its flush instead of flipping the image twice. */
	OSMesaPixelStore(OSMESA_Y_UP, GL_FALSE);
	read_extensions(extensions, capacity, core);
	__android_log_print(ANDROID_LOG_INFO, "FreeBASIC", "Desktop GL %s, %s, GLSL %s",
	                    glGetString(GL_VERSION), glGetString(GL_RENDERER),
	                    glGetString(GL_SHADING_LANGUAGE_VERSION));
	return 0;
}

static const unsigned char *finish_frame(void)
{
	if (!context || OSMesaGetCurrentContext() != context)
		return NULL;
	/* Gallium writes the current color buffer into caller memory on flush. */
	glFinish();
	return pixels;
}

static void *get_proc(const char *name)
{
	OSMESAproc proc;
	void *address = NULL;

	if (context && name && strncmp(name, "gl", 2) == 0 &&
	    name[2] && _glapi_get_proc_offset(name) >= 0)
	{
		proc = OSMesaGetProcAddress(name);
		if (sizeof(proc) == sizeof(address))
			memcpy(&address, &proc, sizeof(proc));
	}
	return address;
}

const FB_ANDROID_OSMESA *fb_android_osmesa_provider(void)
{
	static const FB_ANDROID_OSMESA provider = {
		create_context, destroy_context, finish_frame, get_proc
	};
	return &provider;
}

/* end of osmesa/provider.c */
