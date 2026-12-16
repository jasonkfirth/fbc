/*
 * FreeBASIC gfxlib2: android/gfx_android.c
 * Purpose: Bind software graphics and input to the NativeActivity surface.
 * Responsibilities: Surface lifetime, presentation, input and IME requests.
 * This file does not own application widgets or compiler syntax.
 * Native callbacks and the application thread share state under fb_android.mutex.
 */
#include "fb_gfx_android.h"

#include <android/api-level.h>
#include <limits.h>
#include <android/keycodes.h>
#include <android/log.h>
#include <android/native_window_jni.h>
#include <android/native_activity.h>
#include <jni.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "gfx_android_damage.h"
#include "gfx_android_pacing.h"
#include "gfx_android_joystick_devices.inc"

#define FB_ANDROID_LOG_TAG "FreeBASIC"
#define FB_ANDROID_CONSOLE_LINES 256
#define FB_ANDROID_CONSOLE_COLS 256
#define FB_ANDROID_FONT_W 6
#define FB_ANDROID_FONT_H 8
#define FB_ANDROID_KEYBOARD_BUTTON_W 56
#define FB_ANDROID_KEYBOARD_BUTTON_H 40
#define FB_ANDROID_TOUCH_MAX 16
#define FB_ANDROID_GAMEPAD_MAX 16
#define FB_ANDROID_GAMEPAD_TRIGGER_BUTTON_THRESHOLD 0.20f
#define FB_ANDROID_GAMEPAD_HAT_THRESHOLD 0.50f

#ifndef ANATIVEACTIVITY_SHOW_SOFT_INPUT_IMPLICIT
#define ANATIVEACTIVITY_SHOW_SOFT_INPUT_IMPLICIT 0x00000001
#endif

#ifndef ANATIVEACTIVITY_SHOW_SOFT_INPUT_FORCED
#define ANATIVEACTIVITY_SHOW_SOFT_INPUT_FORCED 0x00000002
#endif

#ifndef AWINDOW_FLAG_ALT_FOCUSABLE_IM
#define AWINDOW_FLAG_ALT_FOCUSABLE_IM 0x00020000
#endif

#ifndef ANATIVEACTIVITY_HIDE_SOFT_INPUT_IMPLICIT_ONLY
#define ANATIVEACTIVITY_HIDE_SOFT_INPUT_IMPLICIT_ONLY 0x00000001
#endif

#ifndef ANATIVEACTIVITY_HIDE_SOFT_INPUT_NOT_ALWAYS
#define ANATIVEACTIVITY_HIDE_SOFT_INPUT_NOT_ALWAYS 0x00000002
#endif

#ifndef INPUT_METHOD_MANAGER_HIDE_NOT_ALWAYS
#define INPUT_METHOD_MANAGER_HIDE_NOT_ALWAYS 0x00000002
#endif

#ifndef AMOTION_EVENT_ACTION_POINTER_INDEX_MASK
#define AMOTION_EVENT_ACTION_POINTER_INDEX_MASK 0x0000ff00
#endif

#ifndef AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT
#define AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT 8
#endif

#define ANDROID_R_ID_CONTENT 0x01020002
#define FB_ANDROID_INPUT_VIEW_ID 0x0fb60001
#define FB_ANDROID_INPUT_TYPE_TEXT 0x00000001
#define FB_ANDROID_INPUT_TYPE_TEXT_FLAG_MULTI_LINE 0x00020000
#define FB_ANDROID_INPUT_TYPE_TEXT_FLAG_NO_SUGGESTIONS 0x00080000
#define FB_ANDROID_IME_ACTION_NONE 0x00000001
#define FB_ANDROID_IME_FLAG_NO_EXTRACT_UI 0x10000000
#define FB_ANDROID_INPUT_BACKSPACE_PAD "        " "        " "        " "        "


typedef struct FB_ANDROID_GAMEPAD_STATE
{
	int device_id;
	int seen;
	int connected;
	ssize_t buttons;
	ssize_t dpad;
	float axis[8];
	float left_trigger;
	float right_trigger;
} FB_ANDROID_GAMEPAD_STATE;

/*
	Android device IDs are sparse and can change after unplugging.  Keep public
	GETXPAD slots separate from those IDs so a removed slot can be reused.
*/

typedef struct FB_ANDROID_TOUCH_STATE
{
	int active;
	int id;
	int x;
	int y;
} FB_ANDROID_TOUCH_STATE;

typedef struct FB_ANDROID_GFX_STATE
{
	pthread_mutex_t mutex;
	ANativeActivity *activity;
	ANativeWindow *window;
	int active;
	int width;
	int height;
	int depth;
	int refresh_rate;
	int mouse_x;
	int mouse_y;
	int mouse_z;
	int mouse_buttons;
	int mouse_latched_buttons;
	int window_width;
	int window_height;
	int opengl;
	BLITTER *blitter;
	unsigned char *scale_buffer;
	size_t scale_buffer_size;
	/* Only the display mutex owner may change the saved image or costs.
	 * For 32-bit pages scale_buffer holds either the source image or,
	 * when downsampling, the visible pixels in native window format. */
	FB_ANDROID_POST_COST post_cost;
	int image_valid;
	int image_width, image_height;
	int image_x, image_y;
	int image_button_visible, image_button_down, image_keyboard_visible;
	int image_scale, image_skip;
	/* Allocated only for separated changes. This image excludes the
	 * keyboard overlay, which is composited on the native window. */
	uint32_t *converted;
	size_t converted_bytes;
	int converted_valid;
	int started;
	int resumed;
	int focused;
	unsigned surface_generation;
	int render_suspended;
	int console_enabled;
	int console_has_output;
	char console[FB_ANDROID_CONSOLE_LINES][FB_ANDROID_CONSOLE_COLS];
	int console_line;
	int console_col;
	int keyboard_button_visible;
	int keyboard_button_down;
	int keyboard_enabled;
	int keyboard_visible;
	int pending_keyboard_visible;
	int display_locked;
	/* Only an APK with the flush hook can service deferred drawing.
	 * The display mutex protects both flags and the page being posted. */
	int looper_present;
	int post_pending;
	jobject input_view;
	char *input_text;
	int managed_input;
	FB_ANDROID_TOUCH_STATE touch[FB_ANDROID_TOUCH_MAX];
	FB_ANDROID_GAMEPAD_STATE gamepad[FB_ANDROID_GAMEPAD_MAX];
} FB_ANDROID_GFX_STATE;

static FB_ANDROID_GFX_STATE fb_android =
{
	.mutex = PTHREAD_MUTEX_INITIALIZER,
	.activity = NULL,
	.window = NULL,
	.active = 0,
	.width = 0,
	.height = 0,
	.depth = 0,
	.refresh_rate = 60,
	.mouse_x = 0,
	.mouse_y = 0,
	.mouse_z = 0,
	.mouse_buttons = 0,
	.mouse_latched_buttons = 0,
	.window_width = 0,
	.window_height = 0,
	.opengl = 0,
	.blitter = NULL,
	.scale_buffer = NULL,
	.scale_buffer_size = 0,
	.started = 1,
	.resumed = 1,
	.focused = 1,
	.surface_generation = 0,
	.render_suspended = 1,
	.console_enabled = 1,
	.console_has_output = 0,
	.console = {{0}},
	.console_line = 0,
	.console_col = 0,
	.keyboard_button_visible = 1,
	.keyboard_button_down = 0,
	.keyboard_enabled = 1,
	.keyboard_visible = 0,
	.pending_keyboard_visible = -1,
	.display_locked = 0,
	.input_view = NULL,
	.input_text = NULL,
	.touch = {{0}},
	.gamepad = {{0}},
};

extern void fb_hPostKey(int key);

static void android_log(const char *text)
{
	if (text)
		__android_log_write(ANDROID_LOG_INFO, FB_ANDROID_LOG_TAG, text);
}

void fb_hAndroidLog(const char *text)
{
	android_log(text);
}

static void android_log_debug(const char *text, int x0, int y0, int x1, int y1, int action, int x, int y)
{
	char text_buffer[192];

	snprintf(text_buffer, sizeof(text_buffer), text, x0, y0, x1, y1, action, x, y);
	__android_log_print(ANDROID_LOG_DEBUG, FB_ANDROID_LOG_TAG, "%s", text_buffer);
}

static int framebuffer_viewport_locked(int dst_w, int dst_h, int *scale, int *skip,
	int *out_w, int *out_h, int *off_x, int *off_y);
static void android_reset_input_text_locked(void);
static void android_set_input_text_jni(ANativeActivity *activity, jobject input_view, const char *text);

static uint32_t rgba(unsigned r, unsigned g, unsigned b)
{
	return 0xff000000u | ((r & 0xffu) << 16) | ((g & 0xffu) << 8) | (b & 0xffu);
}

static void sleep_ms(int ms)
{
	struct timespec req;

	req.tv_sec = ms / 1000;
	req.tv_nsec = (long)(ms % 1000) * 1000000L;
	nanosleep(&req, NULL);
}

static JNIEnv *android_get_jni_env(ANativeActivity *activity, int *attached)
{
	JNIEnv *env = NULL;
	jint get_env_result;

	if (attached)
		*attached = 0;

	if (!activity || !activity->vm)
		return NULL;

	get_env_result = (*activity->vm)->GetEnv(activity->vm, (void **)&env, JNI_VERSION_1_6);
	if (get_env_result == JNI_EDETACHED)
	{
		if ((*activity->vm)->AttachCurrentThread(activity->vm, (JNIEnv **)&env, NULL) != JNI_OK)
			return NULL;
		if (attached)
			*attached = 1;
	}
	else if (get_env_result != JNI_OK)
	{
		return NULL;
	}

	return env;
}

static void android_release_jni_env(ANativeActivity *activity, int attached)
{
	if (attached && activity && activity->vm)
		(*activity->vm)->DetachCurrentThread(activity->vm);
}

static int android_activity_owns_input(ANativeActivity *activity)
{
	JNIEnv *env;
	jclass activity_class;
	int attached = 0;
	int managed = 0;
	env = android_get_jni_env(activity, &attached);
	if (!env)
		return 0;
	activity_class = (*env)->GetObjectClass(env, activity->clazz);
	if (activity_class) {
		managed = (*env)->GetMethodID(env, activity_class,
			"setKeyboardVisibleFromNative", "(Z)V") != NULL;
		(*env)->DeleteLocalRef(env, activity_class);
	}
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);
	android_release_jni_env(activity, attached);
	return managed;
}

static void update_window_size_locked(void)
{
	if (fb_android.window)
	{
		fb_android.window_width = ANativeWindow_getWidth(fb_android.window);
		fb_android.window_height = ANativeWindow_getHeight(fb_android.window);
	}
	else
	{
		fb_android.window_width = 0;
		fb_android.window_height = 0;
	}
}

static int can_render_locked(void)
{
	return fb_android.window && fb_android.started && fb_android.resumed && !fb_android.render_suspended;
}

static int can_post_input_locked(void)
{
	return fb_android.active && fb_android.started && fb_android.resumed && fb_android.focused;
}

static void update_render_suspended_locked(void)
{
	fb_android.render_suspended = (!fb_android.window || !fb_android.started || !fb_android.resumed);
}

static void configure_window_locked(void)
{
	fb_android.post_cost = (FB_ANDROID_POST_COST){ 0 };
	fb_android.image_valid = 0;
	if (!fb_android.window)
	{
		update_window_size_locked();
		update_render_suspended_locked();
		return;
	}

	/* EGL selects the native visual used by an OpenGL ES window surface. */
	if (!fb_android.opengl || fb_hAndroidUsesSoftwareGL())
		ANativeWindow_setBuffersGeometry(fb_android.window, 0, 0, WINDOW_FORMAT_RGBA_8888);

	update_window_size_locked();
	update_render_suspended_locked();
}

static void android_delete_global_ref(ANativeActivity *activity, jobject ref)
{
	JNIEnv *env;
	int attached = 0;

	if (!ref)
		return;

	env = android_get_jni_env(activity, &attached);
	if (env)
		(*env)->DeleteGlobalRef(env, ref);
	android_release_jni_env(activity, attached);
}

static jclass android_find_app_class_jni(JNIEnv *env, ANativeActivity *activity, const char *class_name)
{
	jclass activity_class = NULL;
	jclass class_class = NULL;
	jclass class_loader_class = NULL;
	jobject class_loader = NULL;
	jstring name = NULL;
	jclass result = NULL;
	jmethodID get_class_loader = NULL;
	jmethodID load_class = NULL;

	if (!env || !activity || !activity->clazz || !class_name)
		return NULL;

	/*
	 * App class lookup
	 *
	 * NativeActivity callbacks run on threads created by Android.  On those
	 * threads, JNI FindClass() can resolve framework classes but may not use
	 * the APK's class loader for application classes.  Load helper classes
	 * through the activity's own class loader instead.
	 */
	activity_class = (*env)->GetObjectClass(env, activity->clazz);
	if (!activity_class)
		goto cleanup;

	class_class = (*env)->FindClass(env, "java/lang/Class");
	if ((*env)->ExceptionCheck(env) || !class_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	get_class_loader = (*env)->GetMethodID(env, class_class,
		"getClassLoader", "()Ljava/lang/ClassLoader;");
	if (!get_class_loader)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	class_loader = (*env)->CallObjectMethod(env, activity_class, get_class_loader);
	if ((*env)->ExceptionCheck(env) || !class_loader)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	class_loader_class = (*env)->FindClass(env, "java/lang/ClassLoader");
	if ((*env)->ExceptionCheck(env) || !class_loader_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	load_class = (*env)->GetMethodID(env, class_loader_class,
		"loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
	if (!load_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	name = (*env)->NewStringUTF(env, class_name);
	if (!name)
		goto cleanup;

	result = (jclass)(*env)->CallObjectMethod(env, class_loader, load_class, name);
	if ((*env)->ExceptionCheck(env))
	{
		(*env)->ExceptionClear(env);
		result = NULL;
	}

cleanup:
	if (name)
		(*env)->DeleteLocalRef(env, name);
	if (class_loader)
		(*env)->DeleteLocalRef(env, class_loader);
	if (class_loader_class)
		(*env)->DeleteLocalRef(env, class_loader_class);
	if (class_class)
		(*env)->DeleteLocalRef(env, class_class);
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);

	return result;
}

static jobject android_install_input_view_jni(ANativeActivity *activity)
{
	JNIEnv *env;
	int attached = 0;
	jobject result = NULL;
	jobject content_root = NULL;
	jobject edit_text = NULL;
	jobject layout_params = NULL;
	jclass activity_class = NULL;
	jclass edit_text_class = NULL;
	jclass view_class = NULL;
	jclass view_group_class = NULL;
	jclass input_bridge_class = NULL;
	jclass layout_params_class = NULL;
	jmethodID find_view_by_id = NULL;
	jmethodID edit_text_ctor = NULL;
	jmethodID attach_input_view = NULL;
	jmethodID layout_params_ctor = NULL;
	jmethodID add_view = NULL;
	jmethodID set_id = NULL;
	jmethodID set_focusable = NULL;
	jmethodID set_focusable_in_touch_mode = NULL;
	jmethodID set_background_color = NULL;
	jmethodID set_alpha = NULL;
	jmethodID set_input_type = NULL;
	jmethodID set_ime_options = NULL;
	jmethodID set_single_line = NULL;
	jmethodID set_cursor_visible = NULL;
	jmethodID set_text_color = NULL;

	if (!activity || !activity->clazz)
		return NULL;

	env = android_get_jni_env(activity, &attached);
	if (!env)
		return NULL;

	activity_class = (*env)->GetObjectClass(env, activity->clazz);
	if (!activity_class)
		goto cleanup;

	find_view_by_id = (*env)->GetMethodID(env, activity_class, "findViewById", "(I)Landroid/view/View;");
	if (!find_view_by_id)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	content_root = (*env)->CallObjectMethod(env, activity->clazz, find_view_by_id, ANDROID_R_ID_CONTENT);
	if ((*env)->ExceptionCheck(env) || !content_root)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	view_group_class = (*env)->FindClass(env, "android/view/ViewGroup");
	if ((*env)->ExceptionCheck(env) || !view_group_class ||
	    !(*env)->IsInstanceOf(env, content_root, view_group_class))
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	edit_text_class = android_find_app_class_jni(env, activity, "org.freebasic.android.FreeBasicInputView");
	if ((*env)->ExceptionCheck(env) || !edit_text_class)
	{
		/*
		 * The packaged helper view catches IME-only keys such as Gboard's
		 * Backspace.  Fall back to a stock EditText so text entry still works
		 * if an older package template is used during development.
		 */
		(*env)->ExceptionClear(env);
		edit_text_class = (*env)->FindClass(env, "android/widget/EditText");
	}
	if ((*env)->ExceptionCheck(env) || !edit_text_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	edit_text_ctor = (*env)->GetMethodID(env, edit_text_class, "<init>", "(Landroid/content/Context;)V");
	if (!edit_text_ctor)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	edit_text = (*env)->NewObject(env, edit_text_class, edit_text_ctor, activity->clazz);
	if ((*env)->ExceptionCheck(env) || !edit_text)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	view_class = (*env)->FindClass(env, "android/view/View");
	if ((*env)->ExceptionCheck(env) || !view_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	set_id = (*env)->GetMethodID(env, view_class, "setId", "(I)V");
	if (set_id)
		(*env)->CallVoidMethod(env, edit_text, set_id, FB_ANDROID_INPUT_VIEW_ID);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_focusable = (*env)->GetMethodID(env, view_class, "setFocusable", "(Z)V");
	if (set_focusable)
		(*env)->CallVoidMethod(env, edit_text, set_focusable, JNI_TRUE);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_focusable_in_touch_mode = (*env)->GetMethodID(env, view_class, "setFocusableInTouchMode", "(Z)V");
	if (set_focusable_in_touch_mode)
		(*env)->CallVoidMethod(env, edit_text, set_focusable_in_touch_mode, JNI_TRUE);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_background_color = (*env)->GetMethodID(env, view_class, "setBackgroundColor", "(I)V");
	if (set_background_color)
		(*env)->CallVoidMethod(env, edit_text, set_background_color, 0);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_alpha = (*env)->GetMethodID(env, view_class, "setAlpha", "(F)V");
	if (set_alpha)
		(*env)->CallVoidMethod(env, edit_text, set_alpha, 0.01f);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_input_type = (*env)->GetMethodID(env, edit_text_class, "setInputType", "(I)V");
	if (set_input_type)
		(*env)->CallVoidMethod(env, edit_text, set_input_type,
			FB_ANDROID_INPUT_TYPE_TEXT |
			FB_ANDROID_INPUT_TYPE_TEXT_FLAG_MULTI_LINE |
			FB_ANDROID_INPUT_TYPE_TEXT_FLAG_NO_SUGGESTIONS);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_ime_options = (*env)->GetMethodID(env, edit_text_class, "setImeOptions", "(I)V");
	if (set_ime_options)
		(*env)->CallVoidMethod(env, edit_text, set_ime_options,
			FB_ANDROID_IME_ACTION_NONE | FB_ANDROID_IME_FLAG_NO_EXTRACT_UI);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_single_line = (*env)->GetMethodID(env, edit_text_class, "setSingleLine", "(Z)V");
	if (set_single_line)
		(*env)->CallVoidMethod(env, edit_text, set_single_line, JNI_FALSE);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_cursor_visible = (*env)->GetMethodID(env, edit_text_class, "setCursorVisible", "(Z)V");
	if (set_cursor_visible)
		(*env)->CallVoidMethod(env, edit_text, set_cursor_visible, JNI_FALSE);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_text_color = (*env)->GetMethodID(env, edit_text_class, "setTextColor", "(I)V");
	if (set_text_color)
		(*env)->CallVoidMethod(env, edit_text, set_text_color, 0);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	input_bridge_class = android_find_app_class_jni(env, activity, "org.freebasic.android.FreeBasicInputBridge");
	if ((*env)->ExceptionCheck(env) || !input_bridge_class)
	{
		(*env)->ExceptionClear(env);
	}
	else
	{
		/*
		 * Some software keyboards send Backspace as an IME-only key event to
		 * the served Java view instead of through NativeActivity's input
		 * queue.  The Java bridge attaches to the real EditText instance so
		 * that path can still produce normal FreeBASIC key events.
		 */
		attach_input_view = (*env)->GetStaticMethodID(env, input_bridge_class,
			"attach", "(Landroid/widget/EditText;)V");
		if (attach_input_view)
			(*env)->CallStaticVoidMethod(env, input_bridge_class, attach_input_view, edit_text);
		if ((*env)->ExceptionCheck(env))
			(*env)->ExceptionClear(env);
	}

	layout_params_class = (*env)->FindClass(env, "android/view/ViewGroup$LayoutParams");
	if ((*env)->ExceptionCheck(env) || !layout_params_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	layout_params_ctor = (*env)->GetMethodID(env, layout_params_class, "<init>", "(II)V");
	if (!layout_params_ctor)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	layout_params = (*env)->NewObject(env, layout_params_class, layout_params_ctor, 1, 1);
	if ((*env)->ExceptionCheck(env) || !layout_params)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	add_view = (*env)->GetMethodID(env, view_group_class,
		"addView", "(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V");
	if (!add_view)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	(*env)->CallVoidMethod(env, content_root, add_view, edit_text, layout_params);
	if ((*env)->ExceptionCheck(env))
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	/*
	 * The hidden EditText is only a keyboard/input bridge.  It must not take
	 * focus during activity startup, because Android may interpret that as a
	 * request to show the IME or handwriting/stylus UI over a graphics
	 * program before the program has asked for text input.
	 *
	 * android_toggle_soft_input_jni() focuses the view explicitly when the
	 * on-screen keyboard is requested.
	 */

	result = (*env)->NewGlobalRef(env, edit_text);

cleanup:
	if (layout_params)
		(*env)->DeleteLocalRef(env, layout_params);
	if (layout_params_class)
		(*env)->DeleteLocalRef(env, layout_params_class);
	if (edit_text)
		(*env)->DeleteLocalRef(env, edit_text);
	if (view_class)
		(*env)->DeleteLocalRef(env, view_class);
	if (input_bridge_class)
		(*env)->DeleteLocalRef(env, input_bridge_class);
	if (edit_text_class)
		(*env)->DeleteLocalRef(env, edit_text_class);
	if (view_group_class)
		(*env)->DeleteLocalRef(env, view_group_class);
	if (content_root)
		(*env)->DeleteLocalRef(env, content_root);
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);

	android_release_jni_env(activity, attached);
	return result;
}

static int android_toggle_soft_input_jni(ANativeActivity *activity, int show, int flags)
{
	JNIEnv *env = NULL;
	int attached = 0;
	int result = 0;
	int input_view_own_ref = 0;
	jobject input_manager = NULL;
	jstring service_name = NULL;
	jclass activity_class = NULL;
	jclass window_class = NULL;
	jclass input_view_class = NULL;
	jclass view_group_class = NULL;
	jclass input_manager_class = NULL;
	jobject window = NULL;
	jobject decor_view = NULL;
	jobject content_root = NULL;
	jobject content_child = NULL;
	jobject global_input_view = NULL;
	jobject input_view = NULL;
	jobject window_token = NULL;
	jmethodID get_system_service = NULL;
	jmethodID get_window = NULL;
	jmethodID get_decor_view = NULL;
	jmethodID find_view_by_id = NULL;
	jmethodID get_child_count = NULL;
	jmethodID get_child_at = NULL;
	jmethodID request_focus = NULL;
	jmethodID set_focusable = NULL;
	jmethodID set_focusable_in_touch_mode = NULL;
	jmethodID get_window_token = NULL;
	jmethodID show_soft_input = NULL;
	jmethodID hide_soft_input = NULL;
	jmethodID toggle_soft_input = NULL;

	if (!activity || !activity->vm || !activity->clazz)
		return 0;

	env = android_get_jni_env(activity, &attached);
	if (!env)
		return 0;

	activity_class = (*env)->GetObjectClass(env, activity->clazz);
	if (!activity_class)
		goto cleanup;

	/* Current APKs own the editable target on Java's UI thread. Prefer that
	 * bridge; the view-tree fallback below keeps older package templates usable. */
	{
		jmethodID request_visibility = (*env)->GetMethodID(env, activity_class,
			"setKeyboardVisibleFromNative", "(Z)V");
		if (request_visibility) {
			(*env)->CallVoidMethod(env, activity->clazz, request_visibility,
				show ? JNI_TRUE : JNI_FALSE);
			if (!(*env)->ExceptionCheck(env)) {
				pthread_mutex_lock(&fb_android.mutex);
				fb_android.managed_input = 1;
				pthread_mutex_unlock(&fb_android.mutex);
				result = 1;
				goto cleanup;
			}
		}
		(*env)->ExceptionClear(env);
	}

	get_system_service = (*env)->GetMethodID(env, activity_class, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;");
	if (!get_system_service)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	service_name = (*env)->NewStringUTF(env, "input_method");
	if (!service_name)
		goto cleanup;

	input_manager = (*env)->CallObjectMethod(env, activity->clazz, get_system_service, service_name);
	if ((*env)->ExceptionCheck(env) || !input_manager)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	input_manager_class = (*env)->GetObjectClass(env, input_manager);
	if (!input_manager_class)
		goto cleanup;

	pthread_mutex_lock(&fb_android.mutex);
	if (fb_android.input_view)
		global_input_view = fb_android.input_view;
	pthread_mutex_unlock(&fb_android.mutex);

	if (global_input_view)
	{
		input_view = (*env)->NewLocalRef(env, global_input_view);
		input_view_own_ref = input_view ? 1 : 0;
	}

	/*
	 * NativeActivity installs an internal NativeContentView under
	 * android.R.id.content.  The IME must be shown for that view, not for
	 * the window decor view, otherwise Android can reject the request
	 * because the served view and the requested view do not match.
	 */
	if (!input_view)
	{
		find_view_by_id = (*env)->GetMethodID(env, activity_class, "findViewById", "(I)Landroid/view/View;");
		if (find_view_by_id)
		{
			input_view = (*env)->CallObjectMethod(env, activity->clazz, find_view_by_id, FB_ANDROID_INPUT_VIEW_ID);
			if ((*env)->ExceptionCheck(env))
			{
				(*env)->ExceptionClear(env);
				input_view = NULL;
			}
			else if (input_view)
			{
				input_view_own_ref = 1;
			}
			if (!input_view)
			{
				content_root = (*env)->CallObjectMethod(env, activity->clazz, find_view_by_id, ANDROID_R_ID_CONTENT);
				if ((*env)->ExceptionCheck(env))
				{
					(*env)->ExceptionClear(env);
					content_root = NULL;
				}
			}
		}
		else
		{
			(*env)->ExceptionClear(env);
		}
	}

	if (!input_view && content_root)
	{
		input_view = content_root;
		view_group_class = (*env)->FindClass(env, "android/view/ViewGroup");
		if ((*env)->ExceptionCheck(env))
		{
			(*env)->ExceptionClear(env);
			view_group_class = NULL;
		}

		if (view_group_class && (*env)->IsInstanceOf(env, content_root, view_group_class))
		{
			get_child_count = (*env)->GetMethodID(env, view_group_class, "getChildCount", "()I");
			get_child_at = (*env)->GetMethodID(env, view_group_class, "getChildAt", "(I)Landroid/view/View;");
			if (get_child_count && get_child_at &&
			    (*env)->CallIntMethod(env, content_root, get_child_count) > 0)
			{
				content_child = (*env)->CallObjectMethod(env, content_root, get_child_at, 0);
				if ((*env)->ExceptionCheck(env))
				{
					(*env)->ExceptionClear(env);
					content_child = NULL;
				}
				else if (content_child)
				{
					input_view = content_child;
				}
			}
			if ((*env)->ExceptionCheck(env))
				(*env)->ExceptionClear(env);
		}
	}

	get_window = (*env)->GetMethodID(env, activity_class, "getWindow", "()Landroid/view/Window;");
	if (!get_window)
	{
		(*env)->ExceptionClear(env);
		if (!input_view)
			goto cleanup;
	}

	if (get_window)
	{
		window = (*env)->CallObjectMethod(env, activity->clazz, get_window);
		if ((*env)->ExceptionCheck(env))
		{
			(*env)->ExceptionClear(env);
			window = NULL;
		}
	}

	if (!input_view && window)
	{
		window_class = (*env)->GetObjectClass(env, window);
		if (!window_class)
			goto cleanup;

		get_decor_view = (*env)->GetMethodID(env, window_class, "getDecorView", "()Landroid/view/View;");
		if (!get_decor_view)
		{
			(*env)->ExceptionClear(env);
			goto cleanup;
		}

		decor_view = (*env)->CallObjectMethod(env, window, get_decor_view);
		if ((*env)->ExceptionCheck(env) || !decor_view)
		{
			(*env)->ExceptionClear(env);
			goto cleanup;
		}

		input_view = decor_view;
	}

	if (!input_view)
		goto cleanup;

	input_view_class = (*env)->GetObjectClass(env, input_view);
	if (!input_view_class)
		goto cleanup;

	set_focusable = (*env)->GetMethodID(env, input_view_class, "setFocusable", "(Z)V");
	if (set_focusable)
		(*env)->CallVoidMethod(env, input_view, set_focusable, JNI_TRUE);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_focusable_in_touch_mode = (*env)->GetMethodID(env, input_view_class, "setFocusableInTouchMode", "(Z)V");
	if (set_focusable_in_touch_mode)
		(*env)->CallVoidMethod(env, input_view, set_focusable_in_touch_mode, JNI_TRUE);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	request_focus = (*env)->GetMethodID(env, input_view_class, "requestFocus", "()Z");
	if (request_focus)
		(*env)->CallBooleanMethod(env, input_view, request_focus);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	if (show)
	{
		/*
		 * Use showSoftInput() for explicit show requests.  toggleSoftInput()
		 * depends on Android's current IME state, which can drift from our
		 * cached keyboard flag and turn a requested show into a hide.
		 */
		show_soft_input = (*env)->GetMethodID(env, input_manager_class,
			"showSoftInput", "(Landroid/view/View;I)Z");
		if (show_soft_input)
		{
			result = ((*env)->CallBooleanMethod(env, input_manager,
				show_soft_input, input_view, flags) == JNI_TRUE) ? 1 : 0;
			if ((*env)->ExceptionCheck(env))
			{
				(*env)->ExceptionClear(env);
				result = 0;
			}
		}
	}
	else
	{
		get_window_token = (*env)->GetMethodID(env, input_view_class, "getWindowToken", "()Landroid/os/IBinder;");
		if (!get_window_token)
		{
			(*env)->ExceptionClear(env);
			goto cleanup;
		}

		window_token = (*env)->CallObjectMethod(env, input_view, get_window_token);
		if ((*env)->ExceptionCheck(env) || !window_token)
		{
			(*env)->ExceptionClear(env);
			goto cleanup;
		}

		hide_soft_input = (*env)->GetMethodID(env, input_manager_class, "hideSoftInputFromWindow", "(Landroid/os/IBinder;I)Z");
		if (!hide_soft_input)
		{
			(*env)->ExceptionClear(env);
			goto cleanup;
		}

		result = ((*env)->CallBooleanMethod(env, input_manager, hide_soft_input, window_token, flags) == JNI_TRUE) ? 1 : 0;
		if ((*env)->ExceptionCheck(env))
		{
			(*env)->ExceptionClear(env);
			result = 0;
		}

		if (!result)
		{
			toggle_soft_input = (*env)->GetMethodID(env, input_manager_class, "toggleSoftInput", "(II)V");
			if (toggle_soft_input)
			{
				(*env)->CallVoidMethod(env, input_manager, toggle_soft_input,
					0, INPUT_METHOD_MANAGER_HIDE_NOT_ALWAYS);
				if ((*env)->ExceptionCheck(env))
				{
					(*env)->ExceptionClear(env);
				}
				else
				{
					result = 1;
				}
			}
		}
	}

cleanup:
	if (window_token)
		(*env)->DeleteLocalRef(env, window_token);
	if (input_view_own_ref && input_view)
		(*env)->DeleteLocalRef(env, input_view);
	if (content_child)
		(*env)->DeleteLocalRef(env, content_child);
	if (content_root)
		(*env)->DeleteLocalRef(env, content_root);
	if (decor_view)
		(*env)->DeleteLocalRef(env, decor_view);
	if (input_view_class)
		(*env)->DeleteLocalRef(env, input_view_class);
	if (view_group_class)
		(*env)->DeleteLocalRef(env, view_group_class);
	if (window)
		(*env)->DeleteLocalRef(env, window);
	if (window_class)
		(*env)->DeleteLocalRef(env, window_class);
	if (input_manager)
		(*env)->DeleteLocalRef(env, input_manager);
	if (input_manager_class)
		(*env)->DeleteLocalRef(env, input_manager_class);
	if (service_name)
		(*env)->DeleteLocalRef(env, service_name);
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);

	android_release_jni_env(activity, attached);

	return result;
}

#include "mobile_metrics.h"
static int fb_hAndroidApplyPendingKeyboardVisibility(void);

static void android_request_soft_keyboard(int visible)
{
	pthread_mutex_lock(&fb_android.mutex);
	/* Explicit application requests remain available when the optional KB
	 * overlay was disabled by packaging metadata. */
	fb_android.pending_keyboard_visible = visible;
	pthread_mutex_unlock(&fb_android.mutex);
	/* An explicit command must work even when SLEEP skips event processing. */
	fb_hAndroidApplyPendingKeyboardVisibility();
}

static int android_show_keyboard_jni(ANativeActivity *activity)
{
	if (!activity)
		return 0;

	if (!android_toggle_soft_input_jni(activity, 1, ANATIVEACTIVITY_SHOW_SOFT_INPUT_IMPLICIT | ANATIVEACTIVITY_SHOW_SOFT_INPUT_FORCED))
		ANativeActivity_showSoftInput(activity, ANATIVEACTIVITY_SHOW_SOFT_INPUT_IMPLICIT | ANATIVEACTIVITY_SHOW_SOFT_INPUT_FORCED);

	return 1;
}

static int android_hide_keyboard_jni(ANativeActivity *activity)
{
	if (!activity)
		return 0;

	if (!android_toggle_soft_input_jni(activity, 0, 0))
		ANativeActivity_hideSoftInput(activity, 0);

	return 1;
}

static int fb_hAndroidApplyPendingKeyboardVisibility(void)
{
	ANativeActivity *activity = NULL;
	int current;
	int request;
	int changed = 0;

	pthread_mutex_lock(&fb_android.mutex);
	request = fb_android.pending_keyboard_visible;
	fb_android.pending_keyboard_visible = -1;
	current = fb_android.keyboard_visible;
	activity = fb_android.activity;
	pthread_mutex_unlock(&fb_android.mutex);

	if (request != 0 && request != 1)
		return 0;

	__android_log_print(ANDROID_LOG_INFO, FB_ANDROID_LOG_TAG,
		"keyboard request apply: current=%d requested=%d", current, request);

	if (request)
	{
		android_log_debug("keyboard request action=show raw=%d", 0, 0, 0, 0, 0, request, request);
		if (!activity || !android_show_keyboard_jni(activity))
			return 0;
	}
	else
	{
		android_log_debug("keyboard request action=hide raw=%d", 0, 0, 0, 0, 0, request, request);
		if (!activity || !android_hide_keyboard_jni(activity))
			return 0;
	}

	pthread_mutex_lock(&fb_android.mutex);
	if (fb_android.keyboard_visible != request)
	{
		fb_android.keyboard_visible = request;
		changed = 1;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	return changed;
}

static int keyboard_button_rect_locked(int *x0, int *y0, int *x1, int *y1)
{
	int win_w = fb_android.window_width > 0 ? fb_android.window_width : fb_android.width;
	int win_h = fb_android.window_height > 0 ? fb_android.window_height : fb_android.height;
	int scale;
	int skip;
	int out_w;
	int out_h;
	int off_x;
	int off_y;
	int x_left;
	int x_right;
	int y_top;
	int y_bottom;

	if (win_w <= 0 || win_h <= 0)
		return 0;

	if (!fb_android.keyboard_button_visible)
		return 0;

	/* Drawing and touch dispatch share this rectangle in window pixels.
	 * Keep the button clear of the game's score when the right border
	 * can fit it. Otherwise retain the familiar corner of the viewport. */
	const int inset = 8;
	int right_edge = win_w;
	if (framebuffer_viewport_locked(win_w, win_h, &scale, &skip, &out_w, &out_h, &off_x, &off_y))
	{
		if (win_w - (off_x + out_w) < FB_ANDROID_KEYBOARD_BUTTON_W)
			right_edge = off_x + out_w;
	}
	x_left = right_edge - FB_ANDROID_KEYBOARD_BUTTON_W;
	x_right = right_edge - inset;
	y_top = inset;
	y_bottom = y_top + FB_ANDROID_KEYBOARD_BUTTON_H;

	if (x_left < 0)
		x_left = 0;
	if (y_top < 0)
		y_top = 0;
	if (x_right > win_w)
		x_right = win_w;
	if (y_bottom > win_h)
		y_bottom = win_h;

	if (x_left >= x_right || y_top >= y_bottom)
		return 0;

	if (x_right - x_left < 8)
		return 0;

	*x0 = x_left;
	*y0 = y_top;
	*x1 = x_right;
	*y1 = y_bottom;
	return 1;
}

int fb_hAndroidKeyboardButtonHit(float x, float y)
{
	int x0, y0, x1, y1;
	int hit = 0;

	pthread_mutex_lock(&fb_android.mutex);
	if (keyboard_button_rect_locked(&x0, &y0, &x1, &y1))
		hit = ((int)x >= x0 && (int)x < x1 && (int)y >= y0 && (int)y < y1);
	pthread_mutex_unlock(&fb_android.mutex);

	return hit;
}

void fb_hAndroidToggleKeyboard(void)
{
	int changed = 0;

	pthread_mutex_lock(&fb_android.mutex);
	if (fb_android.activity && fb_android.keyboard_enabled)
	{
		android_log_debug("request keyboard toggle from visible=%d", 0, 0, 0, 0, 0, fb_android.keyboard_visible, 0);
		fb_android.pending_keyboard_visible = fb_android.keyboard_visible ? 0 : 1;
		changed = 1;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	if (changed)
	{
		__android_log_print(ANDROID_LOG_INFO, FB_ANDROID_LOG_TAG,
			"keyboard toggle requested by touch");
		fb_hAndroidApplyPendingKeyboardVisibility();
	}
}

void fb_hAndroidSetKeyboardEnabled(int enabled)
{
	int redraw_active;
	int redraw_console;
	int hide_keyboard;

	pthread_mutex_lock(&fb_android.mutex);
	fb_android.keyboard_enabled = enabled ? 1 : 0;
	if (!fb_android.keyboard_enabled)
	{
		fb_android.keyboard_button_visible = 0;
		fb_android.keyboard_button_down = 0;
		fb_android.pending_keyboard_visible = 0;
	}
	hide_keyboard = fb_android.activity && !fb_android.keyboard_enabled;
	redraw_active = fb_android.active && can_render_locked();
	redraw_console = fb_android.console_enabled && !fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (hide_keyboard)
		fb_hAndroidApplyPendingKeyboardVisibility();

	if (redraw_active)
		fb_hAndroidUpdate();
	else if (redraw_console)
		fb_hAndroidConsoleRender();
}

void fb_hAndroidSetKeyboardButtonVisible(int visible)
{
	int redraw_active;
	int redraw_console;
	int hide_keyboard;

	pthread_mutex_lock(&fb_android.mutex);
	fb_android.keyboard_button_visible = visible ? 1 : 0;
	if (!fb_android.keyboard_button_visible)
	{
		fb_android.keyboard_button_down = 0;
		fb_android.keyboard_enabled = 0;
		fb_android.pending_keyboard_visible = 0;
	}
	hide_keyboard = fb_android.activity && !fb_android.keyboard_enabled;
	redraw_active = fb_android.active && can_render_locked();
	redraw_console = fb_android.console_enabled && !fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (hide_keyboard)
		fb_hAndroidApplyPendingKeyboardVisibility();

	if (redraw_active)
		fb_hAndroidUpdate();
	else if (redraw_console)
		fb_hAndroidConsoleRender();
}

#if __ANDROID_API__ >= 13
static float gamepad_clamp_axis(float value)
{
	if (value < -1.0f)
		return -1.0f;
	if (value > 1.0f)
		return 1.0f;
	return value;
}

static float gamepad_clamp_trigger(float value)
{
	if (value < 0.0f)
		return 0.0f;
	if (value > 1.0f)
		return 1.0f;
	return value;
}

#endif

static void gamepad_clear_state(FB_ANDROID_GAMEPAD_STATE *pad)
{
	pad->buttons = 0;
	pad->dpad = 0;
	memset(pad->axis, 0, sizeof(pad->axis));
	pad->left_trigger = 0.0f;
	pad->right_trigger = 0.0f;
}

static FB_ANDROID_GAMEPAD_STATE *gamepad_slot_locked(int device_id, int create)
{
	FB_ANDROID_GAMEPAD_STATE *free_slot = NULL;
	int i;

	if (device_id < 0)
		return NULL;

	for (i = 0; i < FB_ANDROID_GAMEPAD_MAX; ++i)
	{
		if (fb_android.gamepad[i].seen &&
		    fb_android.gamepad[i].device_id == device_id)
			return &fb_android.gamepad[i];

		if (!fb_android.gamepad[i].connected && !free_slot)
			free_slot = &fb_android.gamepad[i];
	}

	if (!create || !free_slot)
		return NULL;

	gamepad_clear_state(free_slot);
	free_slot->device_id = device_id;
	free_slot->seen = 1;
	free_slot->connected = 1;
	return free_slot;
}

static pthread_mutex_t gamepad_refresh_mutex = PTHREAD_MUTEX_INITIALIZER;
static time_t gamepad_last_refresh;
static int gamepad_refresh_attempted;

static int gamepad_device_is_present(int device_id, const int *device_ids,
	int device_count)
{
	int i;

	for (i = 0; i < device_count; ++i) {
		if (device_ids[i] == device_id)
			return TRUE;
	}
	return FALSE;
}

static void android_refresh_gamepad_devices(void)
{
	int device_ids[FB_ANDROID_GAMEPAD_MAX];
	int device_count;
	JavaVM *vm = NULL;
	time_t now;
	int i;

	pthread_mutex_lock(&gamepad_refresh_mutex);
	now = time(NULL);
	if (now == (time_t)-1) {
		pthread_mutex_unlock(&gamepad_refresh_mutex);
		return;
	}
	if (gamepad_refresh_attempted &&
	    (gamepad_last_refresh != (time_t)-1) &&
	    (now >= gamepad_last_refresh) &&
	    ((now - gamepad_last_refresh) < 1)) {
		pthread_mutex_unlock(&gamepad_refresh_mutex);
		return;
	}
	gamepad_refresh_attempted = TRUE;
	gamepad_last_refresh = now;

	pthread_mutex_lock(&fb_android.mutex);
	if (fb_android.activity != NULL)
		vm = fb_android.activity->vm;
	pthread_mutex_unlock(&fb_android.mutex);
	if (!fb_android_list_gamepad_devices(vm, device_ids,
		FB_ANDROID_GAMEPAD_MAX, &device_count)) {
		pthread_mutex_unlock(&gamepad_refresh_mutex);
		return;
	}

	pthread_mutex_lock(&fb_android.mutex);
	for (i = 0; i < FB_ANDROID_GAMEPAD_MAX; ++i) {
		FB_ANDROID_GAMEPAD_STATE *pad = &fb_android.gamepad[i];

		if (pad->seen && !gamepad_device_is_present(pad->device_id,
			device_ids, device_count) && pad->connected) {
			pad->connected = 0;
			gamepad_clear_state(pad);
		}
	}
	for (i = 0; i < device_count; ++i) {
		FB_ANDROID_GAMEPAD_STATE *pad;

		pad = gamepad_slot_locked(device_ids[i], TRUE);
		if (pad && !pad->connected) {
			gamepad_clear_state(pad);
			pad->connected = 1;
		}
	}
	pthread_mutex_unlock(&fb_android.mutex);
	pthread_mutex_unlock(&gamepad_refresh_mutex);
}

static ssize_t gamepad_key_button(int32_t keycode)
{
	switch (keycode)
	{
	case AKEYCODE_BUTTON_A: return XPAD_BUTTON_A;
	case AKEYCODE_BUTTON_B: return XPAD_BUTTON_B;
	case AKEYCODE_BUTTON_X: return XPAD_BUTTON_X;
	case AKEYCODE_BUTTON_Y: return XPAD_BUTTON_Y;
	case AKEYCODE_BUTTON_L1: return XPAD_BUTTON_L1;
	case AKEYCODE_BUTTON_R1: return XPAD_BUTTON_R1;
	case AKEYCODE_BUTTON_THUMBL: return XPAD_BUTTON_L3;
	case AKEYCODE_BUTTON_THUMBR: return XPAD_BUTTON_R3;
	case AKEYCODE_BUTTON_START: return XPAD_BUTTON_START;
	case AKEYCODE_BUTTON_SELECT: return XPAD_BUTTON_SELECT;
	case AKEYCODE_BUTTON_MODE: return XPAD_BUTTON_GUIDE;
	default: return 0;
	}
}

static ssize_t gamepad_key_dpad(int32_t keycode)
{
	switch (keycode)
	{
	case AKEYCODE_DPAD_UP: return XPAD_DPAD_UP;
	case AKEYCODE_DPAD_RIGHT: return XPAD_DPAD_RIGHT;
	case AKEYCODE_DPAD_DOWN: return XPAD_DPAD_DOWN;
	case AKEYCODE_DPAD_LEFT: return XPAD_DPAD_LEFT;
	default: return 0;
	}
}

void fb_hAndroidGamepadMotion(const AInputEvent *event)
{
#if __ANDROID_API__ < 13
	/* Gingerbread reports keys and touch but has no joystick axis API. */
	(void)event;
#else
	FB_ANDROID_GAMEPAD_STATE *pad;
	float hat_x;
	float hat_y;

	if (!event)
		return;

	pthread_mutex_lock(&fb_android.mutex);
	pad = gamepad_slot_locked(AInputEvent_getDeviceId(event), TRUE);
	if (!pad)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}

	pad->axis[0] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_X, 0));
	pad->axis[1] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_Y, 0));
	pad->axis[2] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_Z, 0));
	pad->axis[3] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RZ, 0));
	pad->axis[4] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RX, 0));
	pad->axis[5] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RY, 0));
	pad->axis[6] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_BRAKE, 0));
	pad->axis[7] = gamepad_clamp_axis(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_GAS, 0));
	pad->left_trigger = gamepad_clamp_trigger(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_LTRIGGER, 0));
	pad->right_trigger = gamepad_clamp_trigger(AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_RTRIGGER, 0));

	hat_x = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_HAT_X, 0);
	hat_y = AMotionEvent_getAxisValue(event, AMOTION_EVENT_AXIS_HAT_Y, 0);
	pad->dpad = 0;
	if (hat_y < -FB_ANDROID_GAMEPAD_HAT_THRESHOLD)
		pad->dpad |= XPAD_DPAD_UP;
	if (hat_y > FB_ANDROID_GAMEPAD_HAT_THRESHOLD)
		pad->dpad |= XPAD_DPAD_DOWN;
	if (hat_x < -FB_ANDROID_GAMEPAD_HAT_THRESHOLD)
		pad->dpad |= XPAD_DPAD_LEFT;
	if (hat_x > FB_ANDROID_GAMEPAD_HAT_THRESHOLD)
		pad->dpad |= XPAD_DPAD_RIGHT;

	pthread_mutex_unlock(&fb_android.mutex);
#endif
}

void fb_hAndroidGamepadKey(const AInputEvent *event)
{
	FB_ANDROID_GAMEPAD_STATE *pad;
	ssize_t button;
	ssize_t dpad;
	int action;
	int pressed;

	if (!event)
		return;

	action = AKeyEvent_getAction(event);
	if (action != AKEY_EVENT_ACTION_DOWN &&
	    action != AKEY_EVENT_ACTION_UP)
		return;

	pressed = (action == AKEY_EVENT_ACTION_DOWN);
	button = gamepad_key_button(AKeyEvent_getKeyCode(event));
	dpad = gamepad_key_dpad(AKeyEvent_getKeyCode(event));
	if (!button && !dpad)
		return;

	pthread_mutex_lock(&fb_android.mutex);
	pad = gamepad_slot_locked(AInputEvent_getDeviceId(event), TRUE);
	if (!pad)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}

	if (button) {
		if (pressed)
			pad->buttons |= button;
		else
			pad->buttons &= ~button;
	}

	if (dpad) {
		if (pressed)
			pad->dpad |= dpad;
		else
			pad->dpad &= ~dpad;
	}

	pthread_mutex_unlock(&fb_android.mutex);
}

void fb_hAndroidSetActivity(ANativeActivity *activity)
{
	ANativeActivity *old_activity;
	jobject old_input_view;
	jobject new_input_view = NULL;
	int keyboard_enabled;

	pthread_mutex_lock(&fb_android.mutex);
	keyboard_enabled = fb_android.keyboard_enabled;
	pthread_mutex_unlock(&fb_android.mutex);

	/* Current activities own one FreeBasicInputView on the UI thread. Keep
	 * the legacy snapshot poller separate from managed key-event delivery. */
	if (activity && keyboard_enabled && !android_activity_owns_input(activity))
		new_input_view = android_install_input_view_jni(activity);

	pthread_mutex_lock(&fb_android.mutex);
	old_activity = fb_android.activity;
	old_input_view = fb_android.input_view;
	fb_android.activity = activity;
	fb_android.input_view = new_input_view;
	fb_android.managed_input = 0;
	android_reset_input_text_locked();
	if (activity)
	{
		ANativeActivity_setWindowFlags(activity, 0, AWINDOW_FLAG_ALT_FOCUSABLE_IM);
		fb_android.pending_keyboard_visible = -1;
	}
	if (!activity)
	{
		fb_android.keyboard_visible = 0;
		fb_android.pending_keyboard_visible = -1;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	if (activity && new_input_view)
		android_set_input_text_jni(activity, new_input_view, FB_ANDROID_INPUT_BACKSPACE_PAD);

	android_delete_global_ref(activity ? activity : old_activity, old_input_view);
}

void fb_hAndroidSetWindow(ANativeWindow *window)
{
	ANativeWindow *old_window;
	int redraw_active;
	int redraw_console;

	if (window)
		ANativeWindow_acquire(window);

	pthread_mutex_lock(&fb_android.mutex);
	old_window = fb_android.window;
	fb_android.window = window;
	fb_android.surface_generation++;
	configure_window_locked();
	redraw_active = fb_android.active && can_render_locked();
	redraw_console = fb_android.console_enabled && !fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (old_window)
		ANativeWindow_release(old_window);

	if (redraw_active)
		fb_hAndroidUpdate();
	else if (redraw_console)
		fb_hAndroidConsoleRender();
}

/* The Android mutex keeps driver exit from releasing this mode's event queue.
 * Posting takes only the event mutex, never the graphics/driver lock. */
static void android_post_focus_locked(void)
{
	EVENT event;
	memset(&event, 0, sizeof(event));
	event.type = can_post_input_locked() ? EVENT_WINDOW_GOT_FOCUS : EVENT_WINDOW_LOST_FOCUS;
	fb_hPostEvent(&event);
}

void fb_hAndroidGfxSetLifecycle(int started, int resumed, int focused)
{
	int redraw_active;
	int redraw_console;
	int was_focused;
	int is_focused;

	pthread_mutex_lock(&fb_android.mutex);
	fb_android.image_valid = 0;
	was_focused = can_post_input_locked();
	fb_android.started = started ? 1 : 0;
	fb_android.resumed = resumed ? 1 : 0;
	fb_android.focused = focused ? 1 : 0;
	is_focused = can_post_input_locked();
	/* NativeActivity can pause before its separate focus callback arrives.
	 * Publish the effective input lifecycle once per edge so ScreenEvent
	 * clients stop foreground rendering and read acknowledgement while hidden.
	 * Driver exit clears active before the core destroys the event queue. */
	if (fb_android.active && was_focused != is_focused)
		android_post_focus_locked();
	update_render_suspended_locked();
	redraw_active = fb_android.active && can_render_locked();
	redraw_console = fb_android.console_enabled && !fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (redraw_active)
		fb_hAndroidUpdate();
	else if (redraw_console)
		fb_hAndroidConsoleRender();
}

int fb_hAndroidIsGraphicsActive(void)
{
	int active;

	pthread_mutex_lock(&fb_android.mutex);
	active = fb_android.active;
	pthread_mutex_unlock(&fb_android.mutex);

	return active;
}

int fb_hAndroidInit(char *title, int w, int h, int depth, int refresh_rate, int flags, int require_api26)
{
	(void)title;

	if (w <= 0 || h <= 0 || depth <= 0)
		return 0;

#if __ANDROID_API__ < 21
	/* Legacy NDKs lack the device API helper. Select the software fallback. */
	if (require_api26)
#else
	if (require_api26 && android_get_device_api_level() < 26)
#endif
		return -1;

	pthread_mutex_lock(&fb_android.mutex);

	if (!fb_android.window)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return -1;
	}

	fb_android.width = w;
	fb_android.height = h;
	fb_android.depth = depth;
	fb_android.refresh_rate = refresh_rate > 0 ? refresh_rate : 60;
	fb_android.mouse_x = w / 2;
	fb_android.mouse_y = h / 2;
	fb_android.mouse_z = 0;
	fb_android.mouse_buttons = 0;
	fb_android.mouse_latched_buttons = 0;
	memset(fb_android.touch, 0, sizeof(fb_android.touch));
	fb_android.opengl = (flags & DRIVER_OPENGL) ? 1 : 0;
	fb_android.blitter = fb_android.opengl ? NULL : fb_hGetBlitter(32, TRUE);

	if (!fb_android.opengl && !fb_android.blitter)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return -1;
	}

	fb_android.active = 1;
	configure_window_locked();
	fb_gfx->refresh_rate = fb_android.refresh_rate;
	/* ScreenRes replaces the queue during IME/window resizes. The new queue
	 * needs the current lifecycle even if its last edge reached the old mode. */
	android_post_focus_locked();

	pthread_mutex_unlock(&fb_android.mutex);

	android_log("Android gfx driver initialized");
	if (!fb_android.opengl)
		fb_hAndroidUpdate();
	return 0;
}

void fb_hAndroidExit(void)
{
	pthread_mutex_lock(&fb_android.mutex);
	fb_android.active = 0;
	fb_android.post_pending = 0;
	fb_android.width = 0;
	fb_android.height = 0;
	fb_android.depth = 0;
	fb_android.opengl = 0;
	fb_android.blitter = NULL;
	free(fb_android.scale_buffer);
	fb_android.scale_buffer = NULL;
	fb_android.scale_buffer_size = 0;
	fb_android.image_valid = 0;
	free(fb_android.converted);
	fb_android.converted = NULL;
	fb_android.converted_bytes = 0;
	fb_android.converted_valid = 0;
	update_render_suspended_locked();
	pthread_mutex_unlock(&fb_android.mutex);
}

void fb_hAndroidLock(void)
{
	pthread_mutex_lock(&fb_android.mutex);
	fb_android.display_locked++;
	pthread_mutex_unlock(&fb_android.mutex);
}

static int android_has_dirty_lines_locked(void)
{
	int y;

	if (!fb_gfx || !fb_gfx->dirty)
		return 0;

	for (y = 0; y < fb_gfx->h; y++)
	{
		if (fb_gfx->dirty[y])
			return 1;
	}

	return 0;
}

static void android_unlock(int drawing)
{
	FB_GFXCTX *context;
	int needs_update = 0;

	/*
		Android window posts are much more expensive than ordinary software
		framebuffer writes.  Hidden work-page drawing does not change the
		visible framebuffer, so unlock must not scan the dirty table or post
		the NativeWindow for every primitive drawn there.

		SCREENCOPY and visible-page changes still reach fb_hAndroidUpdate()
		through the driver's explicit update hook after the gfx core has
		copied or selected the visible framebuffer.
	*/
	pthread_mutex_lock(&fb_android.mutex);
	if (fb_android.display_locked > 0)
		fb_android.display_locked--;

	context = fb_gfx ? fb_hGetContext() : NULL;
	if (fb_gfx && fb_gfx->dirty && context &&
	    (fb_gfx->visible_page == context->work_page))
	{
		if (drawing && fb_android.looper_present && !fb_android.opengl)
		{
			/* Once queued, further primitives need neither a scan of the
			 * dirty lines nor another NativeWindow lock. */
			if (!fb_android.post_pending)
				fb_android.post_pending = android_has_dirty_lines_locked();
		}
		else
			needs_update = android_has_dirty_lines_locked();
	}

	pthread_mutex_unlock(&fb_android.mutex);

	if (needs_update)
		fb_hAndroidUpdate();
}

void fb_hAndroidUnlockDrawing(void)
{
	android_unlock(TRUE);
}

void fb_hAndroidUnlock(void)
{
	android_unlock(FALSE);
}

void fb_hAndroidSetPalette(int index, int r, int g, int b)
{
	(void)index;
	(void)r;
	(void)g;
	(void)b;

	/*
		Android always renders through a 32-bit RGBA window buffer.
		The gfx core owns the software palette in device_palette, and
		the normal 8-bit to 32-bit blitters use that palette directly.
		There is therefore no platform palette to update here.
	*/
}

void fb_hAndroidWaitVSync(void)
{
	int refresh;

	pthread_mutex_lock(&fb_android.mutex);
	refresh = fb_android.refresh_rate > 0 ? fb_android.refresh_rate : 60;
	pthread_mutex_unlock(&fb_android.mutex);

	sleep_ms(1000 / refresh);
}

int fb_hAndroidGetMouse(int *x, int *y, int *z, int *buttons, int *clip)
{
	/*
	 * The gfx core calls driver mouse hooks while DRIVER_LOCK() is held.
	 * On Android that lock is fb_android.mutex, so taking it again here
	 * would deadlock GETMOUSE before the input queue can be drained.
	 */
	*x = fb_android.mouse_x;
	*y = fb_android.mouse_y;
	*z = fb_android.mouse_z;
	*buttons = fb_android.mouse_buttons | fb_android.mouse_latched_buttons;
	fb_android.mouse_latched_buttons = 0;
	*clip = 0;

	return 0;
}

void fb_hAndroidSetMouse(int x, int y, int cursor, int clip)
{
	(void)cursor;
	(void)clip;

	/* Called by the gfx core with DRIVER_LOCK() already held. */
	if (x >= 0)
		fb_android.mouse_x = x;
	if (y >= 0)
		fb_android.mouse_y = y;
}

void fb_hAndroidSetWindowTitle(char *title)
{
	(void)title;
}

int fb_hAndroidSetWindowPos(int x, int y)
{
	(void)x;
	(void)y;
	return 0;
}

int *fb_hAndroidFetchModes(int depth, int *size)
{
	int *modes;

	(void)depth;

	modes = (int *)malloc(sizeof(int) * 3);
	if (!modes)
	{
		*size = 0;
		return NULL;
	}

	modes[0] = (480 << 16) | 320;
	modes[1] = (800 << 16) | 480;
	modes[2] = (1280 << 16) | 720;
	*size = 3;
	return modes;
}

/* ScreenEvent consumers use the same single-byte control codes as Inkey.
 * In particular Enter must remain CR for text entry inside games. Only
 * extended keys such as cursor movement have no corresponding byte. */
static int android_event_ascii(int key)
{
	return (key > 0 && key <= 0xff) ? key : 0;
}

static void android_post_key_to_runtime(int key, int scancode)
{
	EVENT e;
	int can_post;

	if (key <= 0)
		return;

	pthread_mutex_lock(&fb_android.mutex);
	can_post = can_post_input_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (!can_post)
		return;

	DRIVER_LOCK();
	fb_hPostKey(key);
	DRIVER_UNLOCK();

	memset(&e, 0, sizeof(e));
	e.type = EVENT_KEY_PRESS;
	e.scancode = scancode;
	e.ascii = android_event_ascii(key);
	fb_hPostEvent(&e);

	e.type = EVENT_KEY_RELEASE;
	fb_hPostEvent(&e);
}

static char *android_get_input_text_jni(ANativeActivity *activity, jobject input_view)
{
	JNIEnv *env;
	int attached = 0;
	char *result = NULL;
	const char *utf = NULL;
	jobject local_input_view = NULL;
	jobject editable = NULL;
	jstring string = NULL;
	jclass input_view_class = NULL;
	jclass object_class = NULL;
	jmethodID get_text = NULL;
	jmethodID to_string = NULL;

	if (!activity || !input_view)
		return NULL;

	env = android_get_jni_env(activity, &attached);
	if (!env)
		return NULL;

	local_input_view = (*env)->NewLocalRef(env, input_view);
	if (!local_input_view)
		goto cleanup;

	input_view_class = (*env)->GetObjectClass(env, local_input_view);
	if (!input_view_class)
		goto cleanup;

	get_text = (*env)->GetMethodID(env, input_view_class, "getText", "()Landroid/text/Editable;");
	if (!get_text)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	editable = (*env)->CallObjectMethod(env, local_input_view, get_text);
	if ((*env)->ExceptionCheck(env) || !editable)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	object_class = (*env)->FindClass(env, "java/lang/Object");
	if ((*env)->ExceptionCheck(env) || !object_class)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	to_string = (*env)->GetMethodID(env, object_class, "toString", "()Ljava/lang/String;");
	if (!to_string)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	string = (jstring)(*env)->CallObjectMethod(env, editable, to_string);
	if ((*env)->ExceptionCheck(env) || !string)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	utf = (*env)->GetStringUTFChars(env, string, NULL);
	if (!utf)
		goto cleanup;

	result = strdup(utf);

cleanup:
	if (utf && string)
		(*env)->ReleaseStringUTFChars(env, string, utf);
	if (string)
		(*env)->DeleteLocalRef(env, string);
	if (object_class)
		(*env)->DeleteLocalRef(env, object_class);
	if (editable)
		(*env)->DeleteLocalRef(env, editable);
	if (input_view_class)
		(*env)->DeleteLocalRef(env, input_view_class);
	if (local_input_view)
		(*env)->DeleteLocalRef(env, local_input_view);

	android_release_jni_env(activity, attached);
	return result;
}

static void android_set_input_text_jni(ANativeActivity *activity, jobject input_view, const char *text)
{
	JNIEnv *env;
	int attached = 0;
	jobject local_input_view = NULL;
	jstring value = NULL;
	jclass input_view_class = NULL;
	jmethodID set_text = NULL;
	jmethodID set_selection = NULL;

	if (!activity || !input_view || !text)
		return;

	env = android_get_jni_env(activity, &attached);
	if (!env)
		return;

	local_input_view = (*env)->NewLocalRef(env, input_view);
	if (!local_input_view)
		goto cleanup;

	input_view_class = (*env)->GetObjectClass(env, local_input_view);
	if (!input_view_class)
		goto cleanup;

	set_text = (*env)->GetMethodID(env, input_view_class, "setText", "(Ljava/lang/CharSequence;)V");
	if (!set_text)
	{
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	value = (*env)->NewStringUTF(env, text);
	if (!value)
		goto cleanup;

	(*env)->CallVoidMethod(env, local_input_view, set_text, value);
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

	set_selection = (*env)->GetMethodID(env, input_view_class, "setSelection", "(I)V");
	if (set_selection)
		(*env)->CallVoidMethod(env, local_input_view, set_selection, (jint)strlen(text));
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);

cleanup:
	if (value)
		(*env)->DeleteLocalRef(env, value);
	if (input_view_class)
		(*env)->DeleteLocalRef(env, input_view_class);
	if (local_input_view)
		(*env)->DeleteLocalRef(env, local_input_view);

	android_release_jni_env(activity, attached);
}

static void android_reset_input_text_locked(void)
{
	free(fb_android.input_text);
	fb_android.input_text = strdup(FB_ANDROID_INPUT_BACKSPACE_PAD);
}

static int android_process_input_text(const char *text)
{
	char *old_text;
	size_t old_len;
	size_t new_len;
	size_t prefix = 0;
	size_t i;
	int changed = 0;
	int clear_after_enter = 0;

	if (!text)
		return 0;

	pthread_mutex_lock(&fb_android.mutex);
	old_text = fb_android.input_text ? strdup(fb_android.input_text) : strdup("");
	pthread_mutex_unlock(&fb_android.mutex);

	if (!old_text)
		return 0;

	old_len = strlen(old_text);
	new_len = strlen(text);

	while (prefix < old_len && prefix < new_len && old_text[prefix] == text[prefix])
		prefix++;

	for (i = old_len; i > prefix; --i)
	{
		android_post_key_to_runtime(KEY_BACKSPACE, SC_BACKSPACE);
		changed = 1;
	}

	for (i = prefix; i < new_len; ++i)
	{
		unsigned char ch = (unsigned char)text[i];

		if (ch == '\r' || ch == '\n')
		{
			android_post_key_to_runtime('\r', SC_ENTER);
			clear_after_enter = 1;
			changed = 1;
			continue;
		}

		if (ch == '\b')
		{
			android_post_key_to_runtime(KEY_BACKSPACE, SC_BACKSPACE);
			changed = 1;
			continue;
		}

		if (ch == '\t' || (ch >= 32 && ch < 127))
		{
			android_post_key_to_runtime(ch, 0);
			changed = 1;
		}
	}

	pthread_mutex_lock(&fb_android.mutex);
	free(fb_android.input_text);
	fb_android.input_text = clear_after_enter ? strdup("") : strdup(text);
	pthread_mutex_unlock(&fb_android.mutex);

	free(old_text);
	return changed;
}

static int fb_hAndroidPollTextInput(void)
{
	ANativeActivity *activity;
	jobject input_view;
	char *text;
	int changed;
	int managed;

	pthread_mutex_lock(&fb_android.mutex);
	activity = fb_android.activity;
	input_view = fb_android.input_view;
	managed = fb_android.managed_input;
	pthread_mutex_unlock(&fb_android.mutex);
	/* Java's ready notification survives ScreenRes driver recreation. A
	 * managed view sends keys directly; polling its text would send them twice. */
	pthread_mutex_lock(&mobile_metrics_mutex);
	managed = managed || mobile_managed_input;
	pthread_mutex_unlock(&mobile_metrics_mutex);

	if (managed || !activity || !input_view)
		return 0;

	text = android_get_input_text_jni(activity, input_view);
	if (!text)
		return 0;

	changed = android_process_input_text(text);
	free(text);

	/*
	 * The hidden EditText exists only as an IME bridge.  It is not the line
	 * editor's source of truth.
	 *
	 * Gboard sends Backspace to the served Java view instead of to the native
	 * input queue.  Keep a small invisible pad in the EditText so Backspace
	 * produces an observable text deletion.  After harvesting characters or
	 * pad deletions, restore the pad and reset the native snapshot.
	 */
	if (changed)
	{
		android_set_input_text_jni(activity, input_view, FB_ANDROID_INPUT_BACKSPACE_PAD);
		pthread_mutex_lock(&fb_android.mutex);
		android_reset_input_text_locked();
		pthread_mutex_unlock(&fb_android.mutex);
	}

	return changed;
}

void fb_hAndroidPollEvents(void)
{
	int redraw_active;
	int redraw_console;
	int keyboard_changed;
	int framebuffer_changed;

	keyboard_changed = fb_hAndroidApplyPendingKeyboardVisibility();
	fb_hAndroidPollTextInput();

	pthread_mutex_lock(&fb_android.mutex);
	framebuffer_changed = android_has_dirty_lines_locked();
	redraw_active = fb_android.active && can_render_locked();
	redraw_console = fb_android.console_enabled && !fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (redraw_active && (keyboard_changed || framebuffer_changed))
		fb_hAndroidUpdate();
	else if (redraw_console && keyboard_changed)
		fb_hAndroidConsoleRender();
}

static void draw_rect(ANativeWindow_Buffer *buffer, int x0, int y0, int x1, int y1, uint32_t color)
{
	int x, y;

	if (x0 < 0) x0 = 0;
	if (y0 < 0) y0 = 0;
	if (x1 > buffer->width) x1 = buffer->width;
	if (y1 > buffer->height) y1 = buffer->height;

	for (y = y0; y < y1; ++y)
	{
		uint32_t *row = (uint32_t *)buffer->bits + (size_t)y * (size_t)buffer->stride;
		for (x = x0; x < x1; ++x)
			row[x] = color;
	}
}

static int ensure_scale_buffer_locked(size_t bytes)
{
	unsigned char *new_buffer;

	if (bytes == 0)
		return 0;

	if (fb_android.scale_buffer_size >= bytes)
		return 1;

	new_buffer = (unsigned char *)realloc(fb_android.scale_buffer, bytes);
	if (!new_buffer)
	{
		free(fb_android.scale_buffer);
		fb_android.scale_buffer = NULL;
		fb_android.scale_buffer_size = 0;
		return 0;
	}

	fb_android.scale_buffer = new_buffer;
	fb_android.scale_buffer_size = bytes;
	return 1;
}

static void mark_framebuffer_dirty_locked(void)
{
	if (fb_gfx && fb_gfx->dirty)
		fb_hMemSet(fb_gfx->dirty, TRUE, fb_gfx->h);
}

static void clear_framebuffer_dirty_locked(void)
{
	if (fb_gfx && fb_gfx->dirty)
		fb_hMemSet(fb_gfx->dirty, FALSE, fb_gfx->h);
}

#ifndef GFXLIB_NEVERSCALE
static int divide_round_up(int value, int divisor)
{
	/* Both dimensions are positive. Subtract first to avoid rounding
	 * a large positive size past INT_MAX. */
	return 1 + (value - 1) / divisor;
}
#endif

static int framebuffer_viewport_locked(int dst_w, int dst_h, int *scale, int *skip,
	int *out_w, int *out_h, int *off_x, int *off_y)
{
	int src_w = fb_android.width;
	int src_h = fb_android.height;
#ifndef GFXLIB_NEVERSCALE
	int local_scale;
	int local_skip;
#endif

	if (src_w <= 0 || src_h <= 0 || dst_w <= 0 || dst_h <= 0)
		return 0;
	android_mobile_viewport(src_w, src_h, &dst_w, &dst_h);

#ifdef GFXLIB_NEVERSCALE
	*scale = 1;
	*skip = 1;
	*out_w = src_w;
	*out_h = src_h;
	if (*out_w > dst_w)
		*out_w = dst_w;
	if (*out_h > dst_h)
		*out_h = dst_h;
	*off_x = (dst_w - *out_w) / 2;
	*off_y = (dst_h - *out_h) / 2;
	if (*off_x < 0)
		*off_x = 0;
	if (*off_y < 0)
		*off_y = 0;
	return 1;
#else
	local_scale = dst_w / src_w;
	if (dst_h / src_h < local_scale)
		local_scale = dst_h / src_h;

	if (local_scale >= 1)
	{
		*scale = local_scale;
		*skip = 1;
		*out_w = src_w * local_scale;
		*out_h = src_h * local_scale;
		*off_x = (dst_w - *out_w) / 2;
		*off_y = (dst_h - *out_h) / 2;
		return 1;
	}

	local_skip = divide_round_up(src_w, dst_w);
	if (divide_round_up(src_h, dst_h) > local_skip)
		local_skip = divide_round_up(src_h, dst_h);
	if (local_skip < 1)
		local_skip = 1;

	*scale = 0;
	*skip = local_skip;
	*out_w = divide_round_up(src_w, local_skip);
	*out_h = divide_round_up(src_h, local_skip);
	if (*out_w > dst_w)
		*out_w = dst_w;
	if (*out_h > dst_h)
		*out_h = dst_h;
	*off_x = (dst_w - *out_w) / 2;
	*off_y = (dst_h - *out_h) / 2;
	return 1;
#endif
}

static int clamp_framebuffer_x_locked(int x)
{
	if (x < 0)
		return 0;
	if (x >= fb_android.width)
		return fb_android.width - 1;
	return x;
}

static int clamp_framebuffer_y_locked(int y)
{
	if (y < 0)
		return 0;
	if (y >= fb_android.height)
		return fb_android.height - 1;
	return y;
}

static void map_window_to_framebuffer_locked(float x, float y, int *mapped_x, int *mapped_y)
{
	int win_w = fb_android.window_width > 0 ? fb_android.window_width : fb_android.width;
	int win_h = fb_android.window_height > 0 ? fb_android.window_height : fb_android.height;
	int scale, skip, out_w, out_h, off_x, off_y;
	int local_x, local_y;

	if (!framebuffer_viewport_locked(win_w, win_h, &scale, &skip, &out_w, &out_h, &off_x, &off_y))
	{
		*mapped_x = (int)x;
		*mapped_y = (int)y;
		return;
	}

	local_x = (int)x - off_x;
	local_y = (int)y - off_y;

	if ((local_x < 0) || (local_y < 0) || (local_x >= out_w) || (local_y >= out_h))
	{
		*mapped_x = -1;
		*mapped_y = -1;
		return;
	}

	if (scale >= 1)
	{
		*mapped_x = clamp_framebuffer_x_locked(local_x / scale);
		*mapped_y = clamp_framebuffer_y_locked(local_y / scale);
		return;
	}

	*mapped_x = clamp_framebuffer_x_locked(local_x * skip);
	*mapped_y = clamp_framebuffer_y_locked(local_y * skip);
}

static int touch_find_slot_locked(int id)
{
	int i;

	for (i = 0; i < FB_ANDROID_TOUCH_MAX; ++i)
	{
		if (fb_android.touch[i].active && fb_android.touch[i].id == id)
			return i;
	}

	return -1;
}

static int touch_find_free_slot_locked(void)
{
	int i;

	for (i = 0; i < FB_ANDROID_TOUCH_MAX; ++i)
	{
		if (!fb_android.touch[i].active)
			return i;
	}

	return -1;
}

static void touch_set_locked(int id, int x, int y)
{
	int slot;

	if ((x < 0) || (y < 0))
		return;

	slot = touch_find_slot_locked(id);
	if (slot < 0)
		slot = touch_find_free_slot_locked();
	if (slot < 0)
		return;

	fb_android.touch[slot].active = 1;
	fb_android.touch[slot].id = id;
	fb_android.touch[slot].x = x;
	fb_android.touch[slot].y = y;
}

static void touch_clear_locked(int id)
{
	int slot = touch_find_slot_locked(id);

	if (slot >= 0)
		memset(&fb_android.touch[slot], 0, sizeof(fb_android.touch[slot]));
}

static void touch_clear_all_locked(void)
{
	memset(fb_android.touch, 0, sizeof(fb_android.touch));
}

static int touch_count_locked(void)
{
	int i;
	int count = 0;

	for (i = 0; i < FB_ANDROID_TOUCH_MAX; ++i)
	{
		if (fb_android.touch[i].active)
			count++;
	}

	return count;
}

static int touch_first_locked(int *x, int *y)
{
	int i;

	for (i = 0; i < FB_ANDROID_TOUCH_MAX; ++i)
	{
		if (fb_android.touch[i].active)
		{
			if (x)
				*x = fb_android.touch[i].x;
			if (y)
				*y = fb_android.touch[i].y;
			return 1;
		}
	}

	return 0;
}

int fb_hAndroidGetTouchCount(void)
{
	int count;

	pthread_mutex_lock(&fb_android.mutex);
	count = touch_count_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	return count;
}

int fb_hAndroidGetTouch(int index, int *x, int *y, int *id)
{
	int i;
	int seen = 0;

	if (index < 0)
		return -1;

	pthread_mutex_lock(&fb_android.mutex);
	for (i = 0; i < FB_ANDROID_TOUCH_MAX; ++i)
	{
		if (!fb_android.touch[i].active)
			continue;

		if (seen == index)
		{
			if (x)
				*x = fb_android.touch[i].x;
			if (y)
				*y = fb_android.touch[i].y;
			if (id)
				*id = fb_android.touch[i].id;
			pthread_mutex_unlock(&fb_android.mutex);
			return 0;
		}

		seen++;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	return -1;
}

static int draw_scaled_framebuffer_locked(ANativeWindow_Buffer *buffer, const unsigned char *rgba_pixels,
                                          const ARect *damage, const uint32_t *sampled)
{
	int src_w = fb_android.width;
	int src_h = fb_android.height;
	int src_pitch;
	int scale;
	int skip;
	int out_w;
	int out_h;
	int off_x;
	int off_y;
	int x, y;
	const unsigned char *row;

	if (!buffer || !buffer->bits || buffer->stride < buffer->width ||
	    (!rgba_pixels && !fb_android.blitter) || src_w <= 0 || src_h <= 0 ||
	    buffer->width <= 0 || buffer->height <= 0)
		return 0;

	/* The blitter accepts a signed byte pitch. NativeWindow measures its
	 * stride in pixels, including any padding at the end of each row. */
	const size_t stride = (size_t)buffer->stride;
	if (src_w > INT_MAX / 4 || (size_t)src_w > SIZE_MAX / 4u / (size_t)src_h ||
	    stride > SIZE_MAX / sizeof(uint32_t) / (size_t)buffer->height)
		return 0;

	/*
	 * The Android display mutex protects the visible page until the window
	 * is posted. Read ordinary 32-bit pages directly so a downscaled post
	 * only converts pixels that reach the display. Palette expansion and
	 * repeated scanlines remain the responsibility of the shared blitter.
	 */
	const int direct = !rgba_pixels && fb_gfx->depth == 32 && fb_gfx->scanline_size == 1 &&
	                   fb_gfx->w == src_w && fb_gfx->h == src_h;
	if (rgba_pixels)
	{
		/* The CPU GL provider has already converted the completed frame
		 * to tightly packed, top-down RGBA on the context owner thread. */
		row = rgba_pixels;
		src_pitch = src_w * 4;
	}
	else if (direct)
	{
		src_pitch = fb_gfx->pitch;
		if (!fb_gfx->framebuffer || src_pitch < src_w * 4 ||
		    (size_t)src_pitch > SIZE_MAX / (size_t)src_h)
			return 0;
		row = fb_gfx->framebuffer;
	}
	else
	{
		src_pitch = src_w * 4;
		if (!ensure_scale_buffer_locked((size_t)src_pitch * (size_t)src_h))
			return 0;
		mark_framebuffer_dirty_locked();
		fb_android.blitter(fb_android.scale_buffer, src_pitch);
		row = fb_android.scale_buffer;
	}


	if (!framebuffer_viewport_locked(buffer->width, buffer->height, &scale, &skip,
	    &out_w, &out_h, &off_x, &off_y))
		return 0;

	/* Android may expand the requested bounds when it rotates buffers.
	 * Reconstruct every returned pixel, including any exposed borders. */
	ARect area = { 0, 0, buffer->width, buffer->height };
	if (damage && damage->left >= 0 && damage->top >= 0 &&
	    damage->right <= buffer->width && damage->bottom <= buffer->height &&
	    damage->left < damage->right && damage->top < damage->bottom)
		area = *damage;

	const uint32_t black = rgba(0, 0, 0);
	int top = area.top > off_y ? area.top : off_y;
	int left = area.left > off_x ? area.left : off_x;
	int bottom = area.bottom < off_y + out_h ? area.bottom : off_y + out_h;
	int right = area.right < off_x + out_w ? area.right : off_x + out_w;
	if (left >= right || top >= bottom)
	{
		draw_rect(buffer, area.left, area.top, area.right, area.bottom, black);
		return 1;
	}
	draw_rect(buffer, area.left, area.top, area.right, top, black);
	draw_rect(buffer, area.left, bottom, area.right, area.bottom, black);
	draw_rect(buffer, area.left, top, left, bottom, black);
	draw_rect(buffer, right, top, area.right, bottom, black);

	if (sampled)
	{
		for (y = top; y < bottom; ++y)
		{
			const uint32_t *src = sampled + (size_t)(y - off_y) * (size_t)out_w;
			uint32_t *dst = (uint32_t *)buffer->bits + (size_t)y * stride;
			memcpy(dst + left, src + (left - off_x), (size_t)(right - left) * sizeof(*dst));
		}
		return 1;
	}

	/* An expanded rectangle can begin partway through a repeated pixel.
	 * Divide only once per row, since ARMv7 may need a helper for division. */
	const int repeat = scale > 1 ? scale : 1;
	for (y = top; y < bottom; )
	{
		int source_y = (y - off_y) / repeat;
		int next_y = off_y + (source_y + 1) * repeat;
		const unsigned char *src = row + (size_t)source_y * (size_t)skip * (size_t)src_pitch;
		uint32_t *dst = (uint32_t *)buffer->bits + (size_t)y * stride + left;
		if (repeat == 1)
		{
			for (x = left; x < right; ++x)
				dst[x - left] = android_opaque_pixel(src, (x - off_x) * skip, direct);
		}
		else
		{
			int source_x = (left - off_x) / repeat;
			int next_x = off_x + (source_x + 1) * repeat;
			x = left;
			while (x < right)
			{
				uint32_t pixel = android_opaque_pixel(src, source_x++, direct);
				while (x < right && x < next_x)
					dst[x++ - left] = pixel;
				if (x < right)
					next_x += repeat;
			}
		}
		++y;
		while (y < bottom && y < next_y)
		{
			memcpy((uint32_t *)buffer->bits + (size_t)y * stride + left,
			       dst, (size_t)(right - left) * sizeof(*dst));
			++y;
		}
	}
	return 1;
}

static unsigned glyph_row(char c, int row)
{
	static const unsigned blank[7] = {0, 0, 0, 0, 0, 0, 0};
	static const unsigned dash[7] = {0, 0, 0, 31, 0, 0, 0};
	static const unsigned colon[7] = {0, 4, 4, 0, 4, 4, 0};
	static const unsigned dot[7] = {0, 0, 0, 0, 0, 12, 12};
	static const unsigned zero[7] = {14, 17, 19, 21, 25, 17, 14};
	static const unsigned one[7] = {4, 12, 4, 4, 4, 4, 14};
	static const unsigned two[7] = {14, 17, 1, 2, 4, 8, 31};
	static const unsigned three[7] = {30, 1, 1, 14, 1, 1, 30};
	static const unsigned four[7] = {2, 6, 10, 18, 31, 2, 2};
	static const unsigned five[7] = {31, 16, 30, 1, 1, 17, 14};
	static const unsigned six[7] = {6, 8, 16, 30, 17, 17, 14};
	static const unsigned seven[7] = {31, 1, 2, 4, 8, 8, 8};
	static const unsigned eight[7] = {14, 17, 17, 14, 17, 17, 14};
	static const unsigned nine[7] = {14, 17, 17, 15, 1, 2, 12};
	static const unsigned letters[26][7] =
	{
		{14,17,17,31,17,17,17}, {30,17,17,30,17,17,30}, {14,17,16,16,16,17,14},
		{30,17,17,17,17,17,30}, {31,16,16,30,16,16,31}, {31,16,16,30,16,16,16},
		{14,17,16,23,17,17,15}, {17,17,17,31,17,17,17}, {14,4,4,4,4,4,14},
		{7,2,2,2,18,18,12}, {17,18,20,24,20,18,17}, {16,16,16,16,16,16,31},
		{17,27,21,21,17,17,17}, {17,25,21,19,17,17,17}, {14,17,17,17,17,17,14},
		{30,17,17,30,16,16,16}, {14,17,17,17,21,18,13}, {30,17,17,30,20,18,17},
		{15,16,16,14,1,1,30}, {31,4,4,4,4,4,4}, {17,17,17,17,17,17,14},
		{17,17,17,17,17,10,4}, {17,17,17,21,21,21,10}, {17,17,10,4,10,17,17},
		{17,17,10,4,4,4,4}, {31,1,2,4,8,16,31}
	};
	const unsigned *g = blank;

	if (row <= 0 || row >= 8)
		return 0;

	row--;
	if (c >= 'a' && c <= 'z')
		c = (char)(c - 'a' + 'A');

	if (c >= 'A' && c <= 'Z')
		g = letters[c - 'A'];
	else if (c >= '0' && c <= '9')
	{
		switch (c)
		{
		case '0':
			g = zero;
			break;
		case '1':
			g = one;
			break;
		case '2':
			g = two;
			break;
		case '3':
			g = three;
			break;
		case '4':
			g = four;
			break;
		case '5':
			g = five;
			break;
		case '6':
			g = six;
			break;
		case '7':
			g = seven;
			break;
		case '8':
			g = eight;
			break;
		default:
			g = nine;
			break;
		}
	}
	else if (c == '-')
		g = dash;
	else if (c == ':')
		g = colon;
	else if (c == '.')
		g = dot;

	return g[row];
}

static void draw_char(ANativeWindow_Buffer *buffer, int px, int py, char ch, uint32_t fg, uint32_t bg)
{
	int x, y;

	draw_rect(buffer, px, py, px + FB_ANDROID_FONT_W, py + FB_ANDROID_FONT_H, bg);

	for (y = 0; y < 8; ++y)
	{
		unsigned bits = glyph_row(ch, y);
		int yy = py + y;

		if (yy < 0 || yy >= buffer->height)
			continue;

		for (x = 0; x < 5; ++x)
		{
			int xx = px + x;
			if (xx < 0 || xx >= buffer->width)
				continue;
			if (bits & (1u << (4 - x)))
				*((uint32_t *)buffer->bits + yy * buffer->stride + xx) = fg;
		}
	}
}

static void draw_text(ANativeWindow_Buffer *buffer, int x, int y, const char *text, uint32_t fg, uint32_t bg)
{
	while (*text)
	{
		draw_char(buffer, x, y, *text, fg, bg);
		x += FB_ANDROID_FONT_W;
		text++;
	}
}

static void draw_keyboard_button_locked(ANativeWindow_Buffer *buffer, const ARect *damage)
{
	int x0, y0, x1, y1;
	uint32_t fill;

	if (!keyboard_button_rect_locked(&x0, &y0, &x1, &y1))
		return;

	if (damage && (damage->left >= x1 || damage->right <= x0 ||
	               damage->top >= y1 || damage->bottom <= y0))
		return;

	if (fb_android.keyboard_button_down)
		fill = rgba(94, 128, 200);
	else if (fb_android.keyboard_visible)
		fill = rgba(40, 120, 180);
	else
		fill = rgba(54, 59, 68);
	draw_rect(buffer, x0, y0, x1, y1, rgba(16, 18, 24));
	draw_rect(buffer, x0 + 2, y0 + 2, x1 - 2, y1 - 2, fill);
	draw_text(buffer, x0 + 10, y0 + 16, "KB", rgba(245, 246, 250), fill);
}

/* ------------------------------------------------------------------------- */
/* Window damage and presentation                                            */
/* ------------------------------------------------------------------------- */

static ARect android_window_rect(ARect r, int x, int y, int scale, int skip)
{
	int zoom = scale > 1 ? scale : 1;
	r.left = x + (r.left / skip) * zoom;
	r.top = y + (r.top / skip) * zoom;
	r.right = x + ((r.right - 1) / skip + 1) * zoom;
	r.bottom = y + ((r.bottom - 1) / skip + 1) * zoom;
	return r;
}

/* NativeWindow accepts one damage rectangle. Separate locks would expose
 * partially updated frames. Convert disjoint regions in a retained image
 * and restore the gaps with a row copy on the one native lock instead. */
static int android_convert_regions_locked(const FB_ANDROID_DAMAGE *damage,
                                          const unsigned char *pixels,
                                          int x, int y, int scale, int skip)
{
	int width = fb_android.window_width, height = fb_android.window_height;
	ANativeWindow_Buffer image = { 0 };
	/* Bound the optional cache to 4 MiB on small Android devices.
	 * Larger windows and allocation failures still use one rectangle. */
	const size_t limit = 4u * 1024u * 1024u;
	if (width <= 0 || height <= 0 || (size_t)width > limit / 4 / (size_t)height)
		return 0;
	size_t bytes = (size_t)width * (size_t)height * 4;
	if (bytes > fb_android.converted_bytes)
	{
		uint32_t *buffer = realloc(fb_android.converted, bytes);
		if (!buffer)
			return 0;
		fb_android.converted = buffer;
		fb_android.converted_bytes = bytes;
		fb_android.converted_valid = 0;
	}
	image.bits = fb_android.converted;
	image.width = image.stride = width;
	image.height = height;
	if (!fb_android.converted_valid)
		return draw_scaled_framebuffer_locked(&image, pixels, NULL, NULL);

	for (int i = 0; i < damage->count; ++i)
	{
		ARect area = android_window_rect(damage->rects[i], x, y, scale, skip);
		if (!draw_scaled_framebuffer_locked(&image, pixels, &area, NULL))
			return 0;
	}
	return 1;
}

static int android_copy_regions_locked(ANativeWindow_Buffer *buffer, const ARect *damage)
{
	ARect r = { 0, 0, buffer->width, buffer->height };
	if (!buffer->bits || buffer->stride < buffer->width ||
	    (size_t)buffer->stride > SIZE_MAX / 4 / (size_t)buffer->height)
		return 0;
	if (damage && damage->left >= 0 && damage->top >= 0 &&
	    damage->right <= r.right && damage->bottom <= r.bottom &&
	    damage->right > damage->left && damage->bottom > damage->top)
		r = *damage;
	for (int y = r.top; y < r.bottom; ++y)
	{
		uint32_t *dst = (uint32_t *)buffer->bits + (size_t)y * (size_t)buffer->stride;
		uint32_t *src = fb_android.converted + (size_t)y * (size_t)buffer->width;
		memcpy(dst + r.left, src + r.left, (size_t)(r.right - r.left) * sizeof(*src));
	}
	return 1;
}

static uint64_t android_post_time(void)
{
	struct timespec ts;
	if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
		return 0;
	return (uint64_t)ts.tv_sec * 1000000000u + (uint64_t)ts.tv_nsec;
}

static int android_image_matches_locked(int x, int y, int scale, int skip)
{
	return fb_android.image_valid &&
	       fb_android.window_width == fb_android.image_width &&
	       fb_android.window_height == fb_android.image_height &&
	       x == fb_android.image_x && y == fb_android.image_y &&
	       fb_android.keyboard_button_visible == fb_android.image_button_visible &&
	       fb_android.keyboard_button_down == fb_android.image_button_down &&
	       fb_android.keyboard_visible == fb_android.image_keyboard_visible &&
	       scale == fb_android.image_scale && skip == fb_android.image_skip;
}

/* The caller holds the display mutex from the page check to the post.
 * If a draw is in progress the looper leaves the request pending. */
static void android_post_locked(const unsigned char *rgba_pixels)
{
	ANativeWindow_Buffer buffer;
	ANativeWindow *window = fb_android.window;

	if (fb_android.display_locked || !fb_android.active || !can_render_locked() || !window)
		return;
	if (fb_android.opengl != (rgba_pixels != NULL))
		return;
	if (!rgba_pixels && (!fb_android.blitter || !fb_gfx || !fb_gfx->framebuffer))
		return;

	int w = fb_android.width, h = fb_android.height;
	int win_w = fb_android.window_width, win_h = fb_android.window_height;
	int scale, skip, out_w, out_h, x, y;
	ARect area;
	ARect *request = NULL;
	const uint32_t *sampled = NULL;
	FB_ANDROID_POST_COST *cost = &fb_android.post_cost;
	int cache = 0, converted = 0, compared = 0;
	int calibrate = 0;
	uint64_t started = 0;
	if (!framebuffer_viewport_locked(win_w, win_h, &scale, &skip, &out_w, &out_h, &x, &y))
		return;

	if ((rgba_pixels || (fb_gfx->depth == 32 && fb_gfx->scanline_size == 1 &&
	                     fb_gfx->w == w && fb_gfx->h == h)) && w <= INT_MAX / 4)
	{
		size_t bytes = (size_t)w * 4;
		size_t pitch = rgba_pixels ? bytes : (size_t)fb_gfx->pitch;
		const unsigned char *src = rgba_pixels ? rgba_pixels : fb_gfx->framebuffer;
		if (pitch < bytes || pitch > SIZE_MAX / (size_t)h)
			return;
		size_t saved_bytes = skip > 1 ? (size_t)out_w * (size_t)out_h * 4 :
		                                 bytes * (size_t)h;
		cache = !cost->direct && ensure_scale_buffer_locked(saved_bytes);
		compared = cache && android_image_matches_locked(x, y, scale, skip);
		started = android_post_time();
		if (cache && (compared || skip > 1))
		{
			/* An unmarked page update and an OSMesa FLIP both need a
			 * complete comparison. Ordinary drawing supplies dirty rows. */
			const char *dirty = compared && !rgba_pixels && android_has_dirty_lines_locked() ?
			                    fb_gfx->dirty : NULL;
			int changed;
			if (skip > 1)
			{
				/* realloc supplies word alignment for the native image. */
				uint32_t *image = (void *)fb_android.scale_buffer;
				changed = android_sample_damage(image, src, pitch, out_w, out_h, skip,
				                                !rgba_pixels, dirty, compared, &area);
				sampled = image;
				if (changed)
					area = android_window_rect(area, x, y, 1, 1);
			}
			else
			{
				FB_ANDROID_DAMAGE damage;
				changed = android_find_damage(fb_android.scale_buffer, src, pitch, w, h, dirty, &damage);
				if (changed)
				{
					/* Surface creation can dominate the first lock. Measure a
					 * warm full post on the next real change, excluding this
					 * scan. Unchanged frames still skip the window entirely. */
					calibrate = !cost->calibrated;
					if (!calibrate && android_sparse_damage(&damage))
						converted = android_convert_regions_locked(&damage, rgba_pixels, x, y, scale, skip);
					area = android_window_rect(damage.bounds, x, y, scale, skip);
				}
			}
			if (!changed)
			{
				uint64_t ended = android_post_time();
				if (started && ended > started)
					android_record_damage(cost, ended - started, 0);
				if (!rgba_pixels)
					clear_framebuffer_dirty_locked();
				fb_android.post_pending = FALSE;
				return;
			}
			if (calibrate)
				started = android_post_time();
			else if (area.right <= x + out_w && area.bottom <= y + out_h &&
			    (area.left > x || area.top > y || area.right < x + out_w || area.bottom < y + out_h))
				request = &area;
		}
		else if (cache)
		{
			/* The initial snapshot is a one-time cost. Time the full post
			 * separately so a slow allocation cannot hide a slow scan. */
			if (pitch == bytes)
				memcpy(fb_android.scale_buffer, src, saved_bytes);
			else
				for (int i = 0; i < h; ++i)
					memcpy(fb_android.scale_buffer + (size_t)i * bytes, src + (size_t)i * pitch, bytes);
			started = android_post_time();
		}
	}

	fb_android.image_valid = 0;
	fb_android.converted_valid = 0;
	if (ANativeWindow_lock(window, &buffer, request) != 0)
		return;
	if (buffer.width != win_w || buffer.height != win_h)
	{
		request = NULL;
		cache = converted = 0;
		sampled = NULL;
		started = 0;
		*cost = (FB_ANDROID_POST_COST){ 0 };
		update_window_size_locked();
	}
	int drawn = converted ? android_copy_regions_locked(&buffer, request) :
	                        draw_scaled_framebuffer_locked(&buffer, rgba_pixels, request, sampled);
	if (drawn)
		draw_keyboard_button_locked(&buffer, request);
	if (ANativeWindow_unlockAndPost(window) != 0 || !drawn)
		return;
	if (started || cost->direct)
	{
		uint64_t ended = android_post_time();
		uint64_t elapsed = started && ended > started ? ended - started : 0;
		if (calibrate && elapsed)
		{
			cost->full = elapsed;
			cost->calibrated = 1;
			cost->slow = 0;
		}
		else if (compared)
			android_record_damage(cost, elapsed, !request && !converted);
		else
			android_record_full(cost, elapsed);
	}
	fb_android.image_valid = cache;
	fb_android.converted_valid = converted;
	fb_android.image_scale = scale;
	fb_android.image_skip = skip;
	fb_android.image_width = win_w;
	fb_android.image_height = win_h;
	fb_android.image_x = x;
	fb_android.image_y = y;
	fb_android.image_button_visible = fb_android.keyboard_button_visible;
	fb_android.image_button_down = fb_android.keyboard_button_down;
	fb_android.image_keyboard_visible = fb_android.keyboard_visible;
	if (!rgba_pixels)
		clear_framebuffer_dirty_locked();
	fb_android.post_pending = FALSE;
}

void fb_hAndroidPresentGL(const unsigned char *rgba_pixels)
{
	if (!rgba_pixels)
		return;

	pthread_mutex_lock(&fb_android.mutex);
	android_post_locked(rgba_pixels);
	pthread_mutex_unlock(&fb_android.mutex);
}

/* Android can discard a surface's contents without replacing the window.
 * A redraw callback must restore an unchanged page too. GL presentation
 * stays on the context thread, which will repaint at the next FLIP. */
void fb_hAndroidRedraw(void)
{
	pthread_mutex_lock(&fb_android.mutex);
	fb_android.image_valid = 0;
	if (fb_android.active && !fb_android.opengl)
	{
		fb_android.post_pending = TRUE;
		android_post_locked(NULL);
	}
	pthread_mutex_unlock(&fb_android.mutex);
}

void fb_hAndroidUpdate(void)
{
	pthread_mutex_lock(&fb_android.mutex);
	android_post_locked(NULL);
	pthread_mutex_unlock(&fb_android.mutex);
}

int fb_hAndroidFlushPending(void)
{
	int active;

	pthread_mutex_lock(&fb_android.mutex);
	fb_android.looper_present = TRUE;
	active = fb_android.active && !fb_android.opengl && can_render_locked();
	if (active && fb_android.post_pending)
		android_post_locked(NULL);
	pthread_mutex_unlock(&fb_android.mutex);
	return active;
}

void fb_hAndroidSetConsoleEnabled(int enabled)
{
	int redraw_console;

	pthread_mutex_lock(&fb_android.mutex);
	fb_android.console_enabled = enabled ? 1 : 0;
	redraw_console = fb_android.console_enabled && !fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	if (redraw_console)
		fb_hAndroidConsoleRender();
}

void fb_hAndroidConsoleRender(void)
{
	ANativeWindow_Buffer buffer;
	ANativeWindow *window;
	int cols, rows, first_line, i, line;

	pthread_mutex_lock(&fb_android.mutex);
	window = fb_android.window;
	if (!fb_android.console_enabled || !fb_android.console_has_output ||
	    fb_android.active || !can_render_locked() || !window)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}

	ANativeWindow_setBuffersGeometry(window, 0, 0, WINDOW_FORMAT_RGBA_8888);
	update_window_size_locked();
	if (ANativeWindow_lock(window, &buffer, NULL) != 0)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}

	draw_rect(&buffer, 0, 0, buffer.width, buffer.height, rgba(9, 12, 18));
	cols = buffer.width / FB_ANDROID_FONT_W;
	rows = buffer.height / FB_ANDROID_FONT_H;
	if (cols > FB_ANDROID_CONSOLE_COLS - 1)
		cols = FB_ANDROID_CONSOLE_COLS - 1;
	if (rows > FB_ANDROID_CONSOLE_LINES)
		rows = FB_ANDROID_CONSOLE_LINES;
	if (rows < 1)
		rows = 1;

	first_line = fb_android.console_line - rows + 2;
	if (first_line < 0)
		first_line += FB_ANDROID_CONSOLE_LINES;

	for (i = 0; i < rows - 1; ++i)
	{
		line = (first_line + i) % FB_ANDROID_CONSOLE_LINES;
		fb_android.console[line][cols] = '\0';
		draw_text(&buffer, 6, 6 + i * FB_ANDROID_FONT_H, fb_android.console[line],
			rgba(224, 235, 245), rgba(9, 12, 18));
	}

	draw_keyboard_button_locked(&buffer, NULL);
	ANativeWindow_unlockAndPost(window);
	pthread_mutex_unlock(&fb_android.mutex);
}

void fb_hAndroidConsoleWrite(const char *text, size_t length)
{
	size_t i;

	if (!text || length == 0)
		return;

	pthread_mutex_lock(&fb_android.mutex);
	if (!fb_android.console_enabled)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}
	fb_android.console_has_output = 1;

	for (i = 0; i < length; ++i)
	{
		unsigned char ch = (unsigned char)text[i];

		if (ch == '\r')
			continue;

		if (ch == '\n')
		{
			fb_android.console_line = (fb_android.console_line + 1) % FB_ANDROID_CONSOLE_LINES;
			fb_android.console_col = 0;
			memset(fb_android.console[fb_android.console_line], 0, FB_ANDROID_CONSOLE_COLS);
			continue;
		}

		if (ch == '\b')
		{
			if (fb_android.console_col > 0)
				fb_android.console[fb_android.console_line][--fb_android.console_col] = '\0';
			continue;
		}

		if (fb_android.console_col >= FB_ANDROID_CONSOLE_COLS - 1)
		{
			fb_android.console_line = (fb_android.console_line + 1) % FB_ANDROID_CONSOLE_LINES;
			fb_android.console_col = 0;
			memset(fb_android.console[fb_android.console_line], 0, FB_ANDROID_CONSOLE_COLS);
		}

		if (ch >= 32 && ch < 127)
			fb_android.console[fb_android.console_line][fb_android.console_col++] = (char)ch;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	fb_hAndroidConsoleRender();
}

/*
 * EVENT stores mouse position and button bits in the same union. Publish the
 * position separately before a button transition so a first tap has a usable
 * location and its button mask is not overwritten by the x coordinate.
 */
static void android_post_pointer_event(int type, int x, int y)
{
	EVENT e;
	memset(&e, 0, sizeof(e));
	e.type = EVENT_MOUSE_MOVE;
	e.x = x;
	e.y = y;
	fb_hPostEvent(&e);
	if (type == EVENT_MOUSE_MOVE)
		return;
	memset(&e, 0, sizeof(e));
	e.type = type;
	e.button = BUTTON_LEFT;
	fb_hPostEvent(&e);
}

void fb_hAndroidTouch(float x, float y, int action)
{
	int event_type;
	int mapped_x, mapped_y;
	int x0, y0, x1, y1;
	int toggle_keyboard = 0;
	int is_button_hit = 0;
	int should_redraw = 0;

	pthread_mutex_lock(&fb_android.mutex);
	is_button_hit = keyboard_button_rect_locked(&x0, &y0, &x1, &y1) &&
	    (int)x >= x0 && (int)x < x1 && (int)y >= y0 && (int)y < y1;
	if (is_button_hit)
	{
		android_log_debug("touch hit keyboard btn rect=%d,%d-%d,%d action=%d pt=%d,%d", x0, y0, x1, y1, action, (int)x, (int)y);
		__android_log_print(ANDROID_LOG_INFO, FB_ANDROID_LOG_TAG,
			"keyboard button hit action=%d pt=%d,%d rect=%d,%d-%d,%d",
			action, (int)x, (int)y, x0, y0, x1, y1);
		if (action == AMOTION_EVENT_ACTION_DOWN)
		{
			fb_android.keyboard_button_down = 1;
			should_redraw = 1;
		}
		else if (action == AMOTION_EVENT_ACTION_MOVE && fb_android.keyboard_button_down)
		{
			if ((int)x < x0 || (int)x >= x1 || (int)y < y0 || (int)y >= y1)
			{
				fb_android.keyboard_button_down = 0;
				should_redraw = 1;
			}
		}
		else if (action == AMOTION_EVENT_ACTION_UP && fb_android.keyboard_button_down)
		{
			fb_android.keyboard_button_down = 0;
			should_redraw = 1;
			toggle_keyboard = 1;
		}
		else if (action == AMOTION_EVENT_ACTION_CANCEL)
		{
			fb_android.keyboard_button_down = 0;
			should_redraw = 1;
		}

		pthread_mutex_unlock(&fb_android.mutex);

		if (should_redraw)
			fb_hAndroidUpdate();

		if (toggle_keyboard)
		{
			fb_hAndroidToggleKeyboard();
		}
		return;
	}

	map_window_to_framebuffer_locked(x, y, &mapped_x, &mapped_y);
	if ((mapped_x < 0) || (mapped_y < 0))
	{
		touch_clear_all_locked();
		fb_android.mouse_buttons &= ~BUTTON_LEFT;
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}

	fb_android.mouse_x = mapped_x;
	fb_android.mouse_y = mapped_y;

	if (action == AMOTION_EVENT_ACTION_DOWN)
	{
		touch_set_locked(0, mapped_x, mapped_y);
		fb_android.mouse_buttons |= BUTTON_LEFT;
		fb_android.mouse_latched_buttons |= BUTTON_LEFT;
	}
	else if (action == AMOTION_EVENT_ACTION_MOVE)
	{
		touch_set_locked(0, mapped_x, mapped_y);
		fb_android.mouse_buttons |= BUTTON_LEFT;
	}
	else if (action == AMOTION_EVENT_ACTION_UP || action == AMOTION_EVENT_ACTION_CANCEL)
	{
		touch_clear_locked(0);
		fb_android.mouse_buttons &= ~BUTTON_LEFT;
	}

	if (!can_post_input_locked())
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	if (action == AMOTION_EVENT_ACTION_MOVE)
		event_type = EVENT_MOUSE_MOVE;
	else if (action == AMOTION_EVENT_ACTION_DOWN)
		event_type = EVENT_MOUSE_BUTTON_PRESS;
	else if (action == AMOTION_EVENT_ACTION_UP || action == AMOTION_EVENT_ACTION_CANCEL)
		event_type = EVENT_MOUSE_BUTTON_RELEASE;
	else
		return;
	android_post_pointer_event(event_type, mapped_x, mapped_y);
}

void fb_hAndroidTouchEvent(const AInputEvent *event)
{
	int action_full;
	int action;
	int action_index;
	int pointer_count;
	int action_id = 0;
	int action_x = -1;
	int action_y = -1;
	int x0, y0, x1, y1;
	int i;
	int count_before;
	int count_after;
	int can_post;
	int event_type = 0;

	if (!event)
		return;

	action_full = AMotionEvent_getAction(event);
	action = action_full & AMOTION_EVENT_ACTION_MASK;
	action_index = (action_full & AMOTION_EVENT_ACTION_POINTER_INDEX_MASK) >>
		AMOTION_EVENT_ACTION_POINTER_INDEX_SHIFT;
	pointer_count = (int)AMotionEvent_getPointerCount(event);

	if (pointer_count <= 0)
		return;
	if ((action_index < 0) || (action_index >= pointer_count))
		action_index = 0;

	pthread_mutex_lock(&fb_android.mutex);
	if (keyboard_button_rect_locked(&x0, &y0, &x1, &y1))
	{
		float raw_x = AMotionEvent_getX(event, action_index);
		float raw_y = AMotionEvent_getY(event, action_index);
		int keyboard_action = action;

		if ((keyboard_action == AMOTION_EVENT_ACTION_POINTER_DOWN) ||
		    (keyboard_action == AMOTION_EVENT_ACTION_POINTER_UP))
		{
			keyboard_action = (keyboard_action == AMOTION_EVENT_ACTION_POINTER_DOWN) ?
				AMOTION_EVENT_ACTION_DOWN : AMOTION_EVENT_ACTION_UP;
		}

		if (fb_android.keyboard_button_down ||
		    ((int)raw_x >= x0 && (int)raw_x < x1 && (int)raw_y >= y0 && (int)raw_y < y1))
		{
			pthread_mutex_unlock(&fb_android.mutex);
			fb_hAndroidTouch(raw_x, raw_y, keyboard_action);
			return;
		}
	}

	count_before = touch_count_locked();

	if (action == AMOTION_EVENT_ACTION_CANCEL)
	{
		touch_clear_all_locked();
		fb_android.mouse_buttons &= ~BUTTON_LEFT;
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}

	action_id = (int)AMotionEvent_getPointerId(event, action_index);

	for (i = 0; i < pointer_count; ++i)
	{
		int id = (int)AMotionEvent_getPointerId(event, i);
		int mapped_x;
		int mapped_y;

		map_window_to_framebuffer_locked(AMotionEvent_getX(event, i),
			AMotionEvent_getY(event, i), &mapped_x, &mapped_y);

		if (i == action_index)
		{
			action_x = mapped_x;
			action_y = mapped_y;
		}

		if (((action == AMOTION_EVENT_ACTION_UP) ||
		     (action == AMOTION_EVENT_ACTION_POINTER_UP)) &&
		    (i == action_index))
		{
			continue;
		}

		if ((mapped_x >= 0) && (mapped_y >= 0))
			touch_set_locked(id, mapped_x, mapped_y);
		else
			touch_clear_locked(id);
	}

	if ((action == AMOTION_EVENT_ACTION_UP) ||
	    (action == AMOTION_EVENT_ACTION_POINTER_UP))
	{
		touch_clear_locked(action_id);
	}

	count_after = touch_count_locked();

	if (count_after > 0)
	{
		int first_x;
		int first_y;

		if (touch_first_locked(&first_x, &first_y))
		{
			fb_android.mouse_x = first_x;
			fb_android.mouse_y = first_y;
		}
		fb_android.mouse_buttons |= BUTTON_LEFT;
	}
	else
	{
		fb_android.mouse_buttons &= ~BUTTON_LEFT;
	}

	if ((action == AMOTION_EVENT_ACTION_DOWN) ||
	    (action == AMOTION_EVENT_ACTION_POINTER_DOWN))
	{
		fb_android.mouse_latched_buttons |= BUTTON_LEFT;
	}

	if (count_before == 0 && count_after > 0)
		event_type = EVENT_MOUSE_BUTTON_PRESS;
	else if (count_before > 0 && count_after == 0)
		event_type = EVENT_MOUSE_BUTTON_RELEASE;
	else if (count_after > 0)
		event_type = EVENT_MOUSE_MOVE;

	can_post = can_post_input_locked();
	if ((action_x < 0) || (action_y < 0))
		touch_first_locked(&action_x, &action_y);
	pthread_mutex_unlock(&fb_android.mutex);

	if (!can_post || !event_type || (action_x < 0) || (action_y < 0))
		return;

	android_post_pointer_event(event_type, action_x, action_y);
}

static int android_key_to_scancode(int32_t keycode)
{
	/* Android letters are alphabetical; PC/FreeBASIC scan codes follow the
	 * physical keyboard rows. Arithmetic from SC_A gives incorrect chords. */
	static const int letters[26] = {
		SC_A, SC_B, SC_C, SC_D, SC_E, SC_F, SC_G, SC_H, SC_I,
		SC_J, SC_K, SC_L, SC_M, SC_N, SC_O, SC_P, SC_Q, SC_R,
		SC_S, SC_T, SC_U, SC_V, SC_W, SC_X, SC_Y, SC_Z
	};
	if (keycode >= AKEYCODE_A && keycode <= AKEYCODE_Z)
		return letters[keycode - AKEYCODE_A];
	if (keycode >= AKEYCODE_1 && keycode <= AKEYCODE_9)
		return SC_1 + (keycode - AKEYCODE_1);
	if (keycode == AKEYCODE_0)
		return SC_0;

	switch (keycode)
	{
	case AKEYCODE_ESCAPE: return SC_ESCAPE;
	case AKEYCODE_DEL: return SC_BACKSPACE;
	case AKEYCODE_TAB: return SC_TAB;
	case AKEYCODE_ENTER: return SC_ENTER;
	case AKEYCODE_SPACE: return SC_SPACE;
	case AKEYCODE_MINUS: return SC_MINUS;
	case AKEYCODE_EQUALS: return SC_EQUALS;
	case AKEYCODE_COMMA: return SC_COMMA;
	case AKEYCODE_PERIOD: return SC_PERIOD;
	case AKEYCODE_GRAVE: return SC_TILDE;
	case AKEYCODE_LEFT_BRACKET: return SC_LEFTBRACKET;
	case AKEYCODE_RIGHT_BRACKET: return SC_RIGHTBRACKET;
	case AKEYCODE_BACKSLASH: return SC_BACKSLASH;
	case AKEYCODE_SEMICOLON: return SC_SEMICOLON;
	case AKEYCODE_APOSTROPHE: return SC_QUOTE;
	case AKEYCODE_SLASH: return SC_SLASH;
	case AKEYCODE_DPAD_LEFT: return SC_LEFT;
	case AKEYCODE_DPAD_RIGHT: return SC_RIGHT;
	case AKEYCODE_DPAD_UP: return SC_UP;
	case AKEYCODE_DPAD_DOWN: return SC_DOWN;
	case AKEYCODE_MOVE_HOME: return SC_HOME;
	case AKEYCODE_MOVE_END: return SC_END;
	case AKEYCODE_FORWARD_DEL: return SC_DELETE;
	case AKEYCODE_PAGE_UP: return SC_PAGEUP;
	case AKEYCODE_PAGE_DOWN: return SC_PAGEDOWN;
	case AKEYCODE_INSERT: return SC_INSERT;
	case AKEYCODE_CTRL_LEFT:
	case AKEYCODE_CTRL_RIGHT: return SC_CONTROL;
	case AKEYCODE_ALT_LEFT:
	case AKEYCODE_ALT_RIGHT: return SC_ALT;
	case AKEYCODE_SHIFT_LEFT: return SC_LSHIFT;
	case AKEYCODE_SHIFT_RIGHT: return SC_RSHIFT;
	default: return 0;
	}
}

static int android_key_to_ascii(int32_t keycode)
{
	if (keycode >= AKEYCODE_A && keycode <= AKEYCODE_Z)
		return 'a' + (keycode - AKEYCODE_A);
	if (keycode >= AKEYCODE_0 && keycode <= AKEYCODE_9)
		return '0' + (keycode - AKEYCODE_0);

	switch (keycode)
	{
	case AKEYCODE_ESCAPE: return 27; /* ASCII ESC */
	case AKEYCODE_DEL: return KEY_BACKSPACE;
	case AKEYCODE_TAB: return KEY_TAB;
	case AKEYCODE_ENTER: return '\r';
	case AKEYCODE_SPACE: return ' ';
	case AKEYCODE_MINUS: return '-';
	case AKEYCODE_EQUALS: return '=';
	case AKEYCODE_COMMA: return ',';
	case AKEYCODE_PERIOD: return '.';
	case AKEYCODE_GRAVE: return '`';
	case AKEYCODE_LEFT_BRACKET: return '[';
	case AKEYCODE_RIGHT_BRACKET: return ']';
	case AKEYCODE_BACKSLASH: return '\\';
	case AKEYCODE_SEMICOLON: return ';';
	case AKEYCODE_APOSTROPHE: return '\'';
	case AKEYCODE_SLASH: return '/';
	default: return 0;
	}
}

static void android_set_gfx_key_state(int code, int pressed)
{
	if (fb_gfx && code > 0 && code < 128)
		fb_gfx->key[code] = pressed ? TRUE : FALSE;
}

void fb_hAndroidKey(int32_t keycode, int action, int unicode)
{
	EVENT e;
	int scancode;
	int key = 0;

	pthread_mutex_lock(&fb_android.mutex);
	if (!can_post_input_locked())
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return;
	}
	pthread_mutex_unlock(&fb_android.mutex);

	scancode = android_key_to_scancode(keycode);
	if (!scancode && unicode <= 0)
		return;

	if (unicode > 0 && unicode <= 255)
		key = unicode;
	else
		key = android_key_to_ascii(keycode);

	if (!key && scancode)
		key = fb_hScancodeToExtendedKey(scancode);

	memset(&e, 0, sizeof(e));
	if (action == AKEY_EVENT_ACTION_DOWN)
	{
		e.type = EVENT_KEY_PRESS;
		DRIVER_LOCK();
		android_set_gfx_key_state(scancode, TRUE);
		if (key == '`')
			android_set_gfx_key_state(key, TRUE);
		if (key > 0)
			fb_hPostKey(key);
		DRIVER_UNLOCK();
	}
	else if (action == AKEY_EVENT_ACTION_UP)
	{
		e.type = EVENT_KEY_RELEASE;
		DRIVER_LOCK();
		android_set_gfx_key_state(scancode, FALSE);
		if (key == '`')
			android_set_gfx_key_state(key, FALSE);
		DRIVER_UNLOCK();
	}
	else
		return;

	e.scancode = scancode;
	e.ascii = android_event_ascii(key);
	fb_hPostEvent(&e);
}

JNIEXPORT jboolean JNICALL Java_org_freebasic_android_FreeBasicNativeActivity_nativeDispatchImeKey
	(JNIEnv *env, jclass cls, jint keycode, jint action, jint unicode)
{
	(void)env;
	(void)cls;

	fb_hAndroidKey((int32_t)keycode, (int)action, (int)unicode);
	return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL Java_org_freebasic_android_FreeBasicInputView_nativeDispatchImeKey
	(JNIEnv *env, jclass cls, jint keycode, jint action, jint unicode)
{
	(void)env;
	(void)cls;

	fb_hAndroidKey((int32_t)keycode, (int)action, (int)unicode);
	return JNI_TRUE;
}

JNIEXPORT void JNICALL Java_org_freebasic_android_FreeBasicNativeActivity_nativeSetKeyboardButtonVisible
	(JNIEnv *env, jclass cls, jboolean visible)
{
	(void)env;
	(void)cls;

	fb_hAndroidSetKeyboardButtonVisible(visible == JNI_TRUE);
}

int fb_hAndroidGetJoystick(int id, ssize_t *buttons,
						   float *a1, float *a2,
						   float *a3, float *a4,
						   float *a5, float *a6,
						   float *a7, float *a8)
{
	FB_ANDROID_GAMEPAD_STATE *pad;

	if ((id < 0) || (id >= FB_ANDROID_GAMEPAD_MAX))
		return FALSE;
	android_refresh_gamepad_devices();

	pthread_mutex_lock(&fb_android.mutex);
	pad = &fb_android.gamepad[id];
	if (!pad->seen || !pad->connected)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return FALSE;
	}

	if (buttons)
		*buttons = pad->buttons;
	if (a1)
		*a1 = pad->axis[0];
	if (a2)
		*a2 = pad->axis[1];
	if (a3)
		*a3 = pad->axis[2];
	if (a4)
		*a4 = pad->axis[3];
	if (a5)
		*a5 = pad->axis[4];
	if (a6)
		*a6 = pad->axis[5];
	if (a7)
		*a7 = pad->axis[6];
	if (a8)
		*a8 = pad->axis[7];

	pthread_mutex_unlock(&fb_android.mutex);
	return TRUE;
}

int fb_hAndroidGetXPad(int id, ssize_t *buttons,
					   float *lstick_x, float *lstick_y,
					   float *rstick_x, float *rstick_y,
					   float *ltrigger, float *rtrigger,
					   ssize_t *dpad)
{
	FB_ANDROID_GAMEPAD_STATE *pad;

	if ((id < 0) || (id >= FB_ANDROID_GAMEPAD_MAX))
		return XPAD_STATUS_MISSING;
	android_refresh_gamepad_devices();

	pthread_mutex_lock(&fb_android.mutex);
	pad = &fb_android.gamepad[id];
	if (!pad->seen)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return XPAD_STATUS_MISSING;
	}
	if (!pad->connected)
	{
		pthread_mutex_unlock(&fb_android.mutex);
		return XPAD_STATUS_DISCONNECTED;
	}

	if (buttons) {
		*buttons = pad->buttons;
		if (pad->left_trigger > FB_ANDROID_GAMEPAD_TRIGGER_BUTTON_THRESHOLD)
			*buttons |= XPAD_BUTTON_L2;
		if (pad->right_trigger > FB_ANDROID_GAMEPAD_TRIGGER_BUTTON_THRESHOLD)
			*buttons |= XPAD_BUTTON_R2;
	}
	if (lstick_x)
		*lstick_x = pad->axis[0];
	if (lstick_y)
		*lstick_y = -pad->axis[1];
	if (rstick_x)
		*rstick_x = pad->axis[2];
	if (rstick_y)
		*rstick_y = -pad->axis[3];
	if (ltrigger)
		*ltrigger = pad->left_trigger;
	if (rtrigger)
		*rtrigger = pad->right_trigger;
	if (dpad)
		*dpad = pad->dpad;

	pthread_mutex_unlock(&fb_android.mutex);
	return XPAD_STATUS_CONNECTED;
}

void fb_hAndroidScreenInfo(ssize_t *width, ssize_t *height, ssize_t *depth, ssize_t *refresh)
{
	pthread_mutex_lock(&fb_android.mutex);
	update_window_size_locked();
	*width = fb_android.window_width > 0 ? fb_android.window_width : 800;
	*height = fb_android.window_height > 0 ? fb_android.window_height : 480;
	*depth = 32;
	*refresh = 60;
	pthread_mutex_unlock(&fb_android.mutex);
}

ssize_t fb_hGetWindowHandle(void)
{
	ssize_t handle;

	pthread_mutex_lock(&fb_android.mutex);
	handle = (ssize_t)(intptr_t)fb_android.window;
	pthread_mutex_unlock(&fb_android.mutex);

	return handle;
}

ssize_t fb_hGetDisplayHandle(void)
{
	return fb_hAndroidOpenGLDisplayHandle();
}

ANativeWindow *fb_hAndroidAcquireWindow(unsigned *generation, int *renderable)
{
	ANativeWindow *window;

	pthread_mutex_lock(&fb_android.mutex);
	window = fb_android.window;
	if (window)
		ANativeWindow_acquire(window);
	if (generation)
		*generation = fb_android.surface_generation;
	if (renderable)
		*renderable = fb_android.active && can_render_locked();
	pthread_mutex_unlock(&fb_android.mutex);

	return window;
}

/* end of gfx_android.c */
