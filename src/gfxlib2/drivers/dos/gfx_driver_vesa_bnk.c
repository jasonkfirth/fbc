/* FreeBASIC gfxlib2: gfx_driver_vesa_bnk.c
 * Transfer modified spans across VESA bank boundaries.
 * Clipping and primitive rasterization belong to the drawing routines.
 */

#include "../../fb_gfx.h"
#include "fb_gfx_dos.h"
#include <limits.h>

static int driver_init(char *title, int w, int h, int depth, int refresh_rate, int flags);
static void driver_exit(void);
static void driver_update(void);
static void end_of_driver_update(void);
static void fb_dos_vesa_set_bank_int(void);
static void fb_dos_vesa_set_bank_int_end(void);
extern void fb_dos_vesa_set_bank_pm(void);
extern void fb_dos_vesa_set_bank_pm_end(void);

/* GFXDRIVER */
const GFXDRIVER fb_gfxDriverVESA =
{
	"VESA banked",           /* char *name; */
	driver_init,             /* int (*init)(char *title, int w, int h, int depth, int refresh_rate, int flags); */
	driver_exit,             /* void (*exit)(void); */
	fb_dos_lock,             /* void (*lock)(void); */
	fb_dos_unlock,           /* void (*unlock)(void); */
	fb_dos_set_palette,      /* void (*set_palette)(int index, int r, int g, int b); */
	fb_dos_vga_wait_vsync,   /* void (*wait_vsync)(void); */
	fb_dos_get_mouse,        /* int (*get_mouse)(int *x, int *y, int *z, int *buttons, int *clip); */
	NULL,                    /* int (*get_touch_count)(void); */
	NULL,                    /* int (*get_touch)(int index, int *x, int *y, int *id); */
	fb_dos_set_mouse,        /* void (*set_mouse)(int x, int y, int cursor, int clip); */
	fb_dos_set_window_title, /* void (*set_window_title)(char *title); */
	NULL,                    /* int (*set_window_pos)(int x, int y); */
	fb_dos_vesa_fetch_modes, /* int *(*fetch_modes)(int depth, int *size); */
	NULL,                    /* void (*flip)(void); */
	NULL,                    /* void (*poll_events)(void); */
	NULL,                    /* void (*update)(void); */
	NULL                     /* int (*resize)(int width, int height); */
};

static int data_locked = FALSE;
static void (*fb_dos_vesa_set_bank)(void) = NULL;
static BLITTER *blitter = NULL;
static unsigned char *buffer = NULL;
static size_t buffer_size = 0;

int fb_dos_vesa_bank_number = 0;

static int driver_init(char *title, int w, int h, int depth_arg, int refresh_rate, int flags)
{
	int depth = MAX(8, depth_arg);
	int is_rgb = FALSE;
	int bpp;
	
	fb_dos_detect();
	fb_dos_vesa_detect();
	
	if (flags & DRIVER_OPENGL)
		return -1;
	
	if (!fb_dos.vesa_ok)
		return -1;
	
	if (fb_dos_vesa_set_mode(w, h, depth, FALSE))
		return -1;
	
	vesa_get_pm_functions();
	
	if (fb_dos_vesa_pm_bank_switcher)
		fb_dos_vesa_set_bank = fb_dos_vesa_set_bank_pm;
	else
		fb_dos_vesa_set_bank = fb_dos_vesa_set_bank_int;
	
	if (refresh_rate <= 0)
		refresh_rate = 60;
	
	is_rgb = (depth > 8) && (fb_dos.vesa_mode_info.RedFieldPosition == 0);
	
	if (fb_dos.vesa_mode_info.BlueFieldPosition == 10 || fb_dos.vesa_mode_info.RedFieldPosition == 10)
		bpp = 15;
	else if (fb_dos.vesa_mode_info.BlueFieldPosition == 11 || fb_dos.vesa_mode_info.RedFieldPosition == 11)
		bpp = 16;
	else
		bpp = fb_dos.vesa_mode_info.BitsPerPixel;
	
	if( depth != bpp || is_rgb )
	{
		unsigned int video_height = fb_dos.vesa_mode_info.YResolution;
		unsigned int bytes_per_scanline = fb_dos.vesa_mode_info.BytesPerScanLine;

		blitter = fb_hGetBlitter(bpp, is_rgb);
		if( !blitter )
			return -1;

		if( video_height == 0 || bytes_per_scanline == 0 ||
		    (size_t)video_height > (size_t)-1 / (size_t)bytes_per_scanline )
			return -1;

		buffer_size = (size_t)video_height * (size_t)bytes_per_scanline;
		buffer = malloc( buffer_size );
		if( !buffer )
		{
			buffer_size = 0;
			return -1;
		}
	}
	else
	{
		blitter = NULL;
		buffer = NULL;
	}
	
	fb_dos_lock_data( &fb_dos_vesa_set_bank, sizeof(fb_dos_vesa_set_bank) );
	fb_dos_lock_data( &fb_dos_vesa_pm_info, sizeof(fb_dos_vesa_pm_info) );
	fb_dos_lock_data( &blitter, sizeof(blitter) );
	lock_code( fb_dos_vesa_set_bank_pm, fb_dos_vesa_set_bank_pm_end );
	lock_code( fb_dos_vesa_set_bank_int, fb_dos_vesa_set_bank_int_end );
	if( buffer )
	{
		fb_dos_lock_data( &buffer, sizeof(buffer) );
		fb_dos_lock_data( buffer, buffer_size );
	}
	data_locked = TRUE;

	fb_dos.update = driver_update;
	fb_dos.update_len = (unsigned int)end_of_driver_update - (unsigned int)driver_update;
	fb_dos.set_palette = fb_dos_vesa_set_palette;

	return fb_dos_init(title, w, h, depth, refresh_rate, flags);
}

static void driver_exit(void)
{
	if( data_locked )
	{
			fb_dos_unlock_data( &fb_dos_vesa_set_bank, sizeof(fb_dos_vesa_set_bank) );
			fb_dos_unlock_data( &fb_dos_vesa_pm_info, sizeof(fb_dos_vesa_pm_info) );
			fb_dos_unlock_data( &blitter, sizeof(blitter) );
			unlock_code( fb_dos_vesa_set_bank_pm, fb_dos_vesa_set_bank_pm_end );
			unlock_code( fb_dos_vesa_set_bank_int, fb_dos_vesa_set_bank_int_end );
			data_locked = FALSE;
	}
	
	if( buffer )
	{
		fb_dos_unlock_data( &buffer, sizeof(buffer) );
		fb_dos_unlock_data( buffer, buffer_size );
		free( buffer );
		buffer = NULL;
		buffer_size = 0;
	}
	
	fb_dos_exit();
}

static void fb_dos_vesa_set_bank_int(void)
{
	/* set write bank of window A based on fb_dos_vesa_bank_number */
	if( fb_dos_vesa_bank_number < 0 || fb_dos_vesa_bank_number > USHRT_MAX )
		return;

	fb_dos.regs.x.ax = 0x4F05;
	fb_dos.regs.x.bx = 0;
	fb_dos.regs.x.dx = (unsigned short)fb_dos_vesa_bank_number;
	__dpmi_int(0x10, &fb_dos.regs);
}
static void fb_dos_vesa_set_bank_int_end(void) { }

static void driver_update(void)
{
	unsigned char *source;
	unsigned long bank_size, granularity, base = 0;
	int selected = FALSE;
	unsigned int pitch = fb_dos.vesa_mode_info.BytesPerScanLine;
	unsigned int bytes = (fb_dos.vesa_mode_info.BitsPerPixel + 7u) / 8u;

	if (!fb_gfx || !fb_gfx->dirty || !fb_gfx->framebuffer || !fb_dos_vesa_set_bank ||
	    fb_gfx->scanline_size <= 0 || !bytes || bytes > 4 || fb_dos.w <= 0 ||
	    (unsigned int)fb_dos.w > pitch / bytes || fb_dos.h <= 0 ||
	    (fb_dos.h - 1) / fb_gfx->scanline_size >= fb_gfx->h ||
	    (blitter && (!buffer || fb_gfx->h > fb_dos.vesa_mode_info.YResolution / fb_gfx->scanline_size)) ||
	    (!blitter && fb_gfx->pitch < fb_dos.w * (int)bytes))
		return;
	bank_size = (unsigned long)fb_dos.vesa_mode_info.WinSize * 1024ul;
	granularity = (unsigned long)fb_dos.vesa_mode_info.WinGranularity * 1024ul;
	if (!granularity || granularity > bank_size)
		return;

	if (blitter)
		blitter(buffer, (int)pitch);
	source = blitter ? buffer : fb_gfx->framebuffer;
	if (!source)
		return;

	/* The window size and bank selection granularity are independent.
	 * Keep the selected window until a changed span crosses its end. */
	for (int y = 0; y < fb_dos.h; ++y) {
		int logical = y / fb_gfx->scanline_size;
		if (!fb_gfx->dirty[logical])
			continue;
		FB_DAMAGE_ROW span = fb_hDamageRow(fb_gfx, logical, fb_dos.w);
		unsigned long offset = (unsigned long)y * pitch + (unsigned long)span.left * bytes;
		unsigned long remaining = (unsigned long)(span.right - span.left) * bytes;
		unsigned char *src = source + (blitter ? (size_t)y * pitch :
		                     (size_t)logical * (size_t)fb_gfx->pitch) + (size_t)span.left * bytes;
		/* Preserve bulk DOS transfers when consecutive full rows have
		 * identical source and video pitches. */
		if (remaining == pitch && fb_gfx->scanline_size == 1 &&
		    (blitter || (unsigned int)fb_gfx->pitch == pitch)) {
			while (y + 1 < fb_dos.h && fb_gfx->dirty[y + 1] &&
			       fb_gfx->dirty[y + 1] != FB_DAMAGE_SPAN) {
				remaining += pitch;
				++y;
			}
		}
		while (remaining) {
			if (!selected || offset - base >= bank_size) {
				unsigned long bank = offset / granularity;
				if (bank > USHRT_MAX)
					return;
				fb_dos_vesa_bank_number = (int)bank;
				fb_dos_vesa_set_bank();
				base = bank * granularity;
				selected = TRUE;
			}
			unsigned long available = bank_size - (offset - base);
			unsigned long n = remaining < available ? remaining : available;
			dosmemput(src, (size_t)n, 0xA0000ul + (offset - base));
			src += n;
			offset += n;
			remaining -= n;
		}
	}
}
static void end_of_driver_update(void) { /* do not remove */ }

/* end of gfx_driver_vesa_bnk.c */
