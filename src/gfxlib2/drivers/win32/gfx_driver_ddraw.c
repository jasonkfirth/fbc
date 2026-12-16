/*
 * FreeBASIC gfxlib2: gfx_driver_ddraw.c
 * Purpose: Present graphics through the Windows DirectDraw driver.
 * Responsibilities: DirectDraw surfaces, display modes and DirectInput access.
 * This file does not implement portable drawing or BASIC command parsing.
 */

#include "../../fb_gfx.h"
#include "fb_gfx_win32.h"

#ifndef HOST_CYGWIN

#include <limits.h>
#include <objbase.h>
#include <ddraw.h>
#include <dinput.h>

/* Normally these globals are found in -ldxguid, but we don't link that into
   FB programs because MinGW's libdxguid.a contains lots of other such globals
   and all of them in one object resulting in lots of unnecessary bloat.
   So we declare these manually here. They must be renamed from the originals
   too to prevent collisions with the DirectX/MinGW[-w64] headers. */
#define DX_GUID(id,l,w1,w2,b1,b2,b3,b4,b5,b6,b7,b8) static const GUID id = {l,w1,w2,{b1,b2,b3,b4,b5,b6,b7,b8}}
DX_GUID( fb_IID_IDirectDraw2, 0xB3A6F3E0,0x2B43,0x11CF,0xA2,0xDE,0x00,0xAA,0x00,0xB9,0x33,0x56 );
DX_GUID( fb_GUID_Key,         0x55728220,0xD33C,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00 );
DX_GUID( fb_GUID_SysKeyboard, 0x6F1D2B61,0xD5A0,0x11CF,0xBF,0xC7,0x44,0x45,0x53,0x54,0x00,0x00 );

static int driver_init(char *title, int w, int h, int depth, int refresh_rate, int flags);
static void driver_wait_vsync(void);
static int *driver_fetch_modes(int depth, int *size);

/* GFXDRIVER */
const GFXDRIVER fb_gfxDriverDirectDraw =
{
	"DirectX",              /* char *name; */
	driver_init,            /* int (*init)(char *title, int w, int h, int depth, int refresh_rate, int flags); */
	fb_hWin32Exit,          /* void (*exit)(void); */
	fb_hWin32Lock,          /* void (*lock)(void); */
	fb_hWin32Unlock,        /* void (*unlock)(void); */
	fb_hWin32SetPalette,    /* void (*set_palette)(int index, int r, int g, int b); */
	driver_wait_vsync,      /* void (*wait_vsync)(void); */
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
	NULL                    /* int (*resize)(int width, int height); */
};

typedef struct MODESLIST {
	int depth;
	int size;
	int *data;
	int failed;
#if defined(__SIZEOF_POINTER__) && (__SIZEOF_POINTER__ == 8)
	/* Name the existing 64-bit tail padding without changing the layout. */
	unsigned char tail_padding[4];
#endif
} MODESLIST;

typedef struct DEVENUMDATA {
	GUID guid;
	BOOL success;
} DEVENUMDATA;

static int directx_init(void);
static void directx_exit(void);

/* We don't want to directly link with DDRAW.DLL and DINPUT.DLL,
 * as this way generated exes will not depend on them to run.
 * This will ensure if DirectX is not installed in the system,
 * the programs will still run, fallbacking on the GDI driver.
 */
typedef HRESULT (WINAPI *DIRECTDRAWCREATE)(GUID FAR *lpGUID,LPDIRECTDRAW FAR *lplpDD,IUnknown FAR *pUnkOuter);
typedef HRESULT (WINAPI *DIRECTINPUTCREATE)(HINSTANCE hinst,DWORD dwVersion,LPDIRECTINPUT *lplpDI,LPUNKNOWN pUnkOuter);
typedef HRESULT (WINAPI *DIRECTDRAWENUMERATEEX)(LPDDENUMCALLBACKEX lpCallback,LPVOID lpContext,DWORD dwFlags);

/* Unfortunately c_dfDIKeyboard is a required global variable
 * defined in import library LIBDINPUT.A, and as we're not
 * linking with it, we need to define it here...
 * 
 * ARRAYSIZE won't be defined for really old gcc  
 */
#ifndef ARRAYSIZE
#define ARRAYSIZE(__a) (sizeof(__a)/sizeof(__a[0]))
#endif
 
static DIOBJECTDATAFORMAT fb_dinput_keyboard_object_format[256];
static const DIDATAFORMAT fb_dinput_keyboard_data_format = { sizeof(fb_dinput_keyboard_data_format), sizeof(*fb_dinput_keyboard_object_format),
                                               DIDF_RELAXIS, 256,
                                               ARRAYSIZE(fb_dinput_keyboard_object_format), fb_dinput_keyboard_object_format };
static HMODULE dd_library;
static HMODULE di_library;
static LPDIRECTDRAW2 lpDD = NULL;
static LPDIRECTDRAWSURFACE lpDDS;
static LPDIRECTDRAWSURFACE lpDDS_back;
static LPDIRECTDRAWPALETTE lpDDP;
static LPDIRECTINPUT lpDI;
static LPDIRECTINPUTDEVICE lpDID;
static RECT rect;
static int win_x, win_y, display_offset, wait_vsync = FALSE;
static HANDLE vsync_event = NULL;

static void restore_surfaces(void)
{
	HRESULT result;
	FB_FLASHWINFO fwinfo;

	result = IDirectDrawSurface_IsLost(lpDDS);
	while (result == DDERR_SURFACELOST) {
		/* Restored video memory has no retained pixels. */
		if (fb_gfx && fb_gfx->dirty)
			memset(fb_gfx->dirty, TRUE, (size_t)fb_gfx->h);
		if (lpDDS_back != lpDDS)
			IDirectDrawSurface_Restore(lpDDS_back);
		result = IDirectDrawSurface_Restore(lpDDS);
		if (result == DDERR_WRONGMODE) {
			/* it sucks, we have to recreate all DD objects */
			directx_exit();
			while (directx_init()) {
				directx_exit();
				Sleep(300);
			}

			if (fb_win32.FlashWindowEx) {
				/* stop our window to flash */
				fwinfo.cbSize = sizeof(fwinfo);
				fwinfo.hwnd = fb_win32.wnd;
				fwinfo.dwFlags = 0;
				fb_win32.FlashWindowEx(&fwinfo);
			}
		}
		result = IDirectDrawSurface_IsLost(lpDDS);
	}
}

static void directx_paint(void)
{
	RECT src, dest;
	POINT point;
	HRESULT result;

	if (fb_win32.flags & DRIVER_FULLSCREEN)
		return;

	src.left = src.top = 0;
	src.right = fb_win32.w;
	src.bottom = fb_win32.h;
	point.x = point.y = 0;
	ClientToScreen(fb_win32.wnd, &point);
	GetClientRect(fb_win32.wnd, &dest);
	dest.left += point.x;
	dest.top += point.y;
	dest.right += point.x;
	dest.bottom += point.y;
	do {
		restore_surfaces();
		result = IDirectDrawSurface_Blt(lpDDS, &dest, lpDDS_back, &src, DDBLT_WAIT, NULL);
	} while (result == DDERR_SURFACELOST);
}

static int calc_comp_height( int h )
{
	if( h < 240 )
		return 240;
	else if( h < 480 )
		return 480;
	else if( h < 600 )
		return 600;
	else if( h < 768 )
		return 768;
	else if( h < 1024 )
		return 1024;
	else
		return 0;
}

static BOOL WINAPI ddenum_callback(GUID FAR *lpGUID, LPSTR lpDriverDescription, LPSTR lpDriverName, LPVOID lpContext, HMONITOR hm)
{
	(void)lpDriverDescription;
	(void)lpDriverName;
	if (hm == fb_win32.monitor && lpGUID) {
		((DEVENUMDATA *)lpContext)->guid = *lpGUID;
		((DEVENUMDATA *)lpContext)->success = TRUE;
		return 0;
	} else {
		return 1;
	}
}

static int directx_init(void)
{
	LPDIRECTDRAW lpDD1 = NULL;
	LPDIRECTDRAWCLIPPER lpDDC = NULL;
	GUID *ddGUID = NULL;
	DIRECTDRAWCREATE DirectDrawCreate = NULL;
	DIRECTDRAWENUMERATEEX DirectDrawEnumerateEx = NULL;
	DIRECTINPUTCREATE DirectInputCreate = NULL;
	DDSURFACEDESC desc;
	DDPIXELFORMAT format;
	HRESULT res;
	DWORD style;
	int i, depth, is_rgb = FALSE, height, flags, refresh_rate;
	DEVENUMDATA dev_enum_data;

	lpDD = NULL;
	lpDDS = NULL;
	lpDDS_back = NULL;
	lpDDP = NULL;
	lpDI = NULL;
	lpDID = NULL;

	dd_library = (HMODULE)LoadLibrary("ddraw.dll");
	if (!dd_library)
		return -1;
	di_library = (HMODULE)LoadLibrary("dinput.dll");
	if (!di_library)
		return -1;

	fb_hWin32LoadProcedure(dd_library, "DirectDrawCreate",
	                       (void *)&DirectDrawCreate, sizeof(DirectDrawCreate));
	fb_hWin32LoadProcedure(dd_library, "DirectDrawEnumerateExA",
	                       (void *)&DirectDrawEnumerateEx,
	                       sizeof(DirectDrawEnumerateEx));
	fb_hWin32LoadProcedure(di_library, "DirectInputCreateA",
	                       (void *)&DirectInputCreate,
	                       sizeof(DirectInputCreate));
	
	dev_enum_data.success = FALSE;
	
	if (!(fb_win32.flags & DRIVER_FULLSCREEN) || (fb_win32.monitor == NULL) || !DirectDrawEnumerateEx ||
	    (DirectDrawEnumerateEx(ddenum_callback, &dev_enum_data, DDENUM_ATTACHEDSECONDARYDEVICES) != DD_OK) ||
	    !dev_enum_data.success ) {
		ddGUID = NULL;
	} else {
		ddGUID = &dev_enum_data.guid;
	}
	
	if ((!DirectDrawCreate) || (DirectDrawCreate(ddGUID, &lpDD1, NULL) != DD_OK))
		return -1;
	res = IDirectDraw_QueryInterface(lpDD1, &fb_IID_IDirectDraw2, (void **)&lpDD);
	IDirectDraw_Release(lpDD1);
	if (res != DD_OK)
		return -1;
	if ((!DirectInputCreate) || (DirectInputCreate(fb_win32.hinstance, 0x0300, &lpDI, NULL) != DI_OK))
		return -1;

	rect.left = rect.top = 0;
	rect.right = fb_win32.w;
	rect.bottom = fb_win32.h;

	if (fb_win32.flags & DRIVER_FULLSCREEN) {
		refresh_rate = fb_win32.refresh_rate;
		if (fb_win32.version < 0x500)
			refresh_rate = 0;

		if (fb_hInitWindow(WS_POPUP, 0, 0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)))
			return -1;
		if (IDirectDraw2_SetCooperativeLevel(lpDD, fb_win32.wnd, DDSCL_ALLOWREBOOT | DDSCL_FULLSCREEN | DDSCL_EXCLUSIVE) != DD_OK)
			return -1;

		height = fb_win32.h;
		while( 1 )
		{
			flags = ((fb_win32.w == 320) && (height == 200) && (fb_win32.depth == 8)) ? DDSDM_STANDARDVGAMODE : 0;

			if (IDirectDraw2_SetDisplayMode(lpDD, (DWORD)fb_win32.w, (DWORD)height,
							(DWORD)fb_win32.depth, (DWORD)refresh_rate, (DWORD)flags) == DD_OK)
				break;

			depth = fb_win32.depth;
			switch (fb_win32.depth)
			{
				case 15: depth = 16; break;
				case 16: depth = 15; break;
				case 24: depth = 32; break;
				case 32: depth = 24; break;
				default:
					break;
			}

			if ((depth == fb_win32.depth) ||
			    (IDirectDraw2_SetDisplayMode(lpDD, (DWORD)fb_win32.w, (DWORD)height,
							 (DWORD)depth, (DWORD)refresh_rate, (DWORD)flags) != DD_OK))
			{
				height = calc_comp_height( height );
				if( height == 0 )
					return -1;
			} else {
				break;
			}
		}
		display_offset = ((height - fb_win32.h) >> 1);
	} else {
		if (fb_win32.flags & DRIVER_NO_FRAME) {
			style = WS_POPUP;
		} else {
			style = (WS_OVERLAPPEDWINDOW & ~WS_THICKFRAME);
			if (fb_win32.flags & DRIVER_NO_SWITCH)
				style &= ~(DWORD)WS_MAXIMIZEBOX;
		}
		AdjustWindowRect(&rect, style, 0);
		rect.right -= rect.left;
		rect.bottom -= rect.top;
		if (fb_hInitWindow(style, 0, win_x, win_y, rect.right, rect.bottom))
			return -1;
		if (IDirectDraw2_SetCooperativeLevel(lpDD, fb_win32.wnd, DDSCL_NORMAL) != DD_OK)
			return -1;
		if (IDirectDraw2_CreateClipper(lpDD, 0, &lpDDC, NULL) != DD_OK)
			return -1;
		if (IDirectDrawClipper_SetHWnd(lpDDC, 0, fb_win32.wnd) != DD_OK)
			return -1;
		display_offset = 0;
	}

	fb_hMemSet(&desc, 0, sizeof(DDSURFACEDESC));
	desc.dwSize = sizeof(desc);
	desc.dwFlags = DDSD_CAPS;
	desc.ddsCaps.dwCaps = DDSCAPS_PRIMARYSURFACE;
	if (IDirectDraw2_CreateSurface(lpDD, &desc, &lpDDS, NULL) != DD_OK)
		return -1;

	if (!(fb_win32.flags & DRIVER_FULLSCREEN)) {
		if (IDirectDrawSurface_SetClipper(lpDDS, lpDDC) != DD_OK)
			return -1;
		fb_hMemSet(&desc, 0, sizeof(DDSURFACEDESC));
		desc.dwSize = sizeof(desc);
		desc.dwFlags = DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH;
		desc.dwWidth = (DWORD)fb_win32.w;
		desc.dwHeight = (DWORD)fb_win32.h;
		desc.ddsCaps.dwCaps = DDSCAPS_OFFSCREENPLAIN | DDSCAPS_VIDEOMEMORY;
		if (IDirectDraw2_CreateSurface(lpDD, &desc, &lpDDS_back, 0) != DD_OK)
			return -1;
	} else {
		lpDDS_back = lpDDS;
	}

	format.dwSize = sizeof(format);
	if (IDirectDrawSurface_GetPixelFormat(lpDDS, &format) != DD_OK)
		return -1;
	if (!(format.dwFlags & DDPF_RGB))
		return -1;

	if (format.dwRGBBitCount == 8) {
		if (IDirectDraw2_CreatePalette(lpDD, DDPCAPS_8BIT | DDPCAPS_INITIALIZE | DDPCAPS_ALLOW256,
					      fb_win32.palette, &lpDDP, NULL) != DD_OK)
			return -1;
		IDirectDrawSurface_SetPalette(lpDDS, lpDDP);
		fb_win32.is_palette_changed = FALSE;
	}

	if (format.dwRGBBitCount > (DWORD)INT_MAX)
		return -1;
	depth = (int)format.dwRGBBitCount;
	if ((format.dwRGBBitCount == 16) && (format.dwGBitMask == 0x03E0))
		depth = 15;
	if ((format.dwRGBBitCount >= 24) && (format.dwRBitMask == 0xFF))
		is_rgb = TRUE;
	else if ((format.dwRGBBitCount >= 16) && (format.dwRBitMask == 0x1F))
		is_rgb = TRUE;
	fb_win32.blitter = fb_hGetBlitter(depth, is_rgb);
	if (!fb_win32.blitter)
		return -1;

	IDirectDraw2_GetMonitorFrequency(lpDD, (LPDWORD)&fb_gfx->refresh_rate);

	vsync_event = CreateEvent(NULL, TRUE, FALSE, NULL);

	for (i = 0; i < 256; i++) {
		fb_dinput_keyboard_object_format[i].pguid = &fb_GUID_Key;
		fb_dinput_keyboard_object_format[i].dwOfs = (DWORD)i;
		fb_dinput_keyboard_object_format[i].dwType = 0x8000000Cu | ((DWORD)i << 8);
		fb_dinput_keyboard_object_format[i].dwFlags = 0;
	}
	if (IDirectInput_CreateDevice(lpDI, &fb_GUID_SysKeyboard, &lpDID, NULL) != DI_OK)
		return -1;
	if (IDirectInputDevice_SetDataFormat(lpDID, &fb_dinput_keyboard_data_format) != DI_OK)
		return -1;
	if (IDirectInputDevice_Acquire(lpDID) != DI_OK)
		return -1;

	ShowWindow(fb_win32.wnd, SW_SHOWNORMAL);

	return 0;
}

static void directx_exit(void)
{
	DDBLTFX bltfx;
	RECT window_rect;

	if (!(fb_win32.flags & DRIVER_FULLSCREEN)) {
		GetWindowRect(fb_win32.wnd, &window_rect);
		win_x = window_rect.left;
		win_y = window_rect.top;
	}

	if (lpDI) {
		if (lpDID) {
			IDirectInputDevice_Unacquire(lpDID);
			IDirectInputDevice_Release(lpDID);
			lpDID = NULL;
		}
		IDirectInput_Release(lpDI);
		lpDI = NULL;
	}

	if (lpDD) {
		if ((fb_win32.flags & DRIVER_FULLSCREEN) && lpDDS) {
			bltfx.dwSize = sizeof(bltfx);
			bltfx.dwDDFX = 0;
			bltfx.dwFillColor = 0;
			/* Use the mode's surface rectangle, initialized by directx_init.
			   Window coordinates are unavailable on this fullscreen path. */
			IDirectDrawSurface_Blt(lpDDS, &rect, NULL, NULL, DDBLT_COLORFILL, &bltfx);
		}

		if (lpDDS) {
			IDirectDrawSurface_Release(lpDDS);
			lpDDS = NULL;
		}
		if ((!(fb_win32.flags & DRIVER_FULLSCREEN)) && (lpDDS_back)) {
			IDirectDrawSurface_Release(lpDDS_back);
			lpDDS_back = NULL;
		}

		if (fb_win32.flags & DRIVER_FULLSCREEN) {
			IDirectDraw2_RestoreDisplayMode(lpDD);
			IDirectDraw2_SetCooperativeLevel(lpDD, fb_win32.wnd, DDSCL_NORMAL);
		}
		IDirectDraw2_Release(lpDD);
		lpDD = NULL;
	}
	if (fb_win32.wnd) {
		DestroyWindow(fb_win32.wnd);
		fb_win32.wnd = NULL;
	}
	if (dd_library) {
		FreeLibrary(dd_library);
		dd_library = NULL;
	}
	if (di_library) {
		FreeLibrary(di_library);
		di_library = NULL;
	}
	if (vsync_event) {
		CloseHandle(vsync_event);
		vsync_event = NULL;
	}
}

#ifdef HOST_MINGW
static unsigned int WINAPI directx_thread( void *param )
#else
static DWORD WINAPI directx_thread( LPVOID param )
#endif
{
	HANDLE running_event = param;
	DDSURFACEDESC desc;
	HRESULT result;
	unsigned char keystate[256];
	int i;

	if (directx_init()) return 1;

	SetEvent(running_event);
	fb_win32.is_active = TRUE;

	while (fb_win32.is_running)
	{
		Sleep(10);
		
		fb_hWin32Lock();
		
		if (wait_vsync) {
			WaitForSingleObject(vsync_event, 20);
			wait_vsync = FALSE;
		}
		
		if ((fb_win32.is_active) || (!(fb_win32.flags & DRIVER_FULLSCREEN))) {
			if (fb_win32.is_palette_changed && lpDDP) {
				IDirectDrawPalette_SetEntries(lpDDP, 0, 0, 256, fb_win32.palette);
				fb_win32.is_palette_changed = FALSE;
			}
			restore_surfaces();
			FB_DAMAGE damage;
			if (fb_hDamageBegin(fb_gfx, &damage)) {
				desc.dwSize = sizeof(desc);
				result = IDirectDrawSurface_Lock(lpDDS_back, NULL, &desc,
					DDLOCK_WAIT | DDLOCK_SURFACEMEMORYPTR, NULL);
				if (result == DD_OK) {
					fb_win32.blitter((unsigned char *)desc.lpSurface +
					                 display_offset * desc.lPitch, desc.lPitch);
					result = IDirectDrawSurface_Unlock(lpDDS_back, desc.lpSurface);
				}
				if (result == DD_OK && !(fb_win32.flags & DRIVER_FULLSCREEN)) {
					POINT origin = { 0, 0 };
					RECT client;
					if (!ClientToScreen(fb_win32.wnd, &origin) ||
					    !GetClientRect(fb_win32.wnd, &client) ||
					    client.right != fb_win32.w || client.bottom != fb_win32.h) {
						directx_paint();
					} else {
						for (int n = 0; n < damage.count; ++n) {
							FB_DAMAGE_RECT r = damage.rect[n];
							RECT src, dst;
							SetRect(&src, r.left, r.top * fb_gfx->scanline_size,
							        r.right, r.bottom * fb_gfx->scanline_size);
							dst = src;
							OffsetRect(&dst, origin.x, origin.y);
							result = IDirectDrawSurface_Blt(lpDDS, &dst, lpDDS_back, &src, DDBLT_WAIT, NULL);
							if (result != DD_OK) break;
						}
					}
				}
				fb_hDamageEnd(fb_gfx, result == DD_OK);
			} else
				fb_hDamageEnd(fb_gfx, TRUE);
		}

        if( fb_win32.is_active ) {
            result = IDirectInputDevice_GetDeviceState(lpDID, 256, keystate);
            if ((result == DIERR_NOTACQUIRED) || (result == DIERR_INPUTLOST))
                IDirectInputDevice_Acquire(lpDID);
            else {
                /* Simplicistic way to deal with extended scancodes */
                for (i = 0; i < 128; i++)
                    fb_gfx->key[i] = ((keystate[i] | keystate[i + 128]) & 0x80) ? TRUE : FALSE;
            }
        }

		fb_hHandleMessages();

		fb_hWin32Unlock();
	}

	return 1;
}

static int driver_init(char *title, int w, int h, int depth, int refresh_rate, int flags)
{
	fb_hMemSet(&fb_win32, 0, sizeof(fb_win32));

	if (flags & (DRIVER_OPENGL | DRIVER_SHAPED_WINDOW))
		return -1;
	fb_win32.init = directx_init;
	fb_win32.exit = directx_exit;
	fb_win32.paint = directx_paint;
	fb_win32.thread = directx_thread;

	win_x = (GetSystemMetrics(SM_CXSCREEN) - w) >> 1;
	win_y = (GetSystemMetrics(SM_CYSCREEN) - h) >> 1;

	return fb_hWin32Init(title, w, h, MAX(8, depth), refresh_rate, flags);
}

static void driver_wait_vsync(void)
{
	ResetEvent(vsync_event);
	fb_hWin32Lock();
	wait_vsync = TRUE;
	fb_hWin32Unlock();
	IDirectDraw2_WaitForVerticalBlank(lpDD, DDWAITVB_BLOCKBEGIN, 0);
	/* Signal vsync to updater thread */
	SetEvent(vsync_event);
}

static HRESULT CALLBACK fetch_modes_callback(LPDDSURFACEDESC desc, LPVOID data)
{
	MODESLIST *modes = (MODESLIST *)data;
	DWORD pixel_depth = desc->ddpfPixelFormat.dwRGBBitCount;
	DWORD packed_dimensions;
	int depth;

	if (pixel_depth > (DWORD)INT_MAX)
		return DDENUMRET_OK;
	depth = (int)pixel_depth;

	if ((depth == 16) && (desc->ddpfPixelFormat.dwGBitMask == 0x03E0))
		depth = 15;
	if (depth == modes->depth) {
		int *newdata;
		if (modes->size == INT_MAX) {
			modes->failed = TRUE;
			return DDENUMRET_CANCEL;
		}
		modes->size++;
		if ((size_t)modes->size > ((size_t)-1 / sizeof(*newdata))) {
			modes->size--;
			modes->failed = TRUE;
			return DDENUMRET_CANCEL;
		}
		newdata = (int *)realloc(modes->data, (size_t)modes->size * sizeof(*newdata));
		if (newdata == NULL) {
			modes->size--;
			modes->failed = TRUE;
			return DDENUMRET_CANCEL;
		}
		modes->data = newdata;
		packed_dimensions = (desc->dwWidth << 16) | desc->dwHeight;
		modes->data[modes->size - 1] = (int)packed_dimensions;
	}

	return DDENUMRET_OK;
}

static int *driver_fetch_modes(int depth, int *size)
{
	MODESLIST modes = {
		.depth = depth,
		.size = 0,
		.data = NULL,
		.failed = FALSE
	};
	LPDIRECTDRAW dd1;
	LPDIRECTDRAW2 dd2;
	DIRECTDRAWCREATE DirectDrawCreate = NULL;
	HMODULE library = NULL;
	HRESULT res;

	if (!lpDD) {
		library = (HMODULE)LoadLibrary("ddraw.dll");
		if (!library)
			return NULL;
		fb_hWin32LoadProcedure(library, "DirectDrawCreate",
		                       (void *)&DirectDrawCreate,
		                       sizeof(DirectDrawCreate));
		if ((!DirectDrawCreate) || (DirectDrawCreate(NULL, &dd1, NULL) != DD_OK)) {
			FreeLibrary(library);
			return NULL;
		}
		res = IDirectDraw_QueryInterface(dd1, &fb_IID_IDirectDraw2, (void **)&dd2);
		IDirectDraw_Release(dd1);
		if (res != DD_OK) {
			FreeLibrary(library);
			return NULL;
		}
	} else {
		dd2 = lpDD;
	}
	if ((IDirectDraw2_EnumDisplayModes(dd2, DDEDM_STANDARDVGAMODES, NULL, (LPVOID)&modes, fetch_modes_callback) != DD_OK) ||
	    modes.failed) {
		free(modes.data);
		modes.data = NULL;
		modes.size = 0;
	}

	if (!lpDD) {
		IDirectDraw_Release(dd2);
		FreeLibrary(library);
	}

	*size = modes.size;
	return modes.data;
}

#endif /* HOST_CYGWIN */

/* end of gfx_driver_ddraw.c */
