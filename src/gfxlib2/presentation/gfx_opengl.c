/*
 * FreeBASIC gfxlib2: gfx_opengl.c
 * Purpose: Coordinate legacy OpenGL framebuffer presentation.
 * Responsibilities: presentation helpers and driver synchronization.
 * This file intentionally does NOT contain BASIC coordinate interpretation or input dispatch.
 */

/* OpenGL core support functions */

#include "../fb_gfx.h"
#include "../fb_gfx_gl.h"

#include <limits.h>

#if defined HOST_UNIX && !defined DISABLE_X11
#include "../drivers/unix/fb_gfx_x11.h"
#endif
#ifdef HOST_WIN32
#include "../drivers/win32/fb_gfx_win32.h"
#endif

#ifdef DISABLE_OPENGL

FBCALL void *fb_GfxGetGLProcAddress(const char *proc)
{
	/* Stub function in case OpenGL support is disabled at compile time */
	(void)proc;
	return NULL;
}

#else /* DISABLE_OPENGL */

#if defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ == 8)
FB_GL_PARAMS fb_gl_params = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, { 0, 0, 0, 0 }, NULL };
#else
FB_GL_PARAMS fb_gl_params = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, NULL };
#endif
char fb_gl_extensions[FBGL_EXTENSIONS_STRING_SIZE];

FBCALL void *fb_GfxGetGLProcAddress(const char *proc)
{
	void *result;

	if (!proc || !proc[0])
		return NULL;

	FB_GRAPHICS_LOCK( );

	if (fb_gfx && (fb_gfx->flags & OPENGL_SUPPORT)) {
		result = fb_hGL_GetProcAddress(proc);
	} else {
		result = NULL;
	}

	FB_GRAPHICS_UNLOCK( );

	return result;
}

#ifndef OPENGL_CONTEXT_ONLY

#define FBGL_TEXTURE 0x1
#define FBGL_BLEND   0x2

#ifndef GL_BGRA
#define GL_BGRA   0x80E1
#endif

#ifndef GL_UNSIGNED_SHORT_5_6_5
#define GL_UNSIGNED_SHORT_5_6_5           0x8363
#endif

FB_GL fb_gl;
static GLfloat texcoords[8];
static GLuint ScreenTex;
static GLfloat map_r[256], map_g[256], map_b[256];

static int next_pow2(int n)
{
	n--;
	n |= (n >> 1);
	n |= (n >> 2);
	n |= (n >> 4);
	n |= (n >> 8);
	n |= (n >> 16);
	n++;
	return n;
}

int fb_hGL_ExtensionSupported(const char *extension)
{
	size_t len;
	char *string = fb_gl_extensions;

	len = strlen(extension);
	while ((string = strstr(string, extension)) != NULL) {
		string += len;
		if ((*string == ' ') || (*string == '\0'))
			return TRUE;
	}

	return FALSE;
}

void fb_hGL_SetState(int state)
{
	int diffs;

	diffs = state ^ fb_gl.state;
	fb_gl.state = state;

	if (diffs & FBGL_TEXTURE) {
		if (state & FBGL_TEXTURE)
			fb_gl.Enable(GL_TEXTURE_2D);
		else
			fb_gl.Disable(GL_TEXTURE_2D);
	}
	if (diffs & FBGL_BLEND) {
	}
}

GLuint fb_hGL_ImageCreate(PUT_HEADER *image, unsigned int color)
{
	int w, h;
	size_t pixel_count, data_size;
	GLuint id;
	unsigned char *data;

	if (!image || !image->width || !image->height ||
	    image->width > (unsigned int)(INT_MAX / 2 + 1) ||
	    image->height > (unsigned int)(INT_MAX / 2 + 1))
		return 0;

	w = next_pow2((int)image->width);
	h = next_pow2((int)image->height);
	if ((size_t)w > (size_t)-1 / (size_t)h)
		return 0;
	pixel_count = (size_t)w * (size_t)h;
	if (pixel_count > (size_t)-1 / 4)
		return 0;
	data_size = pixel_count * 4;

	data = (unsigned char *)calloc(1, data_size);
	if (!data)
		return 0;
	fb_hPixelSet(data, (int)color, pixel_count);
	fb_gl.GenTextures(1, &id);
	fb_gl.BindTexture(GL_TEXTURE_2D, id);
	fb_gl.TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_BGRA, GL_UNSIGNED_BYTE, data);
	free(data);

	return id;
}

void fb_hGL_ScreenCreate(void)
{
	int w, h;
	GLuint id;
	GLfloat ratio_w, ratio_h;

	if (!fb_gfx || fb_gfx->w <= 0 || fb_gfx->h <= 0 ||
	    fb_gfx->w > INT_MAX / 2 + 1 || fb_gfx->h > INT_MAX / 2 + 1)
		return;

	w = next_pow2(fb_gfx->w);
	h = next_pow2(fb_gfx->h);

	fb_gl.GenTextures(1, &id);
	fb_gl.BindTexture(GL_TEXTURE_2D, id);
	fb_gl.TexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
	fb_gl.TexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);

	switch (fb_gfx->depth){
	case 32:
	case 24:
		fb_gl.TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_BGRA, GL_UNSIGNED_BYTE, 0);
		break;
	case 16:
	case 15:
		fb_gl.TexImage2D(GL_TEXTURE_2D, 0, GL_RGB, w, h, 0, GL_RGB, GL_UNSIGNED_SHORT_5_6_5, 0);
		break;
	case 8:
	case 4:
	case 2:
	case 1:
		fb_gl.TexImage2D(GL_TEXTURE_2D, 0, GL_RGB, w, h, 0, GL_COLOR_INDEX, GL_UNSIGNED_BYTE, 0);
		break;
	default:
		break;
	}

	ratio_w = (GLfloat)fb_gfx->w / (GLfloat)w;
	ratio_h = (GLfloat)fb_gfx->h / (GLfloat)h;
	texcoords[0] = 0	; texcoords[1] = ratio_h;
	texcoords[2] = 0	; texcoords[3] = 0;
	texcoords[4] = ratio_w	; texcoords[5] = 0;
	texcoords[6] = ratio_w	; texcoords[7] = ratio_h;

	ScreenTex = id;
	/* Newly allocated texture storage has undefined contents. */
	if (fb_gfx->dirty)
		memset(fb_gfx->dirty, TRUE, (size_t)fb_gfx->h);
}

void fb_hGL_ImageDestroy(GLuint id)
{
	fb_gl.DeleteTextures(1, &id);
}

#endif /* not OPENGL_CONTEXT_ONLY */

void fb_hGL_NormalizeParameters(int gl_options)
{
	int default_color_bits[4] = { 0, 5, 8, 8 };
	int default_alpha_bits[4] = { 0, 0, 0, 8 };
	int bpp;

	if (!fb_gl_params.color_bits) {
		fb_gl_params.color_bits = fb_gl_params.color_red_bits +
									fb_gl_params.color_green_bits +
									fb_gl_params.color_blue_bits +
									fb_gl_params.color_alpha_bits;
		if (!fb_gl_params.color_bits)
			fb_gl_params.color_bits = fb_gfx->depth;
	}
	bpp = BYTES_PER_PIXEL(fb_gl_params.color_bits) - 1;
	if (bpp > 3) bpp = 3;
	if (!fb_gl_params.color_red_bits)
		fb_gl_params.color_red_bits = default_color_bits[bpp];
	if (!fb_gl_params.color_green_bits)
		fb_gl_params.color_green_bits = default_color_bits[bpp];
	if (!fb_gl_params.color_blue_bits)
		fb_gl_params.color_blue_bits = default_color_bits[bpp];
	if (!fb_gl_params.color_alpha_bits)
		fb_gl_params.color_alpha_bits = default_alpha_bits[bpp];

	if (!fb_gl_params.accum_bits) {
		fb_gl_params.accum_bits = fb_gl_params.accum_red_bits +
									fb_gl_params.accum_green_bits +
									fb_gl_params.accum_blue_bits +
									fb_gl_params.accum_alpha_bits;
	}
	bpp = BYTES_PER_PIXEL(fb_gl_params.accum_bits) - 1;
	if (bpp > 3) bpp = 3;
	if ((bpp < 0) && (gl_options & HAS_ACCUMULATION_BUFFER)) {
		fb_gl_params.accum_bits = 32;
		bpp = 3;
	}
	if (bpp >= 0) {
		if (!fb_gl_params.accum_red_bits)
			fb_gl_params.accum_red_bits = default_color_bits[bpp];
		if (!fb_gl_params.accum_green_bits)
			fb_gl_params.accum_green_bits = default_color_bits[bpp];
		if (!fb_gl_params.accum_blue_bits)
			fb_gl_params.accum_blue_bits = default_color_bits[bpp];
		if (!fb_gl_params.accum_alpha_bits)
			fb_gl_params.accum_alpha_bits = default_alpha_bits[bpp];
	}

	if (!fb_gl_params.depth_bits)
		fb_gl_params.depth_bits = 16;

	if ((!fb_gl_params.stencil_bits) && (gl_options & HAS_STENCIL_BUFFER))
		fb_gl_params.stencil_bits = 8;

	if ((!fb_gl_params.num_samples) && (gl_options & HAS_MULTISAMPLE))
		fb_gl_params.num_samples = 4;
}

#ifndef OPENGL_CONTEXT_ONLY

int fb_hGL_Init(FB_DYLIB lib, char *os_extensions)
{
	const char *const gl_funcs[] = { "glEnable", "glDisable", "glEnableClientState", "glDisableClientState",
							   "glGetString", "glViewport", "glMatrixMode",
							   "glLoadIdentity", "glOrtho", "glShadeModel", "glDepthMask", "glClearColor",
							   "glClear", "glGenTextures", "glDeleteTextures", "glBindTexture", 
							   "glTexParameteri", "glTexImage2D", "glTexSubImage2D",
							   "glVertexPointer", "glTexCoordPointer", "glDrawArrays",
							   "glPushMatrix", "glPopMatrix", "glPushAttrib", "glPopAttrib", 
							   "glPushClientAttrib", "glPopClientAttrib", "glPixelStorei",
							   "glPixelTransferi", "glPixelMapfv" };
	FB_GL *funcs = &fb_gl;
	void **funcs_ptr = (void **)funcs;
	const char *extensions;
	int res = 0;
	size_t remaining = sizeof(fb_gl_extensions) - 1;

	fb_hMemSet(&fb_gl, 0, sizeof(FB_GL));
	fb_gl_extensions[0] = '\0';

	if (fb_hDynLoadAlso(lib, gl_funcs, funcs_ptr, ARRAY_SIZE(gl_funcs)))
		return -1;

	extensions = (const char *)fb_gl.GetString(GL_EXTENSIONS);
	if (!extensions)
		return -1;

	strncpy(fb_gl_extensions, extensions, remaining);
	fb_gl_extensions[remaining] = '\0';
	remaining -= strlen(fb_gl_extensions);
	if (os_extensions)
		strncat(fb_gl_extensions, os_extensions, remaining);
	fb_gl_extensions[sizeof(fb_gl_extensions) - 1] = '\0';

	res |= !fb_hGL_ExtensionSupported("GL_EXT_bgra");

	return res;
}


void fb_hGL_SetPalette(int index, int r, int g, int b){
	size_t palette_index;

	if (index < 0 || index >= (int)(sizeof(map_r) / sizeof(map_r[0])))
		return;
	palette_index = (size_t)index;

	/* Preserve the float-to-double division and final float rounding. */
	map_r[palette_index] = (GLfloat)((double)(GLfloat)r / 256.0);
	map_g[palette_index] = (GLfloat)((double)(GLfloat)g / 256.0);
	map_b[palette_index] = (GLfloat)((double)(GLfloat)b / 256.0);
}

#ifdef HOST_WIN32
static int fb_hGL_GetWindowViewport(GLint *x, GLint *y, GLsizei *w, GLsizei *h)
{
	RECT client_rect, scaled_rect;
	int client_h;

	if (!fb_hWin32IsWindowScalingEnabled() || !fb_win32.wnd)
		return 0;

	if (!GetClientRect(fb_win32.wnd, &client_rect))
		return 0;

	fb_hWin32GetWindowScaledRect(&scaled_rect);
	*x = scaled_rect.left;
	*w = scaled_rect.right - scaled_rect.left;
	*h = scaled_rect.bottom - scaled_rect.top;
	client_h = client_rect.bottom - client_rect.top;
	*y = client_h - scaled_rect.bottom;

	return (*w > 0) && (*h > 0);
}
#endif

#if defined HOST_UNIX && !defined DISABLE_X11
static int fb_hGL_GetX11WindowViewport(GLint *x, GLint *y, GLsizei *w, GLsizei *h)
{
	int viewport_x;
	int viewport_y;
	int viewport_w;
	int viewport_h;

	if (!fb_hX11GetGLViewport(&viewport_x, &viewport_y, &viewport_w, &viewport_h))
		return 0;

	*x = viewport_x;
	*y = viewport_y;
	*w = viewport_w;
	*h = viewport_h;

	return 1;
}
#endif

void fb_hGL_SetupProjection(void)
{
	/*
	INFO ONLY: Prior to oGLfbgfx changes, this is the projection set-up

	__fb_gl.Viewport(0, 0, __fb_gfx->w, __fb_gfx->h);
	__fb_gl.MatrixMode(GL_PROJECTION);
	__fb_gl.LoadIdentity();
	__fb_gl.Ortho(-0.325, __fb_gfx->w - 0.325, __fb_gfx->h - 0.325, -0.325, -1.0, 1.0);
	__fb_gl.MatrixMode(GL_MODELVIEW);
	__fb_gl.LoadIdentity();
	__fb_gl.ShadeModel(GL_FLAT);
	__fb_gl.Disable(GL_DEPTH_TEST);
	__fb_gl.DepthMask(GL_FALSE);
	__fb_gl.ClearColor(0.0, 0.0, 0.0, 1.0);
	__fb_gl.Clear(GL_COLOR_BUFFER_BIT);
	*/

	const GLfloat vert[] = {-1,-1,-1,1,1,1,1,-1};
	GLint viewport_x = 0;
	GLint viewport_y = 0;
	GLsizei viewport_w = fb_gfx->w * fb_gl_params.scale;
	GLsizei viewport_h = fb_gfx->h * fb_gl_params.scale;
	int clear_backbuffer = 0;

#ifdef HOST_WIN32
	clear_backbuffer = fb_hGL_GetWindowViewport(&viewport_x, &viewport_y, &viewport_w, &viewport_h);
#elif defined HOST_UNIX && !defined DISABLE_X11
	clear_backbuffer = fb_hGL_GetX11WindowViewport(&viewport_x, &viewport_y, &viewport_w, &viewport_h);
#endif

	fb_gl.PushClientAttrib(GL_CLIENT_ALL_ATTRIB_BITS);
	fb_gl.PushAttrib(GL_ALL_ATTRIB_BITS);
	fb_gl.Viewport(viewport_x, viewport_y, viewport_w, viewport_h);
	fb_gl.MatrixMode(GL_PROJECTION);
	fb_gl.PushMatrix();
	fb_gl.LoadIdentity();

	fb_gl.Ortho(-1, 1, -1, 1, -1, 1);
	fb_gl.MatrixMode(GL_MODELVIEW);
	fb_gl.PushMatrix();
	fb_gl.LoadIdentity();
	fb_gl.ShadeModel(GL_FLAT);
	fb_gl.Disable(GL_DEPTH_TEST);
#ifdef GL_SCISSOR_TEST
	if (clear_backbuffer)
		fb_gl.Disable(GL_SCISSOR_TEST);
#endif
	fb_gl.DepthMask(GL_FALSE);
	if (clear_backbuffer) {
		fb_gl.ClearColor(0.0, 0.0, 0.0, 1.0);
		fb_gl.Clear(GL_COLOR_BUFFER_BIT);
	}
	fb_gl.EnableClientState( GL_VERTEX_ARRAY );
	fb_gl.EnableClientState( GL_TEXTURE_COORD_ARRAY );
	fb_gl.DisableClientState(GL_NORMAL_ARRAY);
	fb_gl.DisableClientState(GL_COLOR_ARRAY);

	fb_gl.VertexPointer(2, GL_FLOAT, 0, vert);
	fb_gl.TexCoordPointer(2, GL_FLOAT, 0, texcoords);

	//__fb_gl.ActiveTexture(GL_TEXTURE0);
	fb_gl.BindTexture(GL_TEXTURE_2D, ScreenTex);
	if (clear_backbuffer) {
		fb_gl.TexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_NEAREST);
		fb_gl.TexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_NEAREST);
	}
	else {
		fb_gl.TexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
		fb_gl.TexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);
	}
	/* ScreenTex is retained, but the context's back buffer need not be.
	 * Restrict uploads without dropping the quad or an application swap.
	 * PushClientAttrib above restores the application's unpack state. */
	FB_DAMAGE damage;
	/* MANUAL_SYNC also permits callers to write through SCREENPTR and
	 * signal completion with FLIP. Reconcile those unbounded writes. */
	if (fb_gl_params.mode_2d == DRIVER_OGL_2D_MANUAL_SYNC && fb_gfx->dirty)
		fb_hDamageMark(fb_gfx, 0, 0, (size_t)fb_gfx->w, (size_t)fb_gfx->h);
	if (fb_hDamageBegin(fb_gfx, &damage)) {
		GLenum format = GL_BGRA;
		GLenum type = GL_UNSIGNED_BYTE;
		if (fb_gfx->depth <= 8) {
			format = GL_COLOR_INDEX;
			fb_gl.PixelTransferi(GL_MAP_COLOR, GL_TRUE);
			fb_gl.PixelMapfv(GL_PIXEL_MAP_I_TO_R, 256, map_r);
			fb_gl.PixelMapfv(GL_PIXEL_MAP_I_TO_G, 256, map_g);
			fb_gl.PixelMapfv(GL_PIXEL_MAP_I_TO_B, 256, map_b);
		} else if (fb_gfx->depth <= 16) {
			format = GL_RGB;
			type = GL_UNSIGNED_SHORT_5_6_5;
		}
		fb_gl.PixelStorei(GL_UNPACK_ALIGNMENT, 1);
		fb_gl.PixelStorei(GL_UNPACK_ROW_LENGTH, format == GL_COLOR_INDEX ? 0 : fb_gfx->pitch / fb_gfx->bpp);
		fb_gl.PixelStorei(GL_UNPACK_SKIP_ROWS, 0);
		fb_gl.PixelStorei(GL_UNPACK_SKIP_PIXELS, 0);
		for (int i = 0; i < damage.count; ++i) {
			FB_DAMAGE_RECT r = damage.rect[i];
			/* Software GL can misread rows during indexed colour expansion
			 * when UNPACK_ROW_LENGTH exceeds the uploaded width. Gfxlib
			 * stores indices tightly, so upload complete affected rows. */
			if (format == GL_COLOR_INDEX) {
				r.left = 0;
				r.right = fb_gfx->w;
			}
			size_t offset = (size_t)r.top * (size_t)fb_gfx->pitch +
			                (size_t)r.left * (size_t)fb_gfx->bpp;
			fb_gl.TexSubImage2D(GL_TEXTURE_2D, 0, r.left, r.top,
				r.right - r.left, r.bottom - r.top, format, type,
				fb_gfx->framebuffer + offset);
		}
	}
	fb_hDamageEnd(fb_gfx, TRUE);

	fb_gl.Enable(GL_TEXTURE_2D);
	fb_gl.DrawArrays(GL_TRIANGLE_FAN,0,4);

	fb_gl.PopMatrix(); /* GL_MODELVIEW */
	fb_gl.MatrixMode(GL_PROJECTION);
	fb_gl.PopMatrix();
	fb_gl.PopAttrib();
	fb_gl.PopClientAttrib();

}

#endif /* not OPENGL_CONTEXT_ONLY */

#endif /* DISABLE_OPENGL */

/* end of gfx_opengl.c */
