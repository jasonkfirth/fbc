/*
 * FreeBASIC gfxlib2: drivers/js/gfx_xpad.c
 * Purpose: Poll browser controllers for GETXPAD and GETJOYSTICK.
 * Responsibilities: Sample one Gamepad, track slot presence and translate
 * its controls to the requested FreeBASIC layout.
 * This file does not own the canvas, SDL events or browser permissions.
 */

#include "../../fb_gfx.h"
#include <emscripten.h>
#include <stdint.h>

#ifndef FB_JS_ENABLE_GAMEPAD_API
#define FB_JS_ENABLE_GAMEPAD_API 1
#endif

#define JS_PAD_SLOTS 16
#define JS_JOY_AXES 8
/* Match the XInput digital trigger threshold on a unit scale. */
#define JS_TRIGGER_THRESHOLD (30.0f / 255.0f)

typedef struct {
	float axes[JS_JOY_AXES];
	float triggers[2];
	uint32_t pressed;
	int axis_count;
	int standard;
} JS_PAD;

/* Both entry points run under the graphics lock. Only the slot history
 * survives a call. A reconnect can reuse an index with a different layout. */
static int js_pad_seen[JS_PAD_SLOTS];

#if FB_JS_ENABLE_GAMEPAD_API
/*
 * Read the sparse browser list once per query. Each pointer refers to a
 * separate field in the caller's temporary sample, so JavaScript need not
 * know C struct padding. Only publish the sample after the entire read.
 * A blocked iframe can throw even when getGamepads is present.
 */
EM_JS(int, fb_js_read_gamepad, (int id, float *axes, int capacity,
		float *triggers, uint32_t *pressed, int *axis_count, int *standard), {
	try {
		if (typeof navigator === 'undefined' || typeof navigator.getGamepads !== 'function')
			return 0;
		var pads = navigator.getGamepads();
		var pad = pads && pads[id];
		if (!pad || !pad.connected)
			return 0;

		var a = pad.axes;
		var b = pad.buttons;
		var count = a ? Math.min(a.length, capacity) : 0;
		var mask = 0;
		var i;
		for (i = 0; i < count; ++i) {
			var axis = a[i];
			HEAPF32[(axes >>> 2) + i] = Number.isFinite(axis)
				? Math.max(-1, Math.min(1, axis)) : 0;
		}

		/* The JS target has a 32-bit INTEGER button mask. Older browser
		 * implementations return numbers in place of GamepadButton objects. */
		for (i = 0; b && i < b.length && i < 32; ++i) {
			var button = b[i];
			if (button == null) continue;
			var value = typeof button === 'number' ? button : button.value;
			if (!Number.isFinite(value)) value = button.pressed ? 1 : 0;
			if (typeof button.pressed === 'boolean' ? button.pressed : value > 0.5)
				mask |= 1 << i;
			if (i === 6 || i === 7)
				HEAPF32[(triggers >>> 2) + i - 6] = Math.max(0, Math.min(1, value));
		}
		HEAPU32[pressed >>> 2] = mask;
		HEAP32[axis_count >>> 2] = count;
		HEAP32[standard >>> 2] = pad.mapping === 'standard' ? 1 : 0;
		return 1;
	} catch (error) {
		return 0;
	}
});
#endif

static int js_pad_poll(int id, JS_PAD *pad)
{
	if (id < 0 || id >= JS_PAD_SLOTS)
		return XPAD_STATUS_MISSING;

#if FB_JS_ENABLE_GAMEPAD_API
	if (fb_js_read_gamepad(id, pad->axes, JS_JOY_AXES, pad->triggers,
			&pad->pressed, &pad->axis_count, &pad->standard)) {
		js_pad_seen[id] = TRUE;
		return XPAD_STATUS_CONNECTED;
	}
#else
	(void)pad;
#endif
	return js_pad_seen[id] ? XPAD_STATUS_DISCONNECTED : XPAD_STATUS_MISSING;
}

/* ------------------------------------------------------------------------- */
/* W3C standard gamepad layout                                               */
/* ------------------------------------------------------------------------- */

static ssize_t js_pad_buttons(const JS_PAD *pad)
{
	/* Browser buttons 6 and 7 are analog triggers, 12 through 15 the hat. */
	static const int mapping[] = {
		XPAD_BUTTON_A, XPAD_BUTTON_B, XPAD_BUTTON_X, XPAD_BUTTON_Y,
		XPAD_BUTTON_L1, XPAD_BUTTON_R1, 0, 0,
		XPAD_BUTTON_SELECT, XPAD_BUTTON_START, XPAD_BUTTON_L3, XPAD_BUTTON_R3,
		0, 0, 0, 0, XPAD_BUTTON_GUIDE
	};
	ssize_t buttons = 0;
	size_t i;

	for (i = 0; i < sizeof(mapping) / sizeof(mapping[0]); ++i) {
		if (pad->pressed & (1u << i))
			buttons |= mapping[i];
	}
	if (pad->triggers[0] > JS_TRIGGER_THRESHOLD)
		buttons |= XPAD_BUTTON_L2;
	if (pad->triggers[1] > JS_TRIGGER_THRESHOLD)
		buttons |= XPAD_BUTTON_R2;
	return buttons;
}

static ssize_t js_pad_dpad(uint32_t pressed)
{
	ssize_t dpad = 0;
	if (pressed & (1u << 12)) dpad |= XPAD_DPAD_UP;
	if (pressed & (1u << 13)) dpad |= XPAD_DPAD_DOWN;
	if (pressed & (1u << 14)) dpad |= XPAD_DPAD_LEFT;
	if (pressed & (1u << 15)) dpad |= XPAD_DPAD_RIGHT;
	return dpad;
}

/* ------------------------------------------------------------------------- */
/* Public polling interfaces                                                 */
/* ------------------------------------------------------------------------- */

FBCALL int fb_GfxGetXPad(int id, ssize_t *buttons,
						float *lstick_x, float *lstick_y,
						float *rstick_x, float *rstick_y,
						float *ltrigger, float *rtrigger, ssize_t *dpad)
{
	JS_PAD pad = { 0 };
	int status;

	FB_GRAPHICS_LOCK( );
	status = js_pad_poll(id, &pad);
	if (status != XPAD_STATUS_CONNECTED)
		fb_hMemSet(&pad, 0, sizeof(pad));

	/* Browser Y grows downwards. GETXPAD uses positive Y for up. */
	if (buttons) *buttons = js_pad_buttons(&pad);
	if (lstick_x) *lstick_x = pad.axes[0];
	if (lstick_y) *lstick_y = -pad.axes[1];
	if (rstick_x) *rstick_x = pad.axes[2];
	if (rstick_y) *rstick_y = -pad.axes[3];
	if (ltrigger) *ltrigger = pad.triggers[0];
	if (rtrigger) *rtrigger = pad.triggers[1];
	if (dpad) *dpad = js_pad_dpad(pad.pressed);
	FB_GRAPHICS_UNLOCK( );

	if (id < 0 || id >= JS_PAD_SLOTS)
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
	fb_ErrorSetNum(FB_RTERROR_OK);
	return status;
}

FBCALL int fb_GfxGetJoystick(int id, ssize_t *buttons,
						   float *a1, float *a2, float *a3, float *a4,
						   float *a5, float *a6, float *a7, float *a8)
{
	JS_PAD pad = { 0 };
	float *axes[JS_JOY_AXES] = { a1, a2, a3, a4, a5, a6, a7, a8 };
	int status;
	int i;

	FB_GRAPHICS_LOCK( );
	status = js_pad_poll(id, &pad);
	if (status != XPAD_STATUS_CONNECTED) {
		if (buttons) *buttons = -1;
		for (i = 0; i < JS_JOY_AXES; ++i) {
			if (axes[i]) *axes[i] = -1000.0f;
		}
		FB_GRAPHICS_UNLOCK( );
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
	}

	if (pad.standard) {
		/* Preserve the JS gamepad layout used by existing BASIC programs. */
		ssize_t dpad = js_pad_dpad(pad.pressed);
		if (buttons) *buttons = js_pad_buttons(&pad);
		if (a1) *a1 = pad.axes[0];
		if (a2) *a2 = -pad.axes[1];
		if (a3) *a3 = pad.triggers[0];
		if (a4) *a4 = pad.axes[2];
		if (a5) *a5 = -pad.axes[3];
		if (a6) *a6 = pad.triggers[1];
		if (a7) *a7 = (dpad & XPAD_DPAD_RIGHT) ? 1.0f : ((dpad & XPAD_DPAD_LEFT) ? -1.0f : 0.0f);
		if (a8) *a8 = (dpad & XPAD_DPAD_DOWN) ? 1.0f : ((dpad & XPAD_DPAD_UP) ? -1.0f : 0.0f);
	} else {
		/* Wheels and flight sticks need their original axis and button order. */
		if (buttons) *buttons = (ssize_t)pad.pressed;
		for (i = 0; i < JS_JOY_AXES; ++i) {
			if (axes[i]) *axes[i] = i < pad.axis_count ? pad.axes[i] : -1000.0f;
		}
	}
	FB_GRAPHICS_UNLOCK( );
	return fb_ErrorSetNum(FB_RTERROR_OK);
}

/* end of drivers/js/gfx_xpad.c */
