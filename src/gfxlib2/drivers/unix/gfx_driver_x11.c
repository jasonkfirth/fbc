/*
	Project: FreeBASIC gfxlib2
	File: gfx_driver_x11.c
	Purpose: Register the X11 framebuffer driver and present changed scanlines.
	Responsibilities: Bind native helpers, convert pixels, and transfer images.
	This file does not decode input events or implement drawing primitives.
*/

#ifndef DISABLE_X11

#include "../../fb_gfx.h"
#include "fb_gfx_x11.h"
#include "gfx_x11_scale.h"
#include <limits.h>
#include <string.h>
#include <sys/shm.h>

static int driver_init(char *title, int w, int h, int depth, int refresh_rate, int flags);
static int driver_resize(int width, int height);

/* GFXDRIVER */
const GFXDRIVER fb_gfxDriverX11 =
{
	"X11",                  /* char *name; */
	driver_init,            /* int (*init)(char *title, int w, int h, int depth, int refresh_rate, int flags); */
	fb_hX11Exit,            /* void (*exit)(void); */
	fb_hX11Lock,            /* void (*lock)(void); */
	fb_hX11Unlock,          /* void (*unlock)(void); */
	fb_hX11SetPalette,      /* void (*set_palette)(int index, int r, int g, int b); */
	fb_hX11WaitVSync,       /* void (*wait_vsync)(void); */
	fb_hX11GetMouse,        /* int (*get_mouse)(int *x, int *y, int *z, int *buttons, int *clip); */
	fb_hX11GetTouchCount,   /* int (*get_touch_count)(void); */
	fb_hX11GetTouch,        /* int (*get_touch)(int index, int *x, int *y, int *id); */
	fb_hX11SetMouse,        /* void (*set_mouse)(int x, int y, int cursor, int clip); */
	fb_hX11SetWindowTitle,  /* void (*set_window_title)(char *title); */
	fb_hX11SetWindowPos,    /* int (*set_window_pos)(int x, int y); */
	fb_hX11FetchModes,      /* int *(*fetch_modes)(void); */
	NULL,                   /* void (*flip)(void); */
	NULL,                   /* void (*poll_events)(void); */
	NULL,                   /* void (*update)(void); */
	driver_resize           /* int (*resize)(int width, int height); */
};

static XImage *image, *shape_image;
static XImage *scaled_image;
static Pixmap shape_pixmap;
static GC shape_gc;
static XShmSegmentInfo shm_info;
static BLITTER *blitter;
static int is_shm;
static int needs_byte_swap;
static void (*update_mask)(unsigned char *src, unsigned char *mask, int w, int h);

static unsigned int x11_default_depth(void)
{
	int depth = XDefaultDepth(fb_x11.display, fb_x11.screen);

	if (depth <= 0)
		return 0;

	return (unsigned int)depth;
}

static int x11_image_data_size(const XImage *ximage, size_t *data_size)
{
	size_t bytes_per_line;
	size_t height;

	if (!ximage || !data_size || (ximage->bytes_per_line <= 0) ||
	    (ximage->height <= 0))
		return -1;

	bytes_per_line = (size_t)ximage->bytes_per_line;
	height = (size_t)ximage->height;
	if (height > ((size_t)-1 / bytes_per_line))
		return -1;

	*data_size = bytes_per_line * height;
	return 0;
}

static int host_byte_order(void)
{
	const unsigned int value = 1;

	if (*(const unsigned char *)&value)
		return LSBFirst;
	else
		return MSBFirst;
}

static void byte_swap_16(unsigned char *data, int pitch, int w, int h)
{
	int x;
	unsigned char temp;

	for (; h; h--) {
		for (x = 0; x < w; x++) {
			temp = data[(x * 2) + 0];
			data[(x * 2) + 0] = data[(x * 2) + 1];
			data[(x * 2) + 1] = temp;
		}
		data += pitch;
	}
}

static void byte_swap_32(unsigned char *data, int pitch, int w, int h)
{
	int x;
	unsigned char temp;

	for (; h; h--) {
		for (x = 0; x < w; x++) {
			temp = data[(x * 4) + 0];
			data[(x * 4) + 0] = data[(x * 4) + 3];
			data[(x * 4) + 3] = temp;

			temp = data[(x * 4) + 1];
			data[(x * 4) + 1] = data[(x * 4) + 2];
			data[(x * 4) + 2] = temp;
		}
		data += pitch;
	}
}

static void byte_swap_image_region(int y, int h)
{
	unsigned char *data;

	if (!needs_byte_swap)
		return;

	data = (unsigned char *)image->data + (y * image->bytes_per_line);

	if (image->bits_per_pixel == 16)
		byte_swap_16(data, image->bytes_per_line, fb_x11.w, h);
	else if (image->bits_per_pixel == 32)
		byte_swap_32(data, image->bytes_per_line, fb_x11.w, h);
}

static void update_mask_8(unsigned char *pixel, unsigned char *mask, int w, int h)
{
	int x;
	unsigned int b;
	unsigned char *p = pixel;
	
	for(; h; h--) {
		b = 0;
		for (x = 0; x < w; x++) {
			if (*p++ != 0)
				b |= 1 << (x & 0x7);
			if ((x & 0x7) == 0x7) {
				*mask++ = (unsigned char)b;
				b = 0;
			}
		}
		if (w & 0x7)
			*mask++ = (unsigned char)b;
	}
}

static void update_mask_16(unsigned char *pixel, unsigned char *mask, int w, int h)
{
	int x;
	unsigned int b;
	unsigned char *p = pixel;
	unsigned short pixel_value;
	
	for(; h; h--) {
		b = 0;
		for (x = 0; x < w; x++) {
			memcpy(&pixel_value, p, sizeof(pixel_value));
			p += sizeof(pixel_value);
			if (pixel_value != MASK_COLOR_16)
				b |= 1 << (x & 0x7);
			if ((x & 0x7) == 0x7) {
				*mask++ = (unsigned char)b;
				b = 0;
			}
		}
		if (w & 0x7)
			*mask++ = (unsigned char)b;
	}
}

static void update_mask_32(unsigned char *pixel, unsigned char *mask, int w, int h)
{
	int x;
	unsigned int b;
	unsigned char *p = pixel;
	unsigned int pixel_value;
	
	for(; h; h--) {
		b = 0;
		for (x = 0; x < w; x++) {
			memcpy(&pixel_value, p, sizeof(pixel_value));
			p += sizeof(pixel_value);
			if ((pixel_value & ~MASK_A_32) != MASK_COLOR_32)
				b |= 1 << (x & 0x7);
			if ((x & 0x7) == 0x7) {
				*mask++ = (unsigned char)b;
				b = 0;
			}
		}
		if (w & 0x7)
			*mask++ = (unsigned char)b;
	}
}

static int x11_init(void)
{
	XGCValues values;
	int x = 0, y = 0, h, is_rgb = FALSE;
	char *display_name;
	unsigned int depth;
	size_t image_size;
	
	image = NULL;
	scaled_image = NULL;
	shape_image = NULL;
	is_shm = FALSE;
	needs_byte_swap = FALSE;
	
	if ((fb_x11.visual_depth >= 24) && (fb_x11.visual->red_mask == 0xFF))
		is_rgb = TRUE;
	else if ((fb_x11.visual_depth >= 15) && (fb_x11.visual->red_mask == 0x1F))
		is_rgb = TRUE;
	blitter = fb_hGetBlitter(fb_x11.visual_depth, is_rgb);
	if (!blitter)
		return -1;
	depth = x11_default_depth();
	if (depth == 0)
		return -1;
	
	if (!(fb_x11.flags & DRIVER_FULLSCREEN)) {
		x = (XDisplayWidth(fb_x11.display, fb_x11.screen) - fb_x11.w) >> 1;
		y = (XDisplayHeight(fb_x11.display, fb_x11.screen) - fb_x11.h) >> 1;
	}
	fb_hX11InitWindow(x, y);
	
	if (fb_x11.flags & DRIVER_SHAPED_WINDOW) {
		shape_image = XCreateImage(fb_x11.display, fb_x11.visual, 1, XYBitmap,
			0, NULL, fb_hX11Dimension(fb_x11.w),
			fb_hX11Dimension(fb_x11.h), 8, 0);
		if (x11_image_data_size(shape_image, &image_size) != 0)
			return -1;
		shape_image->data = calloc(1, image_size);
		if (!shape_image->data) {
			XDestroyImage(shape_image);
			shape_image = NULL;
			return -1;
		}
		shape_pixmap = XCreateBitmapFromData(fb_x11.display, fb_x11.window,
												 shape_image->data,
												 fb_hX11Dimension(fb_x11.w),
												 fb_hX11Dimension(fb_x11.h));
		values.foreground = 1;
		values.background = 0;											 
		shape_gc = XCreateGC(fb_x11.display, shape_pixmap, GCForeground | GCBackground, &values);
		if (fb_gfx->bpp == 1)
			update_mask = update_mask_8;
		else if (fb_gfx->bpp == 2)
			update_mask = update_mask_16;
		else
			update_mask = update_mask_32;
	}
	
	fb_x11.display_offset = 0;
	display_name = XDisplayName(NULL);
	if (((!display_name[0]) || (display_name[0] == ':') ||
	    (!strncmp(display_name, "unix:", 5))) &&
	    (XShmQueryExtension(fb_x11.display))) {
		if (fb_x11.flags & DRIVER_FULLSCREEN) {
			if (fb_hX11EnterFullscreen(&h)) {
				fb_hX11LeaveFullscreen();
				return -1;
			}
			XReparentWindow(fb_x11.display, fb_x11.window, fb_x11.fswindow, 0, 0);
			fb_hX11RefreshLayout(fb_x11.w, h);
			XMoveResizeWindow(fb_x11.display, fb_x11.fswindow, 0, 0,
				fb_hX11Dimension(fb_x11.view_w),
				fb_hX11Dimension(fb_x11.view_h));
			XMoveResizeWindow(fb_x11.display, fb_x11.window, 0, 0,
				fb_hX11Dimension(fb_x11.view_w),
				fb_hX11Dimension(fb_x11.view_h));
		}
		image = XShmCreateImage(fb_x11.display, fb_x11.visual, depth,
					ZPixmap, 0, &shm_info,
					fb_hX11Dimension(fb_x11.w),
					fb_hX11Dimension(fb_x11.h));
		if (image) {
			shm_info.shmid = -1;
			shm_info.shmaddr = (char *)-1;
			if ((x11_image_data_size(image, &image_size) == 0) &&
			    ((shm_info.shmid = shmget(IPC_PRIVATE, image_size,
			     IPC_CREAT | 0777)) >= 0)) {
				shm_info.shmaddr = shmat(shm_info.shmid, 0, 0);
				if (shm_info.shmaddr != (char *)-1) {
					image->data = shm_info.shmaddr;
					shm_info.readOnly = False;
					is_shm = XShmAttach(fb_x11.display, &shm_info);
					if (!is_shm) {
						shmdt(shm_info.shmaddr);
						shm_info.shmaddr = (char *)-1;
					}
				}
				if (!is_shm)
					shmctl(shm_info.shmid, IPC_RMID, 0);
			}
			if (!is_shm) {
				image->data = NULL;
				XDestroyImage(image);
				image = NULL;
			}
		}
	}
	else if (fb_x11.flags & DRIVER_FULLSCREEN)
		return -1;
	if (!image) {
		is_shm = FALSE;
		image = XCreateImage(fb_x11.display, fb_x11.visual, depth,
				     ZPixmap, 0, NULL, fb_hX11Dimension(fb_x11.w),
				     fb_hX11Dimension(fb_x11.h), 32, 0);
		if (x11_image_data_size(image, &image_size) != 0) {
			if (image)
				XDestroyImage(image);
			image = NULL;
		} else {
			image->data = malloc(image_size);
		}
		if (image && !image->data) {
			XDestroyImage(image);
			image = NULL;
		}
	}
	if (!image)
		return -1;
	
	needs_byte_swap = ((image->bits_per_pixel == 16) || (image->bits_per_pixel == 32)) &&
	                   (image->byte_order != host_byte_order());

	return 0;
}

static int ensure_scaled_image(void)
{
	unsigned int depth;
	size_t image_size;

	if (fb_x11.scale <= 1)
		return 0;

	if (scaled_image &&
	    (scaled_image->width == fb_x11.draw_w) &&
	    (scaled_image->height == fb_x11.draw_h))
		return 0;

	if (scaled_image) {
		XDestroyImage(scaled_image);
		scaled_image = NULL;
	}

	depth = x11_default_depth();
	if (depth == 0)
		return -1;

	scaled_image = XCreateImage(fb_x11.display, fb_x11.visual,
	                            depth,
	                            ZPixmap, 0, NULL,
	                            fb_hX11Dimension(fb_x11.draw_w),
	                            fb_hX11Dimension(fb_x11.draw_h), 32, 0);
	if (!scaled_image)
		return -1;

	if (x11_image_data_size(scaled_image, &image_size) != 0) {
		XDestroyImage(scaled_image);
		scaled_image = NULL;
		return -1;
	}
	scaled_image->data = malloc(image_size);
	if (!scaled_image->data) {
		XDestroyImage(scaled_image);
		scaled_image = NULL;
		return -1;
	}

	return 0;
}

static int scale_image_region(int left, int right, int y, int h)
{
	int scale = fb_x11.scale;
	size_t bytes = (size_t)image->bits_per_pixel / 8;
	size_t pitch;
	int row;

	if (!scaled_image || scale < 2 || !bytes ||
	    image->bits_per_pixel != scaled_image->bits_per_pixel ||
	    left < 0 || right <= left || right > image->width ||
	    y < 0 || h <= 0 || h > image->height || y > image->height - h ||
	    right > scaled_image->width / scale || y + h > scaled_image->height / scale ||
	    image->bytes_per_line <= 0 || scaled_image->bytes_per_line <= 0)
		return FALSE;

	pitch = (size_t)scaled_image->bytes_per_line;
	if ((size_t)right > (size_t)image->bytes_per_line / bytes ||
	    (size_t)right > pitch / bytes / (size_t)scale)
		return FALSE;

	for (row = y; row < y + h; ++row) {
		const unsigned char *src = (unsigned char *)image->data +
			(size_t)row * (size_t)image->bytes_per_line + (size_t)left * bytes;
		unsigned char *dst = (unsigned char *)scaled_image->data +
			((size_t)row * pitch + (size_t)left * bytes) * (size_t)scale;
		fb_hX11ScaleRow(dst, pitch, src, (size_t)(right - left), bytes, scale);
	}
	return TRUE;
}

void fb_hX11WaitUnmapped(Window w)
{
	XEvent e;
	do {
		XMaskEvent(fb_x11.display, StructureNotifyMask, &e);
	} while ((e.type != UnmapNotify) || (e.xmap.event != w));
}

static void x11_exit(void)
{
	if (fb_x11.flags & DRIVER_FULLSCREEN)
		fb_hX11LeaveFullscreen();
	XUnmapWindow(fb_x11.display, fb_x11.window);
	fb_hX11WaitUnmapped(fb_x11.window);
	if (fb_x11.flags & DRIVER_FULLSCREEN) {
		XUnmapWindow(fb_x11.display, fb_x11.fswindow);
	XSync(fb_x11.display, False);
	} else {
		if (!(fb_x11.flags & DRIVER_NO_FRAME)) {
			XUnmapWindow(fb_x11.display, fb_x11.wmwindow);
			fb_hX11WaitUnmapped(fb_x11.wmwindow);
		}
	}
	if (image) {
		if (is_shm) {
			XShmDetach(fb_x11.display, &shm_info);
			shmdt(shm_info.shmaddr);
			shmctl(shm_info.shmid, IPC_RMID, 0);
		}
		XDestroyImage(image);
	}
	if (scaled_image) {
		XDestroyImage(scaled_image);
		scaled_image = NULL;
	}
	if (shape_image) {
		XDestroyImage(shape_image);
		XFreePixmap(fb_x11.display, shape_pixmap);
	}
}

static void x11_update(void)
{
	FB_DAMAGE damage;
	int repeat = fb_gfx->scanline_size;
	int scale = fb_x11.scale > 1 ? fb_x11.scale : 1;

	fb_hX11RefreshLayout(fb_x11.view_w, fb_x11.view_h);
	if (!fb_hDamageBegin(fb_gfx, &damage)) {
		fb_hDamageEnd(fb_gfx, TRUE);
		return;
	}
	if (scale > 1 && ensure_scaled_image()) {
		fb_hDamageEnd(fb_gfx, FALSE);
		return;
	}
	/* A byte-swapped destination must receive fresh native-order rows
	 * before swapping. The X server still needs only the changed spans. */
	if (needs_byte_swap) {
		for (int i = 0; i < fb_gfx->h; ++i)
			if (fb_gfx->dirty[i]) fb_gfx->dirty[i] = TRUE;
	}
	blitter((unsigned char *)image->data, image->bytes_per_line);
	/* Byte swapping is destructive. Only swap freshly converted rows,
	 * even when the transfer rectangle bridges a clean gap. */
	if (needs_byte_swap || shape_image) {
		for (int row = 0; row < fb_gfx->h; ++row) {
			if (!fb_gfx->dirty[row])
				continue;
			byte_swap_image_region(row * repeat, repeat);
			if (shape_image) {
				for (int k = 0; k < repeat; ++k)
					update_mask(fb_gfx->framebuffer + (size_t)row * (size_t)fb_gfx->pitch,
						(unsigned char *)shape_image->data +
						(size_t)(row * repeat + k) * (size_t)shape_image->bytes_per_line,
						fb_x11.w, 1);
			}
		}
	}
	for (int i = 0; i < damage.count; ++i) {
		FB_DAMAGE_RECT r = damage.rect[i];
		int top = r.top * repeat;
		int rows = (r.bottom - r.top) * repeat;
		int x = r.left * scale;
		int y = top * scale;
		unsigned w = fb_hX11ScaledDimension(r.right - r.left, scale);
		unsigned h = fb_hX11ScaledDimension(rows, scale);

		if (shape_image)
			XPutImage(fb_x11.display, shape_pixmap, shape_gc, shape_image,
				r.left, top, r.left, top, fb_hX11Dimension(r.right - r.left),
				fb_hX11Dimension(rows));
		if (scale > 1 && !scale_image_region(r.left, r.right, top, rows)) {
			fb_hDamageEnd(fb_gfx, FALSE);
			return;
		}
		if (is_shm && scale == 1) {
			if (!XShmPutImage(fb_x11.display, fb_x11.window, fb_x11.gc,
				image, x, y, fb_x11.draw_offset_x + x, fb_x11.draw_offset_y + y, w, h, False)) {
				fb_hDamageEnd(fb_gfx, FALSE);
				return;
			}
		} else {
			XPutImage(fb_x11.display, fb_x11.window, fb_x11.gc,
				scale > 1 ? scaled_image : image, x, y,
				fb_x11.draw_offset_x + x, fb_x11.draw_offset_y + y, w, h);
		}
	}
	if (shape_image)
		XShapeCombineMask(fb_x11.display, fb_x11.window, ShapeBounding, 0, 0, shape_pixmap, ShapeSet);
	fb_hDamageEnd(fb_gfx, TRUE);
}

static int driver_init(char *title, int w, int h, int depth_arg, int refresh_rate, int flags)
{
    int depth = MAX(8, depth_arg);
	if (flags & DRIVER_OPENGL)
		return -1;
	fb_hMemSet(&fb_x11, 0, sizeof(fb_x11));
	fb_x11.init = x11_init;
	fb_x11.exit = x11_exit;
	fb_x11.update = x11_update;
	return fb_hX11Init(title, w, h, depth, refresh_rate, flags);
}

/*
	Create the next presentation image before replacing the active image. A
	shared-memory allocation failure falls back to an ordinary XImage so a
	resizable window can keep working when the system's SHM limits are low.
*/
static XImage *create_replacement_image(int width, int height,
									   XShmSegmentInfo *replacement_shm,
									   int *replacement_is_shm)
{
	XImage *replacement = NULL;
	size_t data_size;
	unsigned int depth = x11_default_depth();

	if (depth == 0)
		return NULL;

	memset(replacement_shm, 0, sizeof(*replacement_shm));
	replacement_shm->shmid = -1;
	replacement_shm->shmaddr = (char *)-1;
	*replacement_is_shm = FALSE;

	if (is_shm) {
		replacement = XShmCreateImage(fb_x11.display, fb_x11.visual,
			depth, ZPixmap, 0,
			replacement_shm, fb_hX11Dimension(width),
			fb_hX11Dimension(height));
		if (replacement && (replacement->bytes_per_line > 0) &&
		    (replacement->height > 0) &&
		    ((size_t)replacement->height <= ((size_t)-1 /
		     (size_t)replacement->bytes_per_line))) {
			data_size = (size_t)replacement->bytes_per_line *
				(size_t)replacement->height;
			replacement_shm->shmid = shmget(IPC_PRIVATE, data_size,
				IPC_CREAT | 0777);
			if (replacement_shm->shmid >= 0) {
				replacement_shm->shmaddr = shmat(replacement_shm->shmid, 0, 0);
				if (replacement_shm->shmaddr != (char *)-1) {
					replacement->data = replacement_shm->shmaddr;
					replacement_shm->readOnly = False;
					if (XShmAttach(fb_x11.display, replacement_shm)) {
						*replacement_is_shm = TRUE;
						return replacement;
					}
					shmdt(replacement_shm->shmaddr);
					replacement_shm->shmaddr = (char *)-1;
				}
				shmctl(replacement_shm->shmid, IPC_RMID, 0);
				replacement_shm->shmid = -1;
			}
			/* XShmCreateImage owns the image object, not our shared segment. */
			replacement->data = NULL;
			XDestroyImage(replacement);
			replacement = NULL;
		} else if (replacement) {
			replacement->data = NULL;
			XDestroyImage(replacement);
			replacement = NULL;
		}
	}

	replacement = XCreateImage(fb_x11.display, fb_x11.visual,
		depth, ZPixmap, 0, NULL,
		fb_hX11Dimension(width), fb_hX11Dimension(height), 32, 0);
	if (!replacement)
		return NULL;
	if ((replacement->bytes_per_line <= 0) || (replacement->height <= 0) ||
	    ((size_t)replacement->height > ((size_t)-1 /
	     (size_t)replacement->bytes_per_line))) {
		XDestroyImage(replacement);
		return NULL;
	}
	data_size = (size_t)replacement->bytes_per_line *
		(size_t)replacement->height;
	replacement->data = (char *)malloc(data_size);
	if (!replacement->data) {
		XDestroyImage(replacement);
		return NULL;
	}
	memset(replacement->data, 0, data_size);

	return replacement;
}

/*
	A resize can replace a shared segment only after the X server has finished
	with every queued XShmPutImage request. Synchronize on this exceptional path,
	then release the old segment after the detach request has been processed.
*/
static int driver_resize(int width, int height)
{
	XImage *replacement;
	XShmSegmentInfo replacement_shm;
	int replacement_is_shm;
	int physical_height;

	if ((width <= 0) || (height <= 0) || (image == NULL) ||
	    ((size_t)height > ((size_t)INT_MAX /
	     (size_t)fb_gfx->scanline_size)))
		return -1;
	physical_height = height * fb_gfx->scanline_size;
	replacement = create_replacement_image(width, physical_height,
		&replacement_shm, &replacement_is_shm);
	if (!replacement)
		return -1;
	if (is_shm)
		XShmDetach(fb_x11.display, &shm_info);
	if (is_shm || replacement_is_shm)
		XSync(fb_x11.display, False);
	if (is_shm) {
		shmdt(shm_info.shmaddr);
		shmctl(shm_info.shmid, IPC_RMID, 0);
	}

	XDestroyImage(image);
	image = replacement;
	if (replacement_is_shm) {
		shm_info = replacement_shm;
		/* XShmPutImage reads this descriptor through XImage->obdata later. */
		image->obdata = (char *)&shm_info;
	}
	is_shm = replacement_is_shm;
	if (scaled_image != NULL) {
		XDestroyImage(scaled_image);
		scaled_image = NULL;
	}
	fb_x11.w = width;
	fb_x11.h = physical_height;
	fb_x11.content_w = width;
	fb_x11.content_h = physical_height;
	fb_hX11RefreshLayout(width, physical_height);
	needs_byte_swap = ((image->bits_per_pixel == 16) ||
		(image->bits_per_pixel == 32)) &&
		(image->byte_order != host_byte_order());
	return 0;
}

#endif

/* end of gfx_driver_x11.c */
