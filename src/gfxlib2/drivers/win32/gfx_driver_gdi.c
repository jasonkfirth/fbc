/*
    Project: FreeBASIC Graphics Library
    ------------------------------------

    File: drivers/win32/gfx_driver_gdi.c

    Purpose:

        Present the gfxlib2 framebuffer through Windows GDI.

    Responsibilities:

        - create and configure the GDI backbuffer
        - enumerate display modes and copy changed scanlines

    This file intentionally does NOT contain:

        - portable drawing operations
        - shared window or input event handling
*/

#include "../../fb_gfx.h"
#include "fb_gfx_win32.h"
#include <limits.h>

/* Screen mode entries pack the width and height into one 32-bit value. */
#define SCREENLIST(w, h) ((int)((DWORD)(h) | ((DWORD)(w) << 16)))
#ifndef LWA_COLORKEY
#define LWA_COLORKEY	0x00000001
#endif

static int driver_init(char *title, int w, int h, int depth, int refresh_rate, int flags);
static int *driver_fetch_modes(int depth, int *size);
static int driver_resize(int width, int height);

/* GFXDRIVER */
const GFXDRIVER fb_gfxDriverGDI =
{
	"GDI",                  /* char *name; */
	driver_init,            /* int (*init)(char *title, int w, int h, int depth, int refresh_rate, int flags); */
	fb_hWin32Exit,          /* void (*exit)(void); */
	fb_hWin32Lock,          /* void (*lock)(void); */
	fb_hWin32Unlock,        /* void (*unlock)(void); */
	fb_hWin32SetPalette,    /* void (*set_palette)(int index, int r, int g, int b); */
	fb_hWin32WaitVSync,     /* void (*wait_vsync)(void); */
	fb_hWin32GetMouse,      /* int (*get_mouse)(int *x, int *y, int *z, int *buttons, int *clip); */
	fb_hWin32GetTouchCount, /* int (*get_touch_count)(void); */
	fb_hWin32GetTouch,      /* int (*get_touch)(int index, int *x, int *y, int *id); */
	fb_hWin32SetMouse,      /* void (*set_mouse)(int x, int y, int cursor, int clip); */
	fb_hWin32SetWindowTitle,/* void (*set_window_title)(char *title); */
	fb_hWin32SetWindowPos,  /* int (*set_window_pos)(int x, int y); */
	driver_fetch_modes,     /* int *(*fetch_modes)(int depth, int *size); */
	NULL,                   /* void (*flip)(void); */
	NULL,                   /* void (*poll_events)(void); */
	NULL,                   /* void (*update)(void); */
	driver_resize           /* int (*resize)(int width, int height); */
};

static BITMAPINFO *bitmap_info;
static HPALETTE palette;
static unsigned char *buffer;
static int switched_to_fullscreen;

static void alpha_remover_blitter(unsigned char *dest, int pitch)
{
	unsigned char *d, *s;
	unsigned char *src = fb_gfx->framebuffer;
	unsigned int c;
	char *dirty = fb_gfx->dirty;
	int x, y;

	DBG_ASSERT((fb_win32.depth == 32) && (fb_gfx->scanline_size == 1));

	for (y = 0; y < fb_gfx->h; ++y) {
		if (dirty[y]) {
			FB_DAMAGE_ROW span = fb_hDamageRow(fb_gfx, y, fb_gfx->w);
			s = src + (size_t)span.left * sizeof(c);
			d = dest + (size_t)span.left * sizeof(c);
			for (x = span.left; x < span.right; ++x) {
				memcpy(&c, s, sizeof(c));
				s += sizeof(c);
				c &= ~MASK_A_32;
				memcpy(d, &c, sizeof(c));
				d += sizeof(c);
			}
		}
		src += fb_gfx->pitch;
		dest += pitch;
	}
}

static void gdi_paint(void)
{
	unsigned char *source;
	HDC hdc;

	if (fb_win32.blitter)
		source = buffer;
	else
		source = fb_gfx->framebuffer;

	hdc = GetDC(fb_win32.wnd);
	SelectPalette(hdc, palette, FALSE);
	RealizePalette(hdc);
	SetDIBitsToDevice(hdc, 0, 0, (DWORD)fb_win32.w, (DWORD)fb_win32.h,
			  0, 0, 0, (UINT)fb_win32.h, source, bitmap_info, DIB_RGB_COLORS);
	InvalidateRect(fb_win32.wnd, NULL, FALSE);
	ReleaseDC(fb_win32.wnd, hdc);
}

static int gdi_init(void)
{
	DEVMODE mode;
	DWORD style, ex_style = 0;
	HDC hdc;
	RECT rect;
	LOGPALETTE *lp;
	size_t aligned_width, buffer_size;
	int x, y;
	MONITORINFOEX monitor_info;
	const char *devname = NULL;

	bitmap_info = NULL;
	buffer = NULL;
	palette = NULL;

	monitor_info.cbSize = sizeof(MONITORINFOEX);
	monitor_info.szDevice[0] = '\0';

	if (fb_win32.GetMonitorInfo && fb_win32.monitor && fb_win32.GetMonitorInfo(fb_win32.monitor, (LPMONITORINFO)&monitor_info)) {
		devname = monitor_info.szDevice;
	}

	if (fb_win32.flags & DRIVER_FULLSCREEN) {
		fb_hMemSet(&mode, 0, sizeof(mode));
		mode.dmSize = sizeof(mode);
		mode.dmPelsWidth = (DWORD)fb_win32.w;
		mode.dmPelsHeight = (DWORD)fb_win32.h;
		mode.dmBitsPerPel = (DWORD)fb_win32.depth;
		mode.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_BITSPERPEL;
		if (fb_win32.version >= 0x500) {
			mode.dmDisplayFrequency = (DWORD)fb_win32.refresh_rate;
			mode.dmFields |= DM_DISPLAYFREQUENCY;
		}
		
		if (fb_win32.ChangeDisplaySettingsEx) {
			if (fb_win32.ChangeDisplaySettingsEx(devname, &mode, NULL, CDS_FULLSCREEN, NULL) != DISP_CHANGE_SUCCESSFUL)
				return -1;
		} else if (ChangeDisplaySettings(&mode, CDS_FULLSCREEN) != DISP_CHANGE_SUCCESSFUL) {
			return -1;
		}
		switched_to_fullscreen = 1;
		style = WS_POPUP | WS_CLIPSIBLINGS | WS_CLIPCHILDREN;
	} else {
		style = WS_OVERLAPPEDWINDOW;
		if (!(fb_win32.flags & DRIVER_RESIZABLE))
			style &= ~(DWORD)WS_THICKFRAME;
		if (fb_win32.flags & DRIVER_NO_SWITCH)
			style &= ~(DWORD)WS_MAXIMIZEBOX;
		if (fb_win32.flags & DRIVER_NO_FRAME)
			style = WS_POPUP;
		if (fb_win32.flags & DRIVER_SHAPED_WINDOW) {
			if (fb_win32.version < 0x500)
				return -1;
			ex_style = WS_EX_LAYERED;
		}
	}

	rect.left = rect.top = x = y = 0;
	rect.right = fb_win32.w;
	rect.bottom = fb_win32.h;
	if (!(fb_win32.flags & DRIVER_FULLSCREEN)) {
		/* windowed mode: center window on monitor */
		AdjustWindowRect(&rect, style, 0);
		rect.right -= rect.left;
		rect.bottom -= rect.top;
		if (monitor_info.szDevice[0]) {
			x = monitor_info.rcMonitor.left + ((monitor_info.rcMonitor.right - monitor_info.rcMonitor.left - rect.right) >> 1);
			y = monitor_info.rcMonitor.top + ((monitor_info.rcMonitor.bottom - monitor_info.rcMonitor.top - rect.bottom) >> 1);			
		} else {
			x = (GetSystemMetrics(SM_CXSCREEN) - rect.right) >> 1;
			y = (GetSystemMetrics(SM_CYSCREEN) - rect.bottom) >> 1;
		}
	} else if (monitor_info.szDevice[0]) {
		/* fullscreen with valid monitor_info: place window on proper monitor */
		x = monitor_info.rcMonitor.left;
		y = monitor_info.rcMonitor.top;
	}

	if (fb_hInitWindow(style, ex_style, x, y, rect.right, rect.bottom))
		return -1;
	if (fb_win32.flags & DRIVER_SHAPED_WINDOW) {
		if (!fb_win32.SetLayeredWindowAttributes)
			return -1;
		fb_win32.SetLayeredWindowAttributes(fb_win32.wnd, (fb_win32.depth > 8) ? RGB(255, 0, 255) : 0, 0, LWA_COLORKEY);
	}

	bitmap_info = (BITMAPINFO *)calloc(1, sizeof(BITMAPINFO) + (sizeof(RGBQUAD) * 256));
	if (!bitmap_info)
		return -1;
	bitmap_info->bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
	bitmap_info->bmiHeader.biBitCount = (WORD)fb_win32.depth;
	bitmap_info->bmiHeader.biPlanes = 1;
	bitmap_info->bmiHeader.biWidth = fb_win32.w;
	bitmap_info->bmiHeader.biHeight = -fb_win32.h;
	bitmap_info->bmiHeader.biClrUsed = 256;
	bitmap_info->bmiHeader.biCompression = BI_RGB;

	if ((fb_win32.depth >= 16) || (fb_win32.w & 0x3) || (fb_gfx->scanline_size > 1)) {
		if ((fb_win32.flags & DRIVER_SHAPED_WINDOW) && (fb_win32.depth == 32)) {
			fb_win32.blitter = alpha_remover_blitter;
		}
		else if (fb_win32.depth == 16) {
			fb_win32.blitter = fb_hGetBlitter(15, FALSE);
			if (!fb_win32.blitter)
				return -1;
		}
		else if ((fb_win32.w & 0x3) || (fb_gfx->scanline_size > 1)) {
			fb_win32.blitter = fb_hGetBlitter(fb_win32.depth, FALSE);
			if (!fb_win32.blitter)
				return -1;
		}
		if(fb_win32.blitter) {
			if ((fb_win32.w <= 0) || (fb_win32.h <= 0) || (fb_gfx->bpp <= 0))
				return -1;
			if ((size_t)fb_win32.w > ((size_t)-1 - 3u))
				return -1;
			aligned_width = ((size_t)fb_win32.w + 3u) & ~(size_t)3u;
			if ((size_t)fb_win32.h > ((size_t)-1 / aligned_width))
				return -1;
			buffer_size = aligned_width * (size_t)fb_win32.h;
			if ((size_t)fb_gfx->bpp > ((size_t)-1 / buffer_size))
				return -1;
			buffer_size *= (size_t)fb_gfx->bpp;
			buffer = malloc(buffer_size);
			if (!buffer)
				return -1;
		}
	}

	hdc = GetDC(fb_win32.wnd);
	fb_gfx->refresh_rate = GetDeviceCaps(hdc, VREFRESH);

	lp = (LOGPALETTE *)malloc(sizeof(LOGPALETTE) + (sizeof(PALETTEENTRY) * 256));
	if (!lp) {
		ReleaseDC(fb_win32.wnd, hdc);
		return -1;
	}
	lp->palNumEntries = 256;
	lp->palVersion = 0x300;
	fb_hMemCpy(lp->palPalEntry, fb_win32.palette, sizeof(PALETTEENTRY) * 256);
	palette = CreatePalette(lp);
	free(lp);

	ReleaseDC(fb_win32.wnd, hdc);

	ShowWindow(fb_win32.wnd, SW_SHOWNORMAL);

	return 0;
}

static void gdi_exit(void)
{
	if (buffer)
		free(buffer);
	if (bitmap_info)
		free(bitmap_info);
	if (fb_win32.wnd) {
		DestroyWindow(fb_win32.wnd);
	}
	if(switched_to_fullscreen) {
		switched_to_fullscreen = 0;
		ChangeDisplaySettings(NULL, 0);
	}
	if (palette)
		DeleteObject(palette);
}

#ifdef HOST_MINGW
static unsigned int WINAPI gdi_thread( void *param )
#else
static DWORD WINAPI gdi_thread( LPVOID param )
#endif
{
	HANDLE running_event = param;
	int i, scanline_size;
	unsigned char *source, keystate[256];
	HDC hdc;
	RECT rect;

	if (gdi_init()) return 1;

	SetEvent(running_event);
	fb_win32.is_active = TRUE;
	
	rect.left = 0;
	rect.right = fb_win32.w;

	while (fb_win32.is_running)
	{
		fb_hWin32Lock();
		scanline_size = fb_gfx->scanline_size;
		rect.right = fb_win32.w;

		FB_DAMAGE damage;
		int pending = fb_hDamageBegin(fb_gfx, &damage);
		hdc = (pending || fb_win32.is_palette_changed) ? GetDC(fb_win32.wnd) : NULL;
		if (hdc && fb_win32.is_palette_changed) {
			/* Can't use fb_hMemCpy as structure layout is different :( */
			for (i = 0; i < 256; i++) {
				bitmap_info->bmiColors[i].rgbRed = fb_win32.palette[i].peRed;
				bitmap_info->bmiColors[i].rgbGreen = fb_win32.palette[i].peGreen;
				bitmap_info->bmiColors[i].rgbBlue = fb_win32.palette[i].peBlue;
			}
			/* Update logical palette */
			SetPaletteEntries(palette, 0, 256, fb_win32.palette);
			SelectPalette(hdc, palette, FALSE);
			RealizePalette(hdc);
			fb_win32.is_palette_changed = FALSE;
		}
		int success = !pending || hdc != NULL;
		if (pending && hdc) {
			int pitch = fb_gfx->pitch;
			if (fb_win32.blitter) {
				pitch = (pitch + 3) & ~3;
				fb_win32.blitter(buffer, pitch);
			}
			for (int n = 0; n < damage.count; ++n) {
				FB_DAMAGE_RECT r = damage.rect[n];
				int top = r.top * scanline_size;
				int height = (r.bottom - r.top) * scanline_size;
				source = (fb_win32.blitter ? buffer : fb_gfx->framebuffer) +
				         (size_t)top * (size_t)pitch;
				/* The DIB still has its original stride. The horizontal
				 * source offset is in pixels, not a pointer adjustment. */
				if (SetDIBitsToDevice(hdc, r.left, top, (DWORD)(r.right - r.left),
				        (DWORD)height, r.left, 0, 0, (UINT)height, source,
				        bitmap_info, DIB_RGB_COLORS) != height)
					success = FALSE;
				if (fb_win32.version < 0x500) {
					SetRect(&rect, r.left, top, r.right, top + height);
					InvalidateRect(fb_win32.wnd, &rect, FALSE);
				}
			}
		}
		if (hdc)
			ReleaseDC(fb_win32.wnd, hdc);
		fb_hDamageEnd(fb_gfx, success);

        if( fb_win32.is_active ) {
            GetKeyboardState(keystate);
            for (i = 0; fb_keytable[i][0]; i++) {
                if (fb_keytable[i][2])
                    fb_gfx->key[fb_keytable[i][0]] = ((keystate[fb_keytable[i][1]] & 0x80) |
                                                       (keystate[fb_keytable[i][2]] & 0x80)) ? TRUE : FALSE;
                else
                    fb_gfx->key[fb_keytable[i][0]] = (keystate[fb_keytable[i][1]] & 0x80) ? TRUE : FALSE;
            }
        }

		fb_hHandleMessages();

		fb_hWin32Unlock();

		Sleep(10);
	}

	return 1;
}

static int driver_init(char *title, int w, int h, int depth, int refresh_rate, int flags)
{
	fb_hMemSet(&fb_win32, 0, sizeof(fb_win32));

	if (flags & DRIVER_OPENGL)
		return -1;
	fb_win32.init = gdi_init;
	fb_win32.exit = gdi_exit;
	fb_win32.paint = gdi_paint;
	fb_win32.thread = gdi_thread;

	return fb_hWin32Init(title, w, h, MAX(8, depth), refresh_rate, flags);
}

/*
	Resize the GDI presentation objects after the generic layer has prepared a
	replacement framebuffer.  The caller holds update_lock, so the paint thread
	cannot observe bitmap dimensions that disagree with the active pages.
*/
static int driver_resize(int width, int height)
{
	BLITTER *new_blitter = fb_win32.blitter;
	unsigned char *new_buffer = NULL;
	size_t physical_height, row_bytes, row_pitch, buffer_size;
	RECT window_rect;

	if ((width <= 0) || (height <= 0) || !bitmap_info)
		return -1;
	if ((size_t)height > ((size_t)INT_MAX /
	    (size_t)fb_gfx->scanline_size))
		return -1;
	physical_height = (size_t)height * (size_t)fb_gfx->scanline_size;
	if ((size_t)width > ((size_t)-1 / (size_t)fb_gfx->bpp))
		return -1;
	row_bytes = (size_t)width * (size_t)fb_gfx->bpp;

	/* Indexed DIB rows require four-byte alignment. */
	if (!new_blitter && ((row_bytes & 3u) != 0u)) {
		new_blitter = fb_hGetBlitter(fb_win32.depth, FALSE);
		if (!new_blitter)
			return -1;
	}
	if (new_blitter) {
		if (row_bytes > ((size_t)-1 - 3u))
			return -1;
		row_pitch = (row_bytes + 3u) & ~(size_t)3u;
		if (physical_height > ((size_t)-1 / row_pitch))
			return -1;
		buffer_size = row_pitch * physical_height;
		new_buffer = (unsigned char *)malloc(buffer_size);
		if (!new_buffer)
			return -1;
	}

	free(buffer);
	buffer = new_buffer;
	fb_win32.blitter = new_blitter;
	fb_win32.w = width;
	fb_win32.h = (int)physical_height;
	bitmap_info->bmiHeader.biWidth = width;
	bitmap_info->bmiHeader.biHeight = -(int)physical_height;
	if (GetWindowRect(fb_win32.wnd, &window_rect)) {
		fb_win32.fullw = window_rect.right - window_rect.left;
		fb_win32.fullh = window_rect.bottom - window_rect.top;
	}
	return 0;
}

static int *driver_fetch_modes(int depth, int *size)
{
	int *data = NULL, *newdata;
	DWORD mode = 0;
	int count = 0;
	DEVMODE dm;

	while (EnumDisplaySettings(NULL, mode, &dm)) {
		if ((dm.dmBitsPerPel == (unsigned int)depth) ||
		    (dm.dmBitsPerPel == 15 && depth == 16) ||
		    (dm.dmBitsPerPel == 16 && depth == 15) ||
		    (dm.dmBitsPerPel == 24 && depth == 32) ||
		    (dm.dmBitsPerPel == 32 && depth == 24)) {
			if (count == INT_MAX)
				break;
			++count;
			if ((size_t)count > ((size_t)-1 / sizeof(*newdata))) {
				--count;
				break;
			}
			newdata = realloc(data, (size_t)count * sizeof(*newdata));
			if (!newdata) {
				*size = count - 1;
				return data;
			}
			data = newdata;
			data[count - 1] = SCREENLIST(dm.dmPelsWidth, dm.dmPelsHeight);
		}
		++mode;
	}

	*size = count;
	return data;
}

/* end of gfx_driver_gdi.c */
