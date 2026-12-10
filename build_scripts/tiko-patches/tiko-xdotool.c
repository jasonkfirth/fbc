/*
    Project: FreeBASIC Tiko Editor qualification
    -------------------------------------------

    File: tiko-xdotool.c

    Purpose:

        Provide the small X11 window and key operations used by the F5
        qualification when a target distribution does not package xdotool.

    Responsibilities:

        * find windows by their title or WM_CLASS
        * send F5 key events to a selected editor window
        * close test terminal windows through WM_DELETE_WINDOW

    This file intentionally does NOT contain:

        * editor build or package logic
        * general purpose keyboard or mouse automation
        * display server startup
*/

/* Expose nanosleep's POSIX declaration under strict C11 compilation. */
#define _POSIX_C_SOURCE 200809L

#include <X11/Xatom.h>
#include <X11/Xlib.h>
#include <X11/keysym.h>
#include <X11/Xutil.h>
#include <X11/extensions/XTest.h>

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int window_matches(Display *display, Window window, const char *mode,
			  const char *pattern, int only_visible)
{
	if (only_visible) {
		XWindowAttributes attributes;
		if (XGetWindowAttributes(display, window, &attributes) == 0 ||
		    attributes.map_state != IsViewable)
			return 0;
	}

	if (strcmp(mode, "--name") == 0) {
		char *window_name = NULL;
		int matches = 0;

		if (XFetchName(display, window, &window_name) != 0 && window_name != NULL) {
			size_t pattern_length = strlen(pattern);
			/* Anchored names keep the editor distinct from its F5 terminal. */
			if (pattern_length > 0 && pattern[0] == '^' &&
			    pattern[pattern_length - 1] == '$') {
				size_t exact_length = pattern_length - 2;
				matches = strlen(window_name) == exact_length &&
					strncmp(window_name, pattern + 1, exact_length) == 0;
			} else if (pattern_length > 0 && pattern[0] == '^') {
				size_t prefix_length = pattern_length - 1;
				matches = strncmp(window_name, pattern + 1, prefix_length) == 0;
			} else {
				matches = strstr(window_name, pattern) != NULL;
			}
			XFree(window_name);
		}
		return matches;
	}

	if (strcmp(mode, "--class") == 0) {
		XClassHint class_hint;
		int matches = 0;

		if (XGetClassHint(display, window, &class_hint) != 0) {
			if (class_hint.res_name != NULL)
				matches = strcmp(class_hint.res_name, pattern) == 0;
			if (!matches && class_hint.res_class != NULL)
				matches = strcmp(class_hint.res_class, pattern) == 0;
			if (class_hint.res_name != NULL)
				XFree(class_hint.res_name);
			if (class_hint.res_class != NULL)
				XFree(class_hint.res_class);
		}
		return matches;
	}

	return 0;
}

static void search_tree(Display *display, Window parent, const char *mode,
		const char *pattern, int only_visible, int *match_count)
{
	Window root;
	Window parent_return;
	Window *children = NULL;
	unsigned int child_count = 0;
	unsigned int index;

	if (XQueryTree(display, parent, &root, &parent_return, &children,
		       &child_count) == 0)
		return;

	for (index = 0; index < child_count; index++) {
		Window child = children[index];

		if (window_matches(display, child, mode, pattern, only_visible)) {
			printf("%lu\n", (unsigned long)child);
			(*match_count)++;
		}
		search_tree(display, child, mode, pattern, only_visible, match_count);
	}

	if (children != NULL)
		XFree(children);
}

static int parse_window_id(const char *text, Window *window)
{
	char *end = NULL;
	unsigned long value;

	errno = 0;
	value = strtoul(text, &end, 0);
	if (errno != 0 || end == text || *end != '\0' || value == 0)
		return 0;

	*window = (Window)value;
	return 1;
}

static void release_modifier_keys(Display *display)
{
	static const KeySym modifier_symbols[] = {
		XK_Shift_L, XK_Shift_R,
		XK_Control_L, XK_Control_R,
		XK_Alt_L, XK_Alt_R,
		XK_ISO_Level3_Shift
	};
	size_t index;

	for (index = 0; index < sizeof(modifier_symbols) / sizeof(modifier_symbols[0]); index++) {
		KeyCode key_code = XKeysymToKeycode(display, modifier_symbols[index]);
		if (key_code != 0)
			XTestFakeKeyEvent(display, key_code, False, CurrentTime);
	}
	XSync(display, False);
}

static int send_key(Display *display, Window window, const char *key_name)
{
	KeySym key_symbol;
	KeyCode key_code;
	struct timespec hold_time;

	if (strcmp(key_name, "F5") != 0)
		return 0;

	key_symbol = XStringToKeysym(key_name);
	key_code = XKeysymToKeycode(display, key_symbol);
	if (key_symbol == NoSymbol || key_code == 0)
		return 0;

	XSetInputFocus(display, window, RevertToParent, CurrentTime);
	XSync(display, False);
	release_modifier_keys(display);
	if (XTestFakeKeyEvent(display, key_code, True, CurrentTime) == 0)
		return 0;
	XSync(display, False);

	/* Hold a key long enough for the emulated keyboard to scan it. */
	hold_time.tv_sec = 0;
	hold_time.tv_nsec = 250000000;
	while (nanosleep(&hold_time, &hold_time) != 0 && errno == EINTR) {
	}

	if (XTestFakeKeyEvent(display, key_code, False, CurrentTime) == 0)
		return 0;
	XSync(display, False);

	return 1;
}

static int close_window(Display *display, Window window)
{
	Atom wm_protocols = XInternAtom(display, "WM_PROTOCOLS", False);
	Atom wm_delete = XInternAtom(display, "WM_DELETE_WINDOW", False);
	Atom *protocols = NULL;
	int protocol_count = 0;
	int supports_delete = 0;
	int index;

	if (XGetWMProtocols(display, window, &protocols, &protocol_count) != 0) {
		for (index = 0; index < protocol_count; index++) {
			if (protocols[index] == wm_delete) {
				supports_delete = 1;
				break;
			}
		}
		if (protocols != NULL)
			XFree(protocols);
	}

	if (supports_delete) {
		XEvent event;
		memset(&event, 0, sizeof(event));
		event.xclient.type = ClientMessage;
		event.xclient.window = window;
		event.xclient.message_type = wm_protocols;
		event.xclient.format = 32;
		event.xclient.data.l[0] = (long)wm_delete;
		event.xclient.data.l[1] = CurrentTime;
		if (XSendEvent(display, window, False, NoEventMask, &event) == 0)
			return 0;
	} else {
		XDestroyWindow(display, window);
	}

	XFlush(display);
	return 1;
}

int main(int argc, char **argv)
{
	Display *display;
	int result = 1;

	display = XOpenDisplay(NULL);
	if (display == NULL) {
		fputs("cannot open the X11 display\n", stderr);
		return 2;
	}

	if (argc == 4 && strcmp(argv[1], "search") == 0) {
		int match_count = 0;
		if (strcmp(argv[2], "--name") != 0 && strcmp(argv[2], "--class") != 0) {
			fputs("search supports --name and --class\n", stderr);
		} else {
			search_tree(display, DefaultRootWindow(display), argv[2], argv[3],
			    0, &match_count);
			result = match_count > 0 ? 0 : 1;
		}
	} else if (argc == 5 && strcmp(argv[1], "search") == 0 &&
		   strcmp(argv[2], "--onlyvisible") == 0) {
		int match_count = 0;
		if (strcmp(argv[3], "--name") != 0 && strcmp(argv[3], "--class") != 0) {
			fputs("search supports --name and --class\n", stderr);
		} else {
			search_tree(display, DefaultRootWindow(display), argv[3], argv[4],
				    1, &match_count);
			result = match_count > 0 ? 0 : 1;
		}
	} else if (argc == 3 && strcmp(argv[1], "windowclose") == 0) {
		Window window;
		if (parse_window_id(argv[2], &window))
			result = close_window(display, window) ? 0 : 1;
	} else if (argc == 3 && strcmp(argv[1], "getwindowname") == 0) {
		Window window;
		char *window_name = NULL;
		if (parse_window_id(argv[2], &window) &&
		    XFetchName(display, window, &window_name) != 0 &&
		    window_name != NULL) {
			puts(window_name);
			XFree(window_name);
			result = 0;
		}
	} else if (argc == 3 && strcmp(argv[1], "getwindowclassname") == 0) {
		Window window;
		XClassHint class_hint;
		if (parse_window_id(argv[2], &window) &&
		    XGetClassHint(display, window, &class_hint) != 0) {
			if (class_hint.res_name != NULL) {
				printf("%s\n", class_hint.res_name);
				XFree(class_hint.res_name);
			}
			if (class_hint.res_class != NULL)
				XFree(class_hint.res_class);
			result = 0;
		}
	} else if (argc >= 5 && strcmp(argv[1], "key") == 0 &&
		   strcmp(argv[2], "--window") == 0) {
		Window window;
		int argument_index = 4;
		while (argument_index < argc && argv[argument_index][0] == '-')
			argument_index++;
		if (parse_window_id(argv[3], &window) && argument_index < argc)
			result = send_key(display, window, argv[argument_index]) ? 0 : 1;
	} else {
		fputs("unsupported xdotool operation\n", stderr);
	}

	XCloseDisplay(display);
	return result;
}

/* end of tiko-xdotool.c */
