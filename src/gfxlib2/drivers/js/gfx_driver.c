/*
 * FreeBASIC gfxlib2: js/gfx_driver.c
 * Purpose: Present gfxlib software pages through the browser SDL canvas.
 * Responsibilities: Mode creation, presentation, input hooks and display size.
 * This file does not own widgets or application layout.
 */

#include "../../fb_gfx.h"
#include "fb_gfx_js.h"
#include "../../fb_gfx_gl.h"
#include <emscripten/html5_webgl.h>

JS_GFXDRIVER_CTX __fb_js_ctx =
{
    .inited = FALSE,
    .changingScreen = FALSE,
    .updated = FALSE,
    .blitting = FALSE,
    .canvas = NULL,
    .doNotCaptureKeyboard = 0,
};

static void driver_exit(void);

static int driver_has_dirty_lines(void)
{
	int y;

	if( fb_gfx == NULL || fb_gfx->dirty == NULL )
		return FALSE;

	for( y = 0; y < fb_gfx->h; y++ )
	{
		if( fb_gfx->dirty[y] )
			return TRUE;
	}

	return FALSE;
}

static int js_has_browser_window(void)
{
	return EM_ASM_INT({
		return (typeof window !== 'undefined') &&
		       (typeof document !== 'undefined');
	}, 0);
}

/* Emscripten's SDL 1 surface unlock copies the whole canvas. For a
 * retained 2D canvas, put only the changed RGBA pixels. No JS view of
 * the Wasm heap is kept across memory growth or across frames. */
static int js_present_rect(const FB_DAMAGE_RECT *r)
{
	return EM_ASM_INT({
		var canvas = Module['canvas'];
		if (!canvas || canvas.width !== $6 || canvas.height !== $7)
			return 0;
		var ctx = canvas.getContext('2d');
		if (!ctx) return 0;
		try {
			var image = ctx.createImageData($4, $5);
			var dst = image.data;
			var pos = 0;
			for (var y = 0; y < $5; ++y) {
				var src = ($0 + ($3 + y) * $1 + $2 * 4) >>> 0;
				for (var x = 0; x < $4; ++x, src += 4) {
					dst[pos++] = HEAPU8[src + 2];
					dst[pos++] = HEAPU8[src + 1];
					dst[pos++] = HEAPU8[src];
					dst[pos++] = 255;
				}
			}
			ctx.putImageData(image, $2, $3);
			return 1;
		} catch (error) {
			return 0;
		}
	}, fb_gfx->framebuffer, fb_gfx->pitch, r->left, r->top,
	   r->right - r->left, r->bottom - r->top, fb_gfx->w, fb_gfx->h);
}

static void driver_blit(void)
{
	FB_DAMAGE damage;
	if (!driver_has_dirty_lines())
		return;
	if (!fb_hDamageBegin(fb_gfx, &damage)) {
		fb_hDamageEnd(fb_gfx, TRUE);
		return;
	}
	if (fb_gfx->depth == 32 && fb_gfx->scanline_size == 1) {
		int i;
		for (i = 0; i < damage.count; ++i)
			if (!js_present_rect(&damage.rect[i]))
				break;
		if (i == damage.count) {
			fb_hDamageEnd(fb_gfx, TRUE);
			return;
		}
		/* The SDL staging surface may predate the last partial upload. */
		memset(fb_gfx->dirty, TRUE, (size_t)fb_gfx->h);
	}
	if (SDL_LockSurface(__fb_js_ctx.canvas) != 0) {
		fb_hDamageEnd(fb_gfx, FALSE);
		return;
	}
	__fb_js_ctx.blit(__fb_js_ctx.canvas->pixels, __fb_js_ctx.canvas->pitch);
	SDL_UnlockSurface(__fb_js_ctx.canvas);
	fb_hDamageEnd(fb_gfx, SDL_Flip(__fb_js_ctx.canvas) == 0);
}

static void driver_update(void *unused)
{
	if( !__fb_js_ctx.inited || fb_gfx == NULL || fb_gfx->framebuffer == NULL )
		return;

    int ini_time = SDL_GetTicks();

	if( !__fb_js_ctx.changingScreen && !__fb_js_ctx.blitting )
    {
        __fb_js_ctx.blitting = TRUE;
        driver_blit();
        __fb_js_ctx.blitting = FALSE;

        __fb_js_ctx.updated = TRUE;

        fb_js_events_check( );
	}

	int delay = (1000/GFX_JS_FPS) - (SDL_GetTicks() - ini_time);

	emscripten_async_call(driver_update, NULL, MAX( delay, 1 ) );
}


static int driver_init(char *title, int w, int h, int depth_arg, int refresh_rate, int flags)
{
	if( w == 0 || h == 0 || depth_arg == 0 )
		return 0;

	if (flags & DRIVER_OPENGL)
		return -1;

	if( !js_has_browser_window() )
		return -1;

	__fb_js_ctx.changingScreen = TRUE;

	if( !__fb_js_ctx.inited )
    {
        fb_js_events_init();
        SDL_Init(SDL_INIT_VIDEO);
    }

	if( __fb_js_ctx.canvas != NULL )
		SDL_FreeSurface(__fb_js_ctx.canvas);

	__fb_js_ctx.canvas = SDL_SetVideoMode(w, h, 32, SDL_HWSURFACE);

	__fb_js_ctx.blit = fb_hGetBlitter(__fb_js_ctx.canvas->format->BitsPerPixel, TRUE);

	__fb_js_ctx.changingScreen = FALSE;
	__fb_js_ctx.blitting = FALSE;

	int was_inited = __fb_js_ctx.inited;
	__fb_js_ctx.inited = TRUE;

	if( !was_inited )
	{
		__fb_js_ctx.updated = 0;
		emscripten_async_call(driver_update, NULL, 1000/GFX_JS_FPS);
	}

	return 0;
}

static int WGL_init(char *title, int w, int h, int depth_arg, int refresh_rate, int flags)
{
	if( w == 0 || h == 0 || depth_arg == 0 )
		return 0;

	if (!(flags & DRIVER_OPENGL))
		return -1;

	if( !js_has_browser_window() )
		return -1;

	__fb_js_ctx.changingScreen = TRUE;

	if( !__fb_js_ctx.inited )
    {
        fb_js_events_init();
        SDL_Init(SDL_INIT_VIDEO);
    }

	if( __fb_js_ctx.canvas != NULL )
		SDL_FreeSurface(__fb_js_ctx.canvas);

	fb_hGL_NormalizeParameters(flags);

	SDL_GL_SetAttribute(SDL_GL_RED_SIZE, fb_gl_params.color_red_bits);
	SDL_GL_SetAttribute(SDL_GL_GREEN_SIZE, fb_gl_params.color_green_bits);
	SDL_GL_SetAttribute(SDL_GL_BLUE_SIZE, fb_gl_params.color_blue_bits);
	SDL_GL_SetAttribute(SDL_GL_ALPHA_SIZE, fb_gl_params.color_alpha_bits);
	SDL_GL_SetAttribute(SDL_GL_DEPTH_SIZE, fb_gl_params.depth_bits);
	SDL_GL_SetAttribute(SDL_GL_DOUBLEBUFFER, 1); 
	__fb_js_ctx.canvas = SDL_SetVideoMode(w, h, 32, SDL_DOUBLEBUF | SDL_DOUBLEBUF | SDL_OPENGL);

	__fb_js_ctx.changingScreen = FALSE;
	__fb_js_ctx.blitting = FALSE;

	int was_inited = __fb_js_ctx.inited;
	__fb_js_ctx.inited = TRUE;

	if( !was_inited )
	{
		__fb_js_ctx.updated = 0;
		//emscripten_async_call(driver_update, NULL, 1000/GFX_JS_FPS);
	}

	return 0;
}


static void driver_exit(void)
{
	if( __fb_js_ctx.inited )
	{
		__fb_js_ctx.inited = FALSE;

		if( !__fb_js_ctx.updated )
			driver_blit();

		if( __fb_js_ctx.canvas != NULL )
		{
			SDL_FreeSurface(__fb_js_ctx.canvas);
			__fb_js_ctx.canvas = NULL;
		}

		fb_js_events_exit();

		SDL_Quit();
	}
}

static void WGL_exit(void)
{
	if( __fb_js_ctx.inited )
	{
		__fb_js_ctx.inited = FALSE;

		if( __fb_js_ctx.canvas != NULL )
		{
			SDL_FreeSurface(__fb_js_ctx.canvas);
			__fb_js_ctx.canvas = NULL;
		}

		fb_js_events_exit();

		SDL_Quit();
	}
}

static void driver_lock(void)
{
	__fb_js_ctx.blitting = TRUE;
}

static void driver_unlock(void)
{
	if( __fb_js_ctx.inited && __fb_js_ctx.canvas != NULL && fb_gfx != NULL && fb_gfx->framebuffer != NULL )
	{
		driver_blit();
		__fb_js_ctx.updated = TRUE;
	}

	__fb_js_ctx.blitting = FALSE;
}

static void driver_wait_vsync(void)
{
	/* The browser owns real presentation timing; use the driver's frame cadence. */
	fb_Delay(1000/GFX_JS_FPS);
}

static void WGL_Flip(void)
{
	SDL_GL_SwapBuffers();
}

int fb_js_sdl_buttons_to_fb_buttons(int sdl_buttons)
{
	int fb_buttons = 0;

	if( sdl_buttons & SDL_BUTTON_LMASK)
        fb_buttons |= BUTTON_LEFT;
	if( sdl_buttons & SDL_BUTTON_MMASK)
        fb_buttons |= BUTTON_MIDDLE;
	if( sdl_buttons & SDL_BUTTON_RMASK)
        fb_buttons |= BUTTON_RIGHT;
	if( sdl_buttons & SDL_BUTTON_X1MASK)
        fb_buttons |= BUTTON_X1;
	if( sdl_buttons & SDL_BUTTON_X2MASK)
        fb_buttons |= BUTTON_X2;

    return fb_buttons;
}

int fb_js_sdl_button_to_fb_button(int sdl_button)
{
	switch( sdl_button )
	{
		case SDL_BUTTON_LEFT:   return BUTTON_LEFT;
		case SDL_BUTTON_MIDDLE: return BUTTON_MIDDLE;
		case SDL_BUTTON_RIGHT:  return BUTTON_RIGHT;
		case SDL_BUTTON_X1:     return BUTTON_X1;
		case SDL_BUTTON_X2:     return BUTTON_X2;
	}

	return 0;
}

static int driver_get_mouse(int *x, int *y, int *z, int *buttons, int *clip)
{
	int touch_x;
	int touch_y;
	int touch_buttons;
	SDL_PumpEvents();

	uint32_t state = SDL_GetMouseState(x, y);
	if (buttons) *buttons = fb_js_sdl_buttons_to_fb_buttons(state);

	if (fb_hJsGetTouchMouse(&touch_x, &touch_y, &touch_buttons)) {
		if (x) *x = touch_x;
		if (y) *y = touch_y;
		if (buttons) *buttons = touch_buttons;
	}

	if (z) *z = 0;
	if (clip) *clip = 0;

	return 0;
}

static void driver_set_mouse(int x, int y, int cursor, int clip)
{
	if( x >= 0 && y >= 0 )
		SDL_WarpMouse(x, y);

	if( cursor >= 0 )
		SDL_ShowCursor(cursor ? SDL_ENABLE : SDL_DISABLE);

	/* SDL 1.2 under Emscripten does not expose cursor clipping. */
	(void)clip;
}

static int modes[] = {
    SCREENLIST(640, 480),
    SCREENLIST(512, 512),
    SCREENLIST(320, 240),
    SCREENLIST(320, 200),
    SCREENLIST(320, 100),
    SCREENLIST(256, 256),
    SCREENLIST(160, 120),
    SCREENLIST(80, 80)
};

static int *driver_fetch_modes(int depth, int *size)
{
	*size = sizeof(modes) / sizeof(int);
	return memcpy((void*)malloc(sizeof(modes)), modes, sizeof(modes));
}

static void driver_poll_events(void)
{
	fb_js_events_check( );
}

static void driver_set_window_title(char *title)
{
    SDL_WM_SetCaption(title, NULL);
}

/* GFXDRIVER */
static const GFXDRIVER fb_gfxDriverJS =
{
	"asmjs",                 /* char *name; */
	driver_init,             /* int (*init)(char *title, int w, int h, int depth, int refresh_rate, int flags); */
	driver_exit,             /* void (*exit)(void); */
	driver_lock,             /* void (*lock)(void); */
	driver_unlock,           /* void (*unlock)(void); */
	NULL,                    /* void (*set_palette)(int index, int r, int g, int b); */
	driver_wait_vsync,       /* void (*wait_vsync)(void); */
	driver_get_mouse,        /* int (*get_mouse)(int *x, int *y, int *z, int *buttons, int *clip); */
	fb_hJsGetTouchCount,     /* int (*get_touch_count)(void); */
	fb_hJsGetTouch,          /* int (*get_touch)(int index, int *x, int *y, int *id); */
	driver_set_mouse,        /* void (*set_mouse)(int x, int y, int cursor, int clip); */
	driver_set_window_title, /* void (*set_window_title)(char *title); */
	NULL,                    /* int (*set_window_pos)(int x, int y); */
	driver_fetch_modes,      /* int *(*fetch_modes)(int depth, int *size); */
	NULL,                    /* void (*flip)(void); */
	driver_poll_events,      /* void (*poll_events)(void); */
	NULL,                    /* void (*update)(void); */
	NULL                     /* int (*resize)(int width, int height); */
};

/* GFXDRIVER */
static const GFXDRIVER fb_gfxWebGL =
{
	"WebGL",                 /* char *name; */
	WGL_init,                /* int (*init)(char *title, int w, int h, int depth, int refresh_rate, int flags); */
	WGL_exit,                /* void (*exit)(void); */
	driver_lock,             /* void (*lock)(void); */
	driver_unlock,           /* void (*unlock)(void); */
	NULL,                    /* void (*set_palette)(int index, int r, int g, int b); */
	driver_wait_vsync,       /* void (*wait_vsync)(void); */
	driver_get_mouse,        /* int (*get_mouse)(int *x, int *y, int *z, int *buttons, int *clip); */
	fb_hJsGetTouchCount,     /* int (*get_touch_count)(void); */
	fb_hJsGetTouch,          /* int (*get_touch)(int index, int *x, int *y, int *id); */
	driver_set_mouse,        /* void (*set_mouse)(int x, int y, int cursor, int clip); */
	driver_set_window_title, /* void (*set_window_title)(char *title); */
	NULL,                    /* int (*set_window_pos)(int x, int y); */
	driver_fetch_modes,      /* int *(*fetch_modes)(int depth, int *size); */
	WGL_Flip,                /* void (*flip)(void); */
	driver_poll_events,      /* void (*poll_events)(void); */
	NULL,                    /* void (*update)(void); */
	NULL                     /* int (*resize)(int width, int height); */
};

const GFXDRIVER *fb_gfx_drivers_list[] = {
	&fb_gfxDriverJS,
	&fb_gfxWebGL,
	NULL
};

void fb_hScreenInfo(ssize_t *width, ssize_t *height, ssize_t *depth, ssize_t *refresh)
{
	*width = EM_ASM_INT({ return typeof screen !== 'undefined' ? screen.width : 0; }, 0);
	*height = EM_ASM_INT({ return typeof screen !== 'undefined' ? screen.height : 0; }, 0);
	*depth = 32;
	*refresh = GFX_JS_FPS;
}

ssize_t fb_hGetWindowHandle(void)
{
	/*
		The browser canvas is not exposed to BASIC as an integer handle.
		Return zero to match the other backends that cannot provide a
		native window object.
	*/
	return 0;
}

ssize_t fb_hGetDisplayHandle(void)
{
	/*
		There is no process-wide display connection in the Emscripten
		backend.  Keeping this hook linkable lets SCREENCONTROL queries
		work while still reporting "not available" to the caller.
	*/
	return 0;
}

void *fb_hGL_GetProcAddress(const char *proc)
{
	/* Emscripten supplies Wasm-callable entry points through its GL table.
	 * ScreenGLProc needs the table address after a context is current. */
	if( proc == NULL || *proc == '\0' || !emscripten_webgl_get_current_context() )
		return NULL;
	return emscripten_webgl_get_proc_address(proc);
}

/* end of gfx_driver.c */
