/*
    FreeBASIC gfxlib2 Unix joydev backend
    -------------------------------------

    File: gfx_joydev_common.inc

    Purpose:

        Provide GETJOYSTICK support through the Linux joydev-compatible
        character-device interface.

    Responsibilities:

        • discover /dev/input/jsN and /dev/jsN devices
        • poll queued axis and button events without blocking
        • normalize axis data to FreeBASIC's -1.0 through 1.0 range
        • report missing devices using the traditional GETJOYSTICK failure
          values

    This file intentionally does NOT contain:

        • HID descriptor parsing
        • evdev event-device parsing
        • Xbox semantic button mapping
        • force feedback or rumble support

    Platform notes:

        Linux provides this API through joydev.  FreeBSD systems can expose the
        same API through webcamd as /dev/input/jsN.  Keeping this backend in one
        include keeps the ABI assumptions documented in one place while allowing
        each target directory to decide whether the interface is appropriate.
*/

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#if defined(HOST_LINUX)
/* Linux ioctl request codes are 32-bit even where libc uses unsigned long. */
#if defined(__GLIBC__)
#define FB_JOYDEV_IOCTL_COMMAND(request) ((unsigned long)(uint32_t)(request))
#else
#define FB_JOYDEV_IOCTL_COMMAND(request) ((int)(uint32_t)(request))
#endif
#else
#define FB_JOYDEV_IOCTL_COMMAND(request) (request)
#endif

#define FB_JOYDEV_MAX_DEVICES 16
#define FB_JOYDEV_MAX_AXES 8
#define FB_JOYDEV_MAX_BUTTONS 32

#define FB_JOYDEV_EVENT_BUTTON 0x01
#define FB_JOYDEV_EVENT_AXIS   0x02
#define FB_JOYDEV_EVENT_INIT   0x80

#define FB_JOYDEV_GET_VERSION _IOR('j', 0x01, unsigned int)

typedef struct FB_JOYDEV_EVENT_ {
	unsigned int timestamp;
	short value;
	unsigned char type;
	unsigned char number;
} FB_JOYDEV_EVENT;

typedef struct FB_JOYDEV_DEVICE_ {
	int fd;
	dev_t device_number;
	float axis[FB_JOYDEV_MAX_AXES];
	uint32_t buttons;
} FB_JOYDEV_DEVICE;

static FB_JOYDEV_DEVICE fb_joydev[FB_JOYDEV_MAX_DEVICES];
static int fb_joydev_inited;
static time_t fb_joydev_last_scan;

static void fb_joydev_clear_outputs(ssize_t *buttons,
									float *a1, float *a2,
									float *a3, float *a4,
									float *a5, float *a6,
									float *a7, float *a8)
{
	if (buttons)
		*buttons = -1;
	if (a1)
		*a1 = -1000.0f;
	if (a2)
		*a2 = -1000.0f;
	if (a3)
		*a3 = -1000.0f;
	if (a4)
		*a4 = -1000.0f;
	if (a5)
		*a5 = -1000.0f;
	if (a6)
		*a6 = -1000.0f;
	if (a7)
		*a7 = -1000.0f;
	if (a8)
		*a8 = -1000.0f;
}

static float fb_joydev_normalize_axis(short value)
{
	if (value <= -32768)
		return -1.0f;
	if (value >= 32767)
		return 1.0f;
	return (float)value / 32767.0f;
}

static void fb_joydev_close(FB_JOYDEV_DEVICE *joy)
{
	int axis;

	if (joy->fd >= 0)
		close(joy->fd);

	joy->fd = -1;
	joy->device_number = (dev_t)0;
	joy->buttons = 0;
	for (axis = 0; axis < FB_JOYDEV_MAX_AXES; ++axis)
		joy->axis[axis] = -1000.0f;
}

static int fb_joydev_open_path(FB_JOYDEV_DEVICE *joy, const char *prefix, int index)
{
	char device_name[32];
	struct stat status;
	unsigned int version;
	int i;

	if (snprintf(device_name, sizeof(device_name), "%s%d", prefix, index) >=
		(int)sizeof(device_name))
		return FALSE;

	joy->fd = open(device_name, O_RDONLY | O_NONBLOCK);
	if (joy->fd < 0)
		return FALSE;
	if (fstat(joy->fd, &status) != 0) {
		fb_joydev_close(joy);
		return FALSE;
	}
	for (i = 0; i < FB_JOYDEV_MAX_DEVICES; ++i) {
		if ((&fb_joydev[i] != joy) && (fb_joydev[i].fd >= 0) &&
			(fb_joydev[i].device_number == status.st_rdev)) {
			fb_joydev_close(joy);
			return FALSE;
		}
	}
	joy->device_number = status.st_rdev;

	version = 0;
	if ((ioctl(joy->fd, FB_JOYDEV_IOCTL_COMMAND(FB_JOYDEV_GET_VERSION), &version) < 0) ||
		(version < 0x10000)) {
		fb_joydev_close(joy);
		return FALSE;
	}

	return TRUE;
}

static void fb_joydev_scan(void)
{
	static const char *const device_path[] = {
		"/dev/input/js",
		"/dev/js",
		NULL
	};
	FB_JOYDEV_DEVICE *joy;
	int i;
	int j;
	int axis;

	for (i = 0; device_path[i] != NULL; ++i) {
		for (j = 0; j < FB_JOYDEV_MAX_DEVICES; ++j) {
			int slot;

			for (slot = 0; slot < FB_JOYDEV_MAX_DEVICES; ++slot) {
				if (fb_joydev[slot].fd < 0)
					break;
			}
			if (slot >= FB_JOYDEV_MAX_DEVICES)
				return;
			joy = &fb_joydev[slot];
			if (!fb_joydev_open_path(joy, device_path[i], j))
				continue;

			for (axis = 0; axis < FB_JOYDEV_MAX_AXES; ++axis)
				joy->axis[axis] = -1000.0f;

		}
	}
}

static void fb_joydev_init(void)
{
	int i;

	if (fb_joydev_inited)
		return;

	fb_hMemSet(fb_joydev, 0, sizeof(fb_joydev));
	for (i = 0; i < FB_JOYDEV_MAX_DEVICES; ++i)
		fb_joydev[i].fd = -1;

	fb_joydev_inited = TRUE;
	fb_joydev_scan();
	fb_joydev_last_scan = time(NULL);
}

static int fb_joydev_poll(FB_JOYDEV_DEVICE *joy)
{
	FB_JOYDEV_EVENT event;
	ssize_t bytes;

	while ((bytes = read(joy->fd, &event, sizeof(event))) == sizeof(event)) {
		switch (event.type & ~FB_JOYDEV_EVENT_INIT) {
		case FB_JOYDEV_EVENT_AXIS:
			if (event.number < FB_JOYDEV_MAX_AXES)
				joy->axis[event.number] = fb_joydev_normalize_axis(event.value);
			break;

		case FB_JOYDEV_EVENT_BUTTON:
			if (event.number < FB_JOYDEV_MAX_BUTTONS) {
				if (event.value)
					joy->buttons |= (1u << event.number);
				else
					joy->buttons &= ~(1u << event.number);
			}
			break;

		default:
			/* Ignore event types added by newer joydev interfaces. */
			break;
		}
	}

	if ((bytes == 0) || ((bytes < 0) &&
		((errno == ENODEV) || (errno == ENXIO) || (errno == EIO)))) {
		fb_joydev_close(joy);
		return FALSE;
	}

	return TRUE;
}

static void fb_joydev_rescan(void)
{
	time_t now = time(NULL);
	int i;

	if (now == (time_t)-1)
		return;

	/* Missing slots need discovery, but not a filesystem scan on every call. */
	if ((fb_joydev_last_scan != (time_t)-1) &&
		(now >= fb_joydev_last_scan) &&
		((now - fb_joydev_last_scan) < 1))
		return;

	fb_joydev_last_scan = now;
	for (i = 0; i < FB_JOYDEV_MAX_DEVICES; ++i) {
		if (fb_joydev[i].fd >= 0)
			(void)fb_joydev_poll(&fb_joydev[i]);
	}
	fb_joydev_scan();
}

FBCALL int fb_GfxGetJoystick(int id,
							 ssize_t *buttons,
							 float *a1, float *a2,
							 float *a3, float *a4,
							 float *a5, float *a6,
							 float *a7, float *a8)
{
	FB_JOYDEV_DEVICE *joy;

	FB_GRAPHICS_LOCK( );

	fb_joydev_clear_outputs(buttons, a1, a2, a3, a4, a5, a6, a7, a8);

	if ((id < 0) || (id >= FB_JOYDEV_MAX_DEVICES)) {
		FB_GRAPHICS_UNLOCK( );
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
	}

	fb_joydev_init();
	fb_joydev_rescan();

	joy = &fb_joydev[id];
	if (joy->fd < 0) {
		FB_GRAPHICS_UNLOCK( );
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
	}

	if (!fb_joydev_poll(joy)) {
		FB_GRAPHICS_UNLOCK( );
		return fb_ErrorSetNum(FB_RTERROR_ILLEGALFUNCTIONCALL);
	}

	if (a1)
		*a1 = joy->axis[0];
	if (a2)
		*a2 = joy->axis[1];
	if (a3)
		*a3 = joy->axis[2];
	if (a4)
		*a4 = joy->axis[3];
	if (a5)
		*a5 = joy->axis[4];
	if (a6)
		*a6 = joy->axis[5];
	if (a7)
		*a7 = joy->axis[6];
	if (a8)
		*a8 = joy->axis[7];
	if (buttons)
		*buttons = (ssize_t)joy->buttons;

	FB_GRAPHICS_UNLOCK( );
	return fb_ErrorSetNum(FB_RTERROR_OK);
}

/* end of gfx_joydev_common.inc */
