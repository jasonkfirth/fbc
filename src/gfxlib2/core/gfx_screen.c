/*
 * FreeBASIC gfxlib2: gfx_screen.c
 * Purpose: Create, resize and release software graphics modes.
 * Responsibilities: driver selection, pages and mode queries.
 * This file intentionally does NOT contain drawing algorithms or native presentation.
 */

/* FreeBASIC gfxlib2: gfx_screen.c
 * Purpose: Create graphics modes and release their shared resources.
 * Responsibilities: Driver selection, mode storage and orderly input cleanup.
 * Native drop decoding and application file handling belong to other modules.
 */

#include "../fb_gfx.h"
#include <limits.h>
#include <math.h>
#include <strings.h>

#define NUM_MODES 22

typedef struct {
	unsigned short w;
	unsigned short h;
	unsigned char depth;
	unsigned char scanline_size;
	unsigned char num_pages;
	signed char palette;
	signed char font;
	unsigned char text_w;
	unsigned char text_h;
	unsigned char tail_padding;
} MODEINFO;

static const MODEINFO mode_info[NUM_MODES] = {
	{    0,    0, 0, 0, 1, -1            , -1        ,    0,  0, 0 }, /* NULL mode */
	{  320,  200, 2, 1, 8, FB_PALETTE_16 ,  FB_FONT_8,   40, 25, 0 }, /* CGA mode 1 */
	{  640,  200, 1, 2, 1, FB_PALETTE_16 ,  FB_FONT_8,   80, 25, 0 }, /* CGA mode 2 */
	                                                              /* Unsupported modes (3, 4, 5, 6): */
	{    0,    0, 0, 0, 1, -1            , -1        ,   0,  0, 0 },
	{    0,    0, 0, 0, 1, -1            , -1        ,   0,  0, 0 },
	{    0,    0, 0, 0, 1, -1            , -1        ,   0,  0, 0 },
	{    0,    0, 0, 0, 1, -1            , -1        ,   0,  0, 0 },
	{  320,  200, 4, 1, 8, FB_PALETTE_16 , FB_FONT_8 ,  40, 25, 0 }, /* EGA mode 7 */
	{  640,  200, 4, 2, 4, FB_PALETTE_16 , FB_FONT_8 ,  80, 25, 0 }, /* EGA mode 8 */
	{  640,  350, 4, 1, 2, FB_PALETTE_64 , FB_FONT_14,  80, 25, 0 }, /* EGA mode 9 */
	{  640,  350, 1, 1, 2, FB_PALETTE_2  , FB_FONT_14,  80, 25, 0 }, /* EGA mode 10 */
	{  640,  480, 1, 1, 1, FB_PALETTE_2  , FB_FONT_16,  80, 30, 0 }, /* VGA mode 11 */
	{  640,  480, 4, 1, 1, FB_PALETTE_256, FB_FONT_16,  80, 30, 0 }, /* VGA mode 12 */
	{  320,  200, 8, 1, 1, FB_PALETTE_256, FB_FONT_8 ,  40, 25, 0 }, /* VGA mode 13 */
	                                                              /* New modes: */
	{  320,  240, 8, 1, 1, FB_PALETTE_256, FB_FONT_8 ,  40, 30, 0 }, /* 14: 320x240 */
	{  400,  300, 8, 1, 1, FB_PALETTE_256, FB_FONT_8 ,  50, 37, 0 }, /* 15: 400x300 */
	{  512,  384, 8, 1, 1, FB_PALETTE_256, FB_FONT_16,  64, 24, 0 }, /* 16: 512x384 */
	{  640,  400, 8, 1, 1, FB_PALETTE_256, FB_FONT_16,  80, 25, 0 }, /* 17: 640x400 */
	{  640,  480, 8, 1, 1, FB_PALETTE_256, FB_FONT_16,  80, 30, 0 }, /* 18: 640x480 */
	{  800,  600, 8, 1, 1, FB_PALETTE_256, FB_FONT_16, 100, 37, 0 }, /* 19: 800x600 */
	{ 1024,  768, 8, 1, 1, FB_PALETTE_256, FB_FONT_16, 128, 48, 0 }, /* 20: 1024x768 */
	{ 1280, 1024, 8, 1, 1, FB_PALETTE_256, FB_FONT_16, 160, 64, 0 }  /* 21: 1280x1024 */
};

#ifdef HOST_NUTTX
#define FB_NUTTX_GFX_MAX_FRAMEBUFFER_BYTES (320U * 200U)

static size_t fb_nuttx_gfx_page_bytes(int w, int h, int depth,
	int allow_truecolor)
{
	size_t bytes_per_pixel;
	size_t bytes_per_line;
	size_t max_size;

	if ((w <= 0) || (h <= 0))
		return 0;

	switch (depth) {
	case 1:
	case 2:
	case 4:
	case 8:
		break;
	case 15:
	case 16:
	case 24:
	case 32:
		if (!allow_truecolor)
			return 0;
		break;
	default:
		return 0;
	}

	/*
		NuttX is currently using the normal gfxlib2 software framebuffer.  It
		represents sub-byte palette depths as one byte per pixel, so the memory
		budget check must match that allocation until a packed-page backend
		exists.  The null driver is the one exception: it never presents to the
		board, but the fbctests command sweep uses a small true-color null
		surface to verify generic gfxlib calls.
	*/
	bytes_per_pixel = (size_t)BYTES_PER_PIXEL(depth);
	max_size = (size_t)-1;

	if ((size_t)w > (max_size / bytes_per_pixel))
		return 0;

	bytes_per_line = (size_t)w * bytes_per_pixel;

	if ((size_t)h > (max_size / bytes_per_line))
		return 0;

	return bytes_per_line * (size_t)h;
}

static int fb_nuttx_gfx_limit_pages(int w, int h, int depth,
	int requested_pages, int default_pages, int allow_truecolor,
	int *num_pages)
{
	size_t page_bytes;
	size_t max_pages;
	int pages;

	page_bytes = fb_nuttx_gfx_page_bytes(w, h, depth, allow_truecolor);

	if ((page_bytes == 0) || (page_bytes > FB_NUTTX_GFX_MAX_FRAMEBUFFER_BYTES))
		return FALSE;

	max_pages = FB_NUTTX_GFX_MAX_FRAMEBUFFER_BYTES / page_bytes;

	if (max_pages == 0)
		return FALSE;

	if (requested_pages <= 0) {
		pages = default_pages;

		if (pages <= 0)
			pages = 1;

		if ((size_t)pages > max_pages)
			pages = (int)max_pages;
	} else {
		pages = requested_pages;

		if ((size_t)pages > max_pages)
			return FALSE;
	}

	*num_pages = pages;
	return TRUE;
}
#endif

static int  screen_id = 1;
static char window_title_buff[WINDOW_TITLE_SIZE] = { 0 };
static int  exit_proc_set = FALSE;

static int set_mode
	(
		int mode,
		int w, int h,
		int depth, int scanline_size,
		int num_pages, int refresh_rate,
		int palette, int font,
		int flags, float aspect,
		int text_w, int text_h
	);

static unsigned char *allocate_aligned_page(size_t page_size);
static void free_aligned_pages(unsigned char **pages, int page_count);

static void release_gfx_mem(void)
{
	if (fb_gfx) {
		if ((fb_gfx->driver) && (fb_gfx->driver->exit))
            fb_gfx->driver->exit();
        fb_hResetCharCells(NULL, FALSE);
		free_aligned_pages(fb_gfx->page, fb_gfx->num_pages);
		if (fb_gfx->device_palette)
			free(fb_gfx->device_palette);
		if (fb_gfx->palette)
			free(fb_gfx->palette);
		if (fb_gfx->color_association)
			free(fb_gfx->color_association);
		fb_hDamageFree(fb_gfx);
		if (fb_gfx->dirty)
			free(fb_gfx->dirty);
		if (fb_gfx->key)
			free(fb_gfx->key);
		if (fb_gfx->event_queue)
			free(fb_gfx->event_queue);
		/* The native producer has stopped before mode storage is released. */
		fb_hDropClear(&fb_gfx->drops);
		if (fb_gfx->event_mutex)
			fb_MutexDestroy(fb_gfx->event_mutex);
		free(fb_gfx);
        fb_gfx = NULL;
	}
    if (fb_color_conv_16to32) {
        free(fb_color_conv_16to32);
        fb_color_conv_16to32 = NULL;
    }
}

static void exit_proc(void)
{
#ifndef HOST_JS
	FB_LOCK( );
	FB_GRAPHICS_LOCK( );
	if( fb_gfx )
		set_mode( 0, 0, 0, 0, 0, 1, 0, 0, 0, SCREEN_EXIT, 0.0, 0, 0 );
	FB_GRAPHICS_UNLOCK( );
	FB_UNLOCK( );
#endif
}

/* ------------------------------------------------------------------------- */
/* Resizable framebuffer support                                             */
/* ------------------------------------------------------------------------- */

static unsigned char *allocate_aligned_page(size_t page_size)
{
	unsigned char *page;
	void *allocation;
	uintptr_t aligned;

	if (page_size > ((size_t)-1 - sizeof(void *) - 15u))
		return NULL;

	allocation = malloc(page_size + sizeof(void *) + 15u);
	if (!allocation)
		return NULL;

	aligned = ((uintptr_t)allocation + sizeof(void *) + 15u) & ~(uintptr_t)15u;
	page = (unsigned char *)aligned;
	/* Store the base pointer before the aligned page without a typed load/store. */
	memcpy(page - sizeof(allocation), (const void *)&allocation, sizeof(allocation));
	return page;
}

static void free_aligned_pages(unsigned char **pages, int page_count)
{
	int page;
	void *allocation;

	if (!pages)
		return;

	for (page = 0; page < page_count; ++page) {
		if (pages[page]) {
			memcpy((void *)&allocation, pages[page] - sizeof(allocation), sizeof(allocation));
			free(allocation);
		}
	}
	free((void *)pages);
}

static void free_char_pages(GFX_CHAR_CELL **pages, int page_count)
{
	int page;

	if (!pages)
		return;

	for (page = 0; page < page_count; ++page)
		free(pages[page]);
	free((void *)pages);
}

/*
	Native window threads call this while holding their driver lock.  They must
	not allocate or take FB_GRAPHICS_LOCK here because application drawing takes
	the locks in the opposite order.  Replacing the two dimensions is enough:
	the application thread rechecks both values while holding the driver lock.
*/
void fb_hRequestResize(int width, int height)
{
	if (!fb_gfx || !(fb_gfx->flags & DRIVER_RESIZABLE))
		return;
	if ((width <= 0) || (height <= 0))
		return;

	fb_gfx->pending_width = width;
	fb_gfx->pending_height = height;
}

/*
	Apply a coalesced resize request while FB_GRAPHICS_LOCK is held.  All new
	software pages and console pages are prepared before the driver is changed,
	so allocation failure leaves the old mode completely usable.  The driver
	lock keeps the presentation thread away from both generations of pointers.
*/
int fb_hApplyPendingResize(void)
{
	GFX_CHAR_CELL **new_con_pages = NULL;
	GFX_CHAR_CELL blank_cell;
	unsigned char **new_pages = NULL;
	char *new_dirty = NULL;
	EVENT event;
	size_t page_size, dirty_size, cell_count, row_bytes;
	int width, height, pitch, text_width, text_height;
	int copy_width, copy_height, copy_text_width, copy_text_height;
	int old_width, old_height, old_pitch, old_text_width, old_text_height;
	int bytes_per_pixel, scanline_size, page_count, visible_page;
	unsigned int color_mask, depth;
	unsigned char **old_pages;
	GFX_CHAR_CELL **old_con_pages;
	char *old_dirty;
	int page, row;

	if (!fb_gfx || !(fb_gfx->flags & DRIVER_RESIZABLE))
		return 0;
	if (fb_gfx->lock_count != 0)
		return 0;
	if (!fb_gfx->driver || !fb_gfx->driver->resize)
		return -1;
	/*
		The native window thread publishes both dimensions while holding the
		driver lock.  Take the same lock for the first snapshot so this read is
		not a data race.  Allocation remains outside the lock because changing a
		large multi-page mode can otherwise stall the presentation thread.
	*/
	fb_gfx->driver->lock();
	width = fb_gfx->pending_width;
	height = fb_gfx->pending_height;
	if ((width <= 0) || (height <= 0)) {
		fb_gfx->driver->unlock();
		return 0;
	}
	if ((width == fb_gfx->w) && (height == fb_gfx->h)) {
		fb_gfx->pending_width = 0;
		fb_gfx->pending_height = 0;
		fb_gfx->driver->unlock();
		return 0;
	}
	page_count = fb_gfx->num_pages;
	visible_page = fb_gfx->visible_page;
	bytes_per_pixel = fb_gfx->bpp;
	scanline_size = fb_gfx->scanline_size;
	color_mask = (unsigned int)fb_gfx->color_mask;
	depth = (unsigned int)fb_gfx->depth;
	old_width = fb_gfx->w;
	old_height = fb_gfx->h;
	old_pitch = fb_gfx->pitch;
	old_text_width = fb_gfx->text_w;
	old_text_height = fb_gfx->text_h;
	old_pages = fb_gfx->page;
	old_con_pages = fb_gfx->con_pages;
	old_dirty = fb_gfx->dirty;
	if ((fb_gfx->depth <= 0) || (page_count <= 0) || (visible_page < 0) ||
	    (visible_page >= page_count) || (bytes_per_pixel <= 0) ||
	    (scanline_size <= 0) || (old_pitch <= 0) ||
	    (old_text_width < 0) || (old_text_height < 0) ||
	    (old_pages == NULL) ||
	    (old_con_pages == NULL)) {
		fb_gfx->driver->unlock();
		return -1;
	}
	for (page = 0; page < page_count; ++page) {
		if ((old_pages[page] == NULL) ||
		    (((old_text_width > 0) && (old_text_height > 0)) &&
		     (old_con_pages[page] == NULL))) {
			fb_gfx->driver->unlock();
			return -1;
		}
	}
	fb_gfx->driver->unlock();
	if ((size_t)width > ((size_t)INT_MAX / (size_t)bytes_per_pixel))
		return -1;

	pitch = width * bytes_per_pixel;
	if (((size_t)pitch > ((size_t)-1 / (size_t)height)) ||
	    ((size_t)height > ((size_t)-1 / (size_t)scanline_size)))
		return -1;
	page_size = (size_t)pitch * (size_t)height;
	dirty_size = (size_t)height * (size_t)scanline_size;

	new_pages = (unsigned char **)calloc((size_t)page_count,
		sizeof(new_pages[0]));
	if (!new_pages)
		goto fail;
	for (page = 0; page < page_count; ++page) {
		new_pages[page] = allocate_aligned_page(page_size);
		if (!new_pages[page])
			goto fail;
		for (row = 0; row < height; ++row)
			fb_hPixelSet(new_pages[page] + ((size_t)row * (size_t)pitch),
				(int)(MASK_A_32 & color_mask), (size_t)width);
	}

	new_dirty = (char *)malloc(dirty_size);
	if (!new_dirty)
		goto fail;
	fb_hMemSet(new_dirty, TRUE, dirty_size);

	text_width = fb_gfx->font ? width / fb_gfx->font->w : fb_gfx->text_w;
	text_height = fb_gfx->font ? height / fb_gfx->font->h : fb_gfx->text_h;
	if ((text_width < 0) || (text_height < 0))
		goto fail;
	if ((text_width != 0) && ((size_t)text_height > ((size_t)-1 / (size_t)text_width)))
		goto fail;
	cell_count = (size_t)text_width * (size_t)text_height;
	if ((cell_count != 0) &&
	    (cell_count > ((size_t)-1 / sizeof(GFX_CHAR_CELL))))
		goto fail;

	new_con_pages = (GFX_CHAR_CELL **)calloc((size_t)page_count,
		sizeof(new_con_pages[0]));
	if (!new_con_pages)
		goto fail;
	blank_cell.ch = 32;
	blank_cell.fg = ((depth > 4) && (depth <= 8)) ?
		15u : color_mask;
	blank_cell.bg = MASK_A_32 & color_mask;
	for (page = 0; page < page_count; ++page) {
		size_t cell;

		if (cell_count != 0) {
			new_con_pages[page] = (GFX_CHAR_CELL *)malloc(
				cell_count * sizeof(GFX_CHAR_CELL));
			if (!new_con_pages[page])
				goto fail;
			for (cell = 0; cell < cell_count; ++cell)
				new_con_pages[page][cell] = blank_cell;
		}
	}

	copy_width = MIN(width, old_width);
	copy_height = MIN(height, old_height);
	row_bytes = (size_t)copy_width * (size_t)bytes_per_pixel;
	copy_text_width = MIN(text_width, old_text_width);
	copy_text_height = MIN(text_height, old_text_height);
	for (page = 0; page < page_count; ++page) {
		for (row = 0; row < copy_height; ++row) {
			fb_hMemCpy(new_pages[page] + ((size_t)row * (size_t)pitch),
				old_pages[page] + ((size_t)row * (size_t)old_pitch),
				row_bytes);
		}
		if ((copy_text_width > 0) && (copy_text_height > 0)) {
			if ((new_con_pages[page] == NULL) ||
			    (old_con_pages[page] == NULL))
				goto fail;
			for (row = 0; row < copy_text_height; ++row) {
				fb_hMemCpy(new_con_pages[page] +
					((size_t)row * (size_t)text_width),
					old_con_pages[page] +
					((size_t)row * (size_t)old_text_width),
					(size_t)copy_text_width * sizeof(GFX_CHAR_CELL));
			}
		}
	}

	fb_gfx->driver->lock();
	width = fb_gfx->pending_width;
	height = fb_gfx->pending_height;
	if ((width != (pitch / bytes_per_pixel)) ||
	    (height != (int)(page_size / (size_t)pitch))) {
		fb_gfx->driver->unlock();
		goto fail;
	}
	if (fb_gfx->driver->resize(width, height) != 0) {
		fb_gfx->driver->unlock();
		goto fail;
	}

	{
		fb_gfx->page = new_pages;
		fb_gfx->con_pages = new_con_pages;
		fb_gfx->dirty = new_dirty;
		fb_gfx->w = width;
		fb_gfx->h = height;
		fb_hDamageInit(fb_gfx);
		fb_gfx->pitch = pitch;
		fb_gfx->text_w = text_width;
		fb_gfx->text_h = text_height;
		fb_gfx->framebuffer = new_pages[visible_page];
		fb_gfx->aspect = 1.0f;
		fb_gfx->pending_width = 0;
		fb_gfx->pending_height = 0;
		fb_gfx->id = screen_id++;
		if (fb_gfx->cursor_x >= text_width)
			fb_gfx->cursor_x = (text_width > 1) ? text_width - 1 : 0;
		if (fb_gfx->cursor_y >= text_height)
			fb_gfx->cursor_y = (text_height > 1) ? text_height - 1 : 0;

		new_pages = NULL;
		new_con_pages = NULL;
		new_dirty = NULL;
		free_aligned_pages(old_pages, page_count);
		free_char_pages(old_con_pages, page_count);
		free(old_dirty);
	}
	fb_gfx->driver->unlock();

	fb_DevScrnMaybeUpdateWidth();
	fb_hMemSet(&event, 0, sizeof(event));
	event.type = EVENT_WINDOW_RESIZE;
	event.width = width;
	event.height = height;
	fb_hPostEvent(&event);
	return 1;

fail:
	free_aligned_pages(new_pages, page_count);
	free_char_pages(new_con_pages, page_count);
	free(new_dirty);
	return -1;
}

/* Dummy function to ensure that the CONSOLE "update" hook for a VIEW PRINT
 * doesn't get called */
void fb_GfxViewUpdate( void )
{
}

/* Caller is expected to hold FB_GRAPHICS_LOCK() */
void fb_hResetCharCells(FB_GFXCTX *context, int do_alloc)
{
    int i;

    if( fb_gfx!=NULL ) {
        /* Free the previously allocated character cells */
        if( fb_gfx->con_pages!=NULL ) {
            for (i = 0; i < fb_gfx->num_pages; i++) {
                free(fb_gfx->con_pages[i]);
            }
            free((void *)fb_gfx->con_pages);
        }

        if( do_alloc ) {
            size_t text_size = (size_t)fb_gfx->text_w * (size_t)fb_gfx->text_h;

            /* Allocate memory for all character cells */
            fb_gfx->con_pages = (GFX_CHAR_CELL **)malloc(
				sizeof(GFX_CHAR_CELL *) * (size_t)fb_gfx->num_pages);
            for (i = 0; i < fb_gfx->num_pages; i++) {
                fb_gfx->con_pages[i] =
                    (GFX_CHAR_CELL *)calloc(1, sizeof(GFX_CHAR_CELL) * text_size);
            }

            /* Reset all character cells with default values */
            fb_hClearCharCells( 0, 0,
                                fb_gfx->text_w, fb_gfx->text_h,
                                context->work_page,
                                32,
                                context->fg_color, context->bg_color );
        } else {
            fb_gfx->con_pages = NULL;
        }
    }
}

/* Caller is expected to hold FB_GRAPHICS_LOCK() */
void fb_hClearCharCells( int x1, int y1, int x2, int y2,
                         int page,
                         FB_WCHAR ch, unsigned fg, unsigned bg )
{
#if defined(DISABLE_WCHAR) && defined(__DJGPP__)
    GFX_CHAR_CELL fill_cell = { ch, { 0, 0, 0 }, fg, bg };
#elif !defined(DISABLE_WCHAR) && defined(__SIZEOF_WCHAR_T__) && (__SIZEOF_WCHAR_T__ == 2)
    GFX_CHAR_CELL fill_cell = { ch, { 0, 0 }, fg, bg };
#else
    GFX_CHAR_CELL fill_cell = { ch, fg, bg };
#endif
    int clear_w = x2 - x1;
    int text_w = fb_gfx->text_w;
    int move_w = text_w - clear_w;
    GFX_CHAR_CELL *cell_line = fb_gfx->con_pages[page]
        + y1 * text_w + x1;
    int y;
    for( y=y1; y!=y2; ++y ) {
        int x = clear_w;
        while( x-- ) {
            memcpy( cell_line++,
                    &fill_cell,
                    sizeof( GFX_CHAR_CELL ) );
        }
        cell_line += move_w;
    }
}

/* Caller holds FB_LOCK() before FB_GRAPHICS_LOCK(). Keep both across driver
 * teardown, allocation and hook publication: input hooks must never observe
 * a freed mode or a partially installed replacement. Driver workers may use
 * their own/event locks, but may not call runtime hooks while being joined.
 */
static int set_mode
	(
		int mode,
		int w, int h,
		int depth, int scanline_size,
		int num_pages, int refresh_rate,
		int palette, int font,
		int flags, float aspect,
		int text_w, int text_h
	)
{
    const GFXDRIVER *driver = NULL;
    FB_GFXCTX *context;
    int i, j, try_count;
    char *c, *driver_name;
    unsigned char *dest;
	size_t page_size;

	/* normalize flags */
	if ((flags >= 0) && (flags & DRIVER_SHAPED_WINDOW))
		flags |= DRIVER_SHAPED_WINDOW | DRIVER_NO_FRAME | DRIVER_NO_SWITCH;
	if ((flags >= 0) && (flags & DRIVER_RESIZABLE) &&
	    (flags & (DRIVER_FULLSCREEN | DRIVER_NO_FRAME | DRIVER_SHAPED_WINDOW)))
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);

    release_gfx_mem();

	// Lock to protect the access to __fb_ctx.hooks
	FB_LOCK( );

	if( (mode == 0) || (w == 0) ) {
        memset(&fb_ctx.hooks, 0, sizeof(fb_ctx.hooks));

        if (flags != SCREEN_EXIT) {
            /* set and clear text screen mode or the width and line_len will be wrong */
            fb_Width( 80, 25 );
            fb_Cls( 0 );
        }
        /* reset viewport to console dimensions */
        fb_ConsoleSetTopBotRows(-1, -1);
	} else {
        fb_ctx.hooks.inkeyproc = fb_GfxInkey;
        fb_ctx.hooks.getkeyproc = fb_GfxGetkey;
        fb_ctx.hooks.keyhitproc = fb_GfxKeyHit;
        fb_ctx.hooks.clsproc = fb_GfxClear;
        fb_ctx.hooks.colorproc = fb_GfxColor;
        fb_ctx.hooks.locateproc = fb_GfxLocate;
        fb_ctx.hooks.widthproc = fb_GfxWidth;
        fb_ctx.hooks.getxproc = fb_GfxGetX;
        fb_ctx.hooks.getyproc = fb_GfxGetY;
        fb_ctx.hooks.getxyproc = fb_GfxGetXY;
        fb_ctx.hooks.getsizeproc = fb_GfxGetSize;
        fb_ctx.hooks.printbuffproc = fb_GfxPrintBufferEx;
        fb_ctx.hooks.printbuffwproc = fb_GfxPrintBufferWstrEx;
        fb_ctx.hooks.readstrproc = fb_GfxReadStr;
        fb_ctx.hooks.multikeyproc = fb_GfxMultikey;
        fb_ctx.hooks.getmouseproc = fb_GfxGetMouse;
        fb_ctx.hooks.setmouseproc = fb_GfxSetMouse;
        fb_ctx.hooks.inproc = fb_GfxIn;
        fb_ctx.hooks.outproc = fb_GfxOut;
        fb_ctx.hooks.viewupdateproc = fb_GfxViewUpdate;
        fb_ctx.hooks.lineinputproc = fb_GfxLineInput;
        fb_ctx.hooks.lineinputwproc = fb_GfxLineInputWstr;
        fb_ctx.hooks.readxyproc = fb_GfxReadXY;
        fb_ctx.hooks.sleepproc = fb_GfxSleep;
        fb_ctx.hooks.isredirproc = fb_GfxIsRedir;
        fb_ctx.hooks.pagecopyproc = fb_GfxPageCopy;
        fb_ctx.hooks.pagesetproc = fb_GfxPageSet;
        fb_ctx.hooks.posteventproc = NULL;
        fb_gfx = (FBGFX *)calloc(1, sizeof(FBGFX));
    }

	FB_UNLOCK( );
	if ((mode != 0) && (w != 0) && (fb_gfx == NULL))
		goto allocation_failed;

    if (fb_gfx) {
	fb_gfx->id = screen_id++;
        fb_gfx->mode_num = mode;
        fb_gfx->w = w;
        fb_gfx->h = h;
        fb_gfx->depth = depth;
       /* if ((flags >= 0) && (flags & DRIVER_OPENGL))
            __fb_gfx->depth = MAX(16, __fb_gfx->depth);*/
        fb_gfx->default_palette = (palette >= 0) ? &fb_palette[palette] : NULL;
        fb_gfx->scanline_size = scanline_size;
        fb_gfx->font = (font >= 0) ? &fb_font[font] : NULL;

	if( fpclassify(aspect) != FP_ZERO )
			fb_gfx->aspect = aspect;
		else
			fb_gfx->aspect = (float)((4.0 / 3.0) *
				(double)((float)fb_gfx->h / (float)fb_gfx->w));

        switch (fb_gfx->depth) {
        case 15:
        case 16:	fb_gfx->color_mask = 0xFFFF; fb_gfx->depth = 16; break;
        case 24:
        case 32:	fb_gfx->color_mask = -1; fb_gfx->depth = 32; break;
        default:	fb_gfx->color_mask = (1 << fb_gfx->depth) - 1;
        }

        fb_gfx->bpp = BYTES_PER_PIXEL(fb_gfx->depth);
		if ((fb_gfx->bpp <= 0) || (num_pages <= 0) ||
		    ((size_t)fb_gfx->w > ((size_t)INT_MAX /
		                            (size_t)fb_gfx->bpp)))
			goto allocation_failed;

        fb_gfx->pitch = fb_gfx->w * fb_gfx->bpp;
		if ((size_t)fb_gfx->pitch >
		    ((size_t)-1 / (size_t)fb_gfx->h))
			goto allocation_failed;
		page_size = (size_t)fb_gfx->pitch * (size_t)fb_gfx->h;

		fb_gfx->num_pages = num_pages;
        fb_gfx->page = (unsigned char **)calloc((size_t)num_pages,
			sizeof(fb_gfx->page[0]));
		if (!fb_gfx->page)
			goto allocation_failed;
        for (i = 0; i < num_pages; i++) {
			fb_gfx->page[i] = allocate_aligned_page(page_size);
			if (!fb_gfx->page[i])
				goto allocation_failed;
	}
        fb_gfx->framebuffer = fb_gfx->page[0];

        /* dirty lines array may be bigger than needed; this is to please the
         gfx driver which is not aware of the scanline size */
		fb_gfx->dirty = (char *)calloc((size_t)fb_gfx->h,
			(size_t)fb_gfx->scanline_size);
		fb_hDamageInit(fb_gfx);
        fb_gfx->device_palette = (unsigned int *)calloc(1, sizeof(unsigned int) * 256);
        fb_gfx->palette = (unsigned int *)calloc(1, sizeof(unsigned int) * 256);
        fb_gfx->color_association = (unsigned char *)malloc(16);
        fb_gfx->key = (char *)calloc(1, 128);
        fb_gfx->event_queue = (EVENT *)malloc(sizeof(EVENT) * MAX_EVENTS);
        fb_gfx->event_mutex = fb_MutexCreate();
        fb_color_conv_16to32 = (unsigned int *)malloc(sizeof(unsigned int) * 512);

		if (!fb_gfx->dirty || !fb_gfx->device_palette ||
		    !fb_gfx->palette || !fb_gfx->color_association ||
		    !fb_gfx->key || !fb_gfx->event_queue ||
#ifndef HOST_JS
		    !fb_gfx->event_mutex ||
#endif
		    !fb_color_conv_16to32)
			goto allocation_failed;
		/* The cooperative JavaScript runtime implements mutex operations as
		 * no-ops and intentionally returns NULL from MutexCreate. That token
		 * is valid here; native threaded drivers still require a real lock. */

		if (flags != DRIVER_NULL) {
			if (flags & DRIVER_ALPHA_PRIMITIVES) {
				fb_gfx->flags |= ALPHA_PRIMITIVES;
			}
			if (flags & DRIVER_OPENGL) {
				fb_gfx->flags |= OPENGL_SUPPORT;
			}
			if (flags & DRIVER_HIGH_PRIORITY) {
				fb_gfx->flags |= GFX_HIGH_PRIORITY;
			}
			if (flags & DRIVER_RESIZABLE) {
				fb_gfx->flags |= DRIVER_RESIZABLE;
			}
		}

#ifdef HOST_X86
		if (fb_CpuDetect() & 0x800000) {
			if (!(flags & DRIVER_NO_X86_MMX)) {
				fb_gfx->flags |= X86_MMX_ENABLED;
			}
		}
#endif

        fb_hSetupFuncs(fb_gfx->bpp);
        fb_hSetupData();

        if (!fb_window_title)
        {
            fb_window_title = fb_hGetExeName( window_title_buff, WINDOW_TITLE_SIZE - 1 );
            if (!fb_window_title)
            {
                /* Executable path lookup is not guaranteed on every target. */
                window_title_buff[0] = '\0';
                fb_window_title = window_title_buff;
            }
            if ((c = strrchr(fb_window_title, '.')))
                *c = '\0';
        }

		driver_name = fb_gfx_driver_name;
		if (!driver_name)
	        driver_name = getenv("FBGFX");
        if ((flags == DRIVER_NULL) || ((driver_name) && (!strcasecmp(driver_name, "null"))))
            driver = &fb_gfxDriverNull;
        else {
            for (try_count = (driver_name ? 4 : 2); try_count; try_count--) {
				for (i = 0; fb_gfx_drivers_list[i >> 1]; i++) {
					driver = fb_gfx_drivers_list[i >> 1];
					if ((flags & DRIVER_RESIZABLE) && !driver->resize) {
						driver = NULL;
						continue;
					}
                    if ((driver_name) && !(try_count & 0x1) && (strcasecmp(driver_name, driver->name) != 0)) {
                        driver = NULL;
                        continue;
					}
                    if (!driver->init(fb_window_title, fb_gfx->w, fb_gfx->h * fb_gfx->scanline_size, fb_gfx->depth, (i & 0x1) ? 0 : refresh_rate, flags))
                        break;
                    driver->exit();
                    driver = NULL;
                }
                if (driver)
                    break;
				if (driver_name) {
					if ((try_count == 3) && !(flags & DRIVER_RESIZABLE))
						flags ^= DRIVER_FULLSCREEN;
				}
				else if (!(flags & DRIVER_RESIZABLE))
					flags ^= DRIVER_FULLSCREEN;
            }
        }

        if (!driver) {
#ifdef HOST_JS
            set_mode( 0, 0, 0, 0, 0, 1, 0, 0, 0, SCREEN_EXIT, 0.0, 0, 0 );
#else
            exit_proc();
#endif
            return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
        }
        fb_gfx->driver = driver;

        fb_GfxPalette(-1, 0, 0, 0);

        fb_gfx->text_w = text_w;
        fb_gfx->text_h = text_h;

        context = fb_hGetContext();
        if (context->view_w < 0)
			goto allocation_failed;

        fb_hResetCharCells(context, TRUE);
        for (i = 0; i < num_pages; i++) {
		dest = fb_gfx->page[i];
		for (j = 0; j < fb_gfx->h; j++) {
			context->pixel_set(dest, (int)context->bg_color,
				(size_t)context->view_w);
			dest += fb_gfx->pitch;
	        }
		}

		/* Update FB_HANDLE_SCREEN's width/line_len as the graphics window may
		   now have a different size than the previous console/graphics window */
		fb_DevScrnMaybeUpdateWidth( );

        if( !exit_proc_set ) {
            exit_proc_set = TRUE;

            /* Tell the rtlib to clean-up the gfxlib2 during fb_End().

               We can't use atexit() for this, because then the gfxlib2 clean-up
               may run after the rtlib clean-up which isn't safe because gfxlib2
               uses the rtlib. atexit() is unreliable; see the comment in
               fb_hRtExit().

               We can't use a global destructor either, at least not on Windows,
               because the win32 backends use a background thread and we mustn't
               wait for that to exit during a global destructor due to the
               loader lock; see the comment in fb_hRtExit().

               This way we can at least ensure that gfxlib2 is cleaned up before
               the rtlib, regardless of what method that will use for clean-up. */

            DBG_ASSERT( fb_ctx.exit_gfxlib2 == NULL );
            fb_ctx.exit_gfxlib2 = exit_proc;
        }
    }

	goto allocation_complete;

allocation_failed:
    release_gfx_mem();
	FB_LOCK( );
	memset(&fb_ctx.hooks, 0, sizeof(fb_ctx.hooks));
	FB_UNLOCK( );
	return fb_ErrorSetNum(FB_RTERROR_OUTOFMEM);

allocation_complete:

    if( flags != SCREEN_EXIT ) {
        /* Reset VIEW PRINT
         *
         * Normally, resetting VIEW PRINT should also result in setting the cursor
         * position to Y,X = 1,1 but this doesn't seem to be suitable (at least
         * on Win32 platforms). I don't believe that this is a problem because
         * on DOS, the cursor position will automatically be reset when the screen
         * mode changes and not changing the console cursor position on Win32
         * and Linux seem to be more "natural". */
        fb_ConsoleViewEx( 0, 0, fb_gfx!=NULL );

		/* Foreground drivers can now service the fully initialized mode. */
		if (fb_gfx && fb_gfx->driver && fb_gfx->driver->poll_events)
			fb_gfx->driver->poll_events();
    }

    return fb_ErrorSetNum( FB_RTERROR_OK );
}

FBCALL int fb_GfxScreen
	(
		int mode, int depth, int num_pages,
		int flags, int refresh_rate
	)
{
#ifdef HOST_NUTTX
	int requested_pages = num_pages;
#endif

	if( (mode < 0) || (mode >= NUM_MODES) )
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);

	const MODEINFO *info = &mode_info[mode];

	/* One of the unsupported modes? */
	if( (mode > 0) && (info->w == 0) )
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);

	switch( depth ) {
	case 8:
	case 15:
	case 16:
	case 24:
	case 32:
		/* user's depth overrides default for mode > 13 */
		if( mode <= 13 ) {
			depth = info->depth;
		}
		break;
	default:
		depth = info->depth;
		break;
	}

#ifdef HOST_NUTTX
	if( mode > 0 ) {
		if( !fb_nuttx_gfx_limit_pages(info->w, info->h, depth,
		    requested_pages, info->num_pages, flags == DRIVER_NULL,
		    &num_pages) )
			return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
	} else if( num_pages <= 0 ) {
		num_pages = info->num_pages;
	}
#else
	if( num_pages <= 0 ) {
		num_pages = info->num_pages;
	}
#endif

	FB_LOCK( );
	FB_GRAPHICS_LOCK( );

	int res = set_mode( mode,
	                    info->w, info->h,
	                    depth, info->scanline_size,
	                    num_pages, refresh_rate,
	                    info->palette, info->font,
	                    flags, 0.0,
	                    info->text_w, info->text_h );

	if( res == FB_RTERROR_OK ) {
		FB_LOCK( );
		FB_HANDLE_SCREEN->line_length = 0;
		FB_UNLOCK( );
	}

	FB_GRAPHICS_UNLOCK( );
	FB_UNLOCK( );

	return res;
}

FBCALL int fb_GfxScreenQB( int mode, int visible, int active )
{
	FB_LOCK( );
	FB_GRAPHICS_LOCK( );

	int res = fb_GfxScreen( mode, 0, 0, 0, 0 );
	if( res != FB_RTERROR_OK ) {
		FB_GRAPHICS_UNLOCK( );
		FB_UNLOCK( );
		return res;
	}

	if( visible >= 0 || active >= 0 )
		res = fb_ErrorSetNum( fb_PageSet( visible, active ) );
	else
		res = fb_ErrorSetNum( FB_RTERROR_OK );

	FB_GRAPHICS_UNLOCK( );
	FB_UNLOCK( );
	return res;
}

FBCALL int fb_GfxScreenRes
	(
		int w, int h,
		int depth, int num_pages,
		int flags, int refresh_rate
	)
{
#ifdef HOST_NUTTX
	int requested_pages = num_pages;
#endif

	if ((w <= 0) || (h <= 0))
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);

	switch (depth) {
	case 1:
	case 2:
	case 4:
	case 8:
	case 15:
	case 16:
	case 24:
	case 32:
		break;
	default:
		return fb_ErrorSetNum( FB_RTERROR_ILLEGALFUNCTIONCALL );
	}

#ifdef HOST_NUTTX
	if( !fb_nuttx_gfx_limit_pages(w, h, depth, requested_pages, 1,
	    flags == DRIVER_NULL, &num_pages) )
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
#else
	if( num_pages <= 0 ) {
		num_pages = 1;
	}
#endif

	FB_LOCK( );
	FB_GRAPHICS_LOCK( );

	int res = set_mode( -1,
	                    w, h,
	                    depth, 1,
	                    num_pages, refresh_rate,
	                    FB_PALETTE_256, FB_FONT_8,
	                    flags, 1.0,
	                    w / fb_font[FB_FONT_8].w, h / fb_font[FB_FONT_8].h );

	if( res == FB_RTERROR_OK ) {
		FB_LOCK( );
		FB_HANDLE_SCREEN->line_length = 0;
		FB_UNLOCK( );
	}

	FB_GRAPHICS_UNLOCK( );
	FB_UNLOCK( );

	return res;
}

FBCALL void fb_GfxSetWindowTitle(FBSTRING_ACCESS *title)
{
	size_t copy_length = 0u;
	ssize_t title_length = 0;

	FB_GRAPHICS_LOCK( );

	fb_hMemSet(window_title_buff, 0, WINDOW_TITLE_SIZE);
	if( (title != NULL) && (title->data != NULL) ) {
		title_length = FB_STRSIZE(title);
		if( title_length > 0 ) {
			copy_length = (size_t)title_length;
			if( copy_length >= WINDOW_TITLE_SIZE )
				copy_length = WINDOW_TITLE_SIZE - 1u;
			fb_hMemCpy(window_title_buff, title->data, copy_length);
		}
	}
	fb_window_title = window_title_buff;

	if ((fb_gfx) && (fb_gfx->driver->set_window_title))
		fb_gfx->driver->set_window_title(fb_window_title);

	/* del if temp */
	fb_hStrDelTemp( title );

	FB_GRAPHICS_UNLOCK( );
}

/* end of gfx_screen.c */
