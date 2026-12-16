/* FreeBASIC Android APK template: fb_android_app.c
 * Purpose: Connect NativeActivity lifetime to the BASIC program and its drivers.
 * Responsibilities: Native threads, input, assets and optional service binding.
 * Java permission prompts and application network policy belong elsewhere.
 */
#include <android/input.h>
#include <android/asset_manager.h>
#include <android/log.h>
#include <android/looper.h>
#include <android/native_activity.h>
#include <android/native_window.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <jni.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define FB_ANDROID_LOG_TAG "FreeBASIC"
#define FB_ANDROID_LOOPER_INPUT 1
#define FB_ANDROID_LOOPER_STDOUT 2

#if defined(__aarch64__)
#define FB_ANDROID_ABI_DIRECTORY "arm64-v8a"
#define FB_ANDROID_FBC_TARGET "android-aarch64"
#define FB_ANDROID_CLANG_TARGET "aarch64-linux-android24"
#elif defined(__arm__)
#define FB_ANDROID_ABI_DIRECTORY "armeabi-v7a"
#define FB_ANDROID_FBC_TARGET "android-arm"
#define FB_ANDROID_CLANG_TARGET "armv7a-linux-androideabi24"
#elif defined(__x86_64__)
#define FB_ANDROID_ABI_DIRECTORY "x86_64"
#define FB_ANDROID_FBC_TARGET "android-x86_64"
#define FB_ANDROID_CLANG_TARGET "x86_64-linux-android24"
#else
#error "Tiko's Android host supports ARMv7, ARM64 and x86_64"
#endif

#ifndef FB_ANDROID_KEYBOARD_ENABLED
#define FB_ANDROID_KEYBOARD_ENABLED 1
#endif

#if defined(__GNUC__)
#define FB_ANDROID_WEAK __attribute__((weak))
#else
#define FB_ANDROID_WEAK
#endif

int fb_android_program_main(int argc, char **argv) FB_ANDROID_WEAK;
int FB_ANDROID_PROGRAM_MAIN(int argc, char **argv) FB_ANDROID_WEAK;
extern const int __fb_app_mode_gui_enabled FB_ANDROID_WEAK;
void fb_AllocateMainFBThread(void) FB_ANDROID_WEAK;
void fb_hAndroidSetActivity(ANativeActivity *activity) FB_ANDROID_WEAK;
void fb_hNotifyAndroidSetActivity(ANativeActivity *activity) FB_ANDROID_WEAK;
void fb_hAndroidSetAppFilesPath(const char *path) FB_ANDROID_WEAK;
void fb_hAndroidSetKeyboardEnabled(int enabled) FB_ANDROID_WEAK;
void fb_hAndroidSetWindow(ANativeWindow *window) FB_ANDROID_WEAK;
void fb_hAndroidTouch(float x, float y, int action) FB_ANDROID_WEAK;
void fb_hAndroidTouchEvent(const AInputEvent *event) FB_ANDROID_WEAK;
void fb_hAndroidKey(int32_t keycode, int action, int unicode) FB_ANDROID_WEAK;
void fb_hAndroidGamepadMotion(const AInputEvent *event) FB_ANDROID_WEAK;
void fb_hAndroidGamepadKey(const AInputEvent *event) FB_ANDROID_WEAK;
void fb_hAndroidSetConsoleEnabled(int enabled) FB_ANDROID_WEAK;
void fb_hAndroidConsoleWrite(const char *text, size_t length) FB_ANDROID_WEAK;
void fb_hAndroidConsoleRender(void) FB_ANDROID_WEAK;
void fb_hAndroidUpdate(void) FB_ANDROID_WEAK;
void fb_hAndroidRedraw(void) FB_ANDROID_WEAK;
int fb_hAndroidFlushPending(void) FB_ANDROID_WEAK;
void fb_hAndroidGfxSetLifecycle(int started, int resumed, int focused) FB_ANDROID_WEAK;
void fb_hAndroidSfxSetLifecycle(int started, int resumed) FB_ANDROID_WEAK;
int fb_sfxEnsureInit(void) FB_ANDROID_WEAK;

/*
 * FreeBASIC's generated entry calls fb_End(), which calls exit(). In an
 * Android NativeActivity that would kill the whole process from the program
 * thread before the bridge can report the program's result to logcat.
 */
static __thread jmp_buf *fb_android_exit_jump;
static __thread int fb_android_exit_status;

typedef struct FB_ANDROID_APP
{
	ANativeActivity *activity;
	char files_dir[PATH_MAX];
	ALooper *looper;
	AInputQueue *input_queue;
	ANativeWindow *window;
	pthread_mutex_t mutex;
	pthread_mutex_t stdout_mutex;
	pthread_cond_t cond;
	pthread_t looper_thread;
	pthread_t program_thread;
	int looper_thread_started;
	int program_thread_started;
	int destroyed;
	int stdio_ready;
	int started;
	int resumed;
	int focused;
	int finish_requested;
	int stdout_pipe[2];
	int stdin_pipe[2];
} FB_ANDROID_APP;

/* The NativeActivity host owns one app instance and one foreground program. */
static FB_ANDROID_APP *fb_android_active_app;

/* -1 keeps the APK's build-time mode; 0/1 select the current F5 program mode. */
static atomic_int fb_android_console_override = ATOMIC_VAR_INIT(-1);

/* dladdr uses this address to find the APK library directory. */
static const char fb_android_app_path_marker;

static void fb_android_log(const char *text)
{
	if (text && *text)
		__android_log_write(ANDROID_LOG_INFO, FB_ANDROID_LOG_TAG, text);
}

static JNIEnv *fb_android_attach_java(FB_ANDROID_APP *app, int *attached)
{
	JNIEnv *env = NULL;
	jint status;

	if (attached)
		*attached = 0;
	if (!app || !app->activity || !app->activity->vm)
		return NULL;

	status = (*app->activity->vm)->GetEnv(app->activity->vm,
										 (void **)&env, JNI_VERSION_1_6);
	if (status == JNI_OK)
		return env;
	if (status != JNI_EDETACHED ||
	    (*app->activity->vm)->AttachCurrentThread(app->activity->vm,
												  &env, NULL) != JNI_OK)
		return NULL;
	if (attached)
		*attached = 1;
	return env;
}

static void fb_android_detach_java(FB_ANDROID_APP *app, int attached)
{
	if (attached && app && app->activity && app->activity->vm)
		(*app->activity->vm)->DetachCurrentThread(app->activity->vm);
}

int fb_android_export_program_apk(const char *template_asset,
								  const char *output_path,
								  const char *arm_library,
								  const char *arm64_library,
								  const char *x86_library)
{
	FB_ANDROID_APP *app = fb_android_active_app;
	JNIEnv *env;
	jclass activity_class = NULL;
	jstring template_string = NULL;
	jstring output_string = NULL;
	jstring arm_string = NULL;
	jstring arm64_string = NULL;
	jstring x86_string = NULL;
	jmethodID export_method;
	int attached = 0;
	int result = -1;

	if (!app || !app->activity || !template_asset || !output_path ||
	    !arm_library || !arm64_library || !x86_library)
		return -1;

	env = fb_android_attach_java(app, &attached);
	if (!env)
		return -1;

	activity_class = (*env)->GetObjectClass(env, app->activity->clazz);
	if (!activity_class)
	{
		fb_android_log("FreeBASIC Android Activity class is missing");
		goto cleanup;
	}

	export_method = (*env)->GetMethodID(
		env, activity_class, "exportProgramApkFromNative",
		"(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;"
		"Ljava/lang/String;Ljava/lang/String;)I");
	if (!export_method)
	{
		fb_android_log("FreeBASIC Android APK export method is missing");
		goto cleanup;
	}

	template_string = (*env)->NewStringUTF(env, template_asset);
	output_string = (*env)->NewStringUTF(env, output_path);
	arm_string = (*env)->NewStringUTF(env, arm_library);
	arm64_string = (*env)->NewStringUTF(env, arm64_library);
	x86_string = (*env)->NewStringUTF(env, x86_library);
	if (!template_string || !output_string || !arm_string ||
	    !arm64_string || !x86_string)
	{
		fb_android_log("FreeBASIC Android could not encode APK export paths");
		goto cleanup;
	}

	result = (*env)->CallIntMethod(
		env, app->activity->clazz, export_method,
		template_string, output_string, arm_string, arm64_string, x86_string);
	if ((*env)->ExceptionCheck(env))
	{
		(*env)->ExceptionClear(env);
		fb_android_log("FreeBASIC Android APK export raised a Java exception");
		result = -1;
	}

cleanup:
	if (x86_string)
		(*env)->DeleteLocalRef(env, x86_string);
	if (arm64_string)
		(*env)->DeleteLocalRef(env, arm64_string);
	if (arm_string)
		(*env)->DeleteLocalRef(env, arm_string);
	if (output_string)
		(*env)->DeleteLocalRef(env, output_string);
	if (template_string)
		(*env)->DeleteLocalRef(env, template_string);
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);
	fb_android_detach_java(app, attached);
	return result;
}

static jmethodID fb_android_get_activity_method(JNIEnv *env, jobject activity,
													 const char *name,
													 const char *signature,
													 jclass *activity_class)
{
	if (activity_class)
		*activity_class = NULL;
	if (!env || !activity || !name || !signature)
		return NULL;

	if (activity_class)
		*activity_class = (*env)->GetObjectClass(env, activity);
	if (!activity_class || !*activity_class)
		return NULL;
	return (*env)->GetMethodID(env, *activity_class, name, signature);
}

static void fb_android_console_show_java(FB_ANDROID_APP *app, int visible)
{
	JNIEnv *env;
	jclass activity_class = NULL;
	jmethodID method;
	int attached = 0;

	env = fb_android_attach_java(app, &attached);
	if (!env)
		return;
	method = fb_android_get_activity_method(env, app->activity->clazz,
												"showConsoleFromNative", "(Z)V",
												&activity_class);
	if (method)
	{
		(*env)->CallVoidMethod(env, app->activity->clazz, method,
						   visible ? JNI_TRUE : JNI_FALSE);
		fb_android_log(visible ? "Tiko Android console overlay requested" :
												 "Tiko Android console overlay hidden");
	}
	else
		fb_android_log("Tiko Android console overlay method is missing");
	if ((*env)->ExceptionCheck(env))
	{
		(*env)->ExceptionClear(env);
		fb_android_log("FreeBASIC Android could not update the console overlay");
	}
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);
	fb_android_detach_java(app, attached);
}

static void fb_android_console_append_java(FB_ANDROID_APP *app,
											  const char *text, size_t length)
{
	JNIEnv *env;
	jclass activity_class = NULL;
	jmethodID method;
	jbyteArray bytes;
	int attached = 0;

	if (!text || length == 0 || length > (size_t)INT_MAX)
		return;
	env = fb_android_attach_java(app, &attached);
	if (!env)
		return;
	method = fb_android_get_activity_method(env, app->activity->clazz,
												"appendConsoleOutputFromNative", "([B)V",
												&activity_class);
	if (!method)
		goto cleanup;
	bytes = (*env)->NewByteArray(env, (jsize)length);
	if (!bytes)
		goto cleanup;
	(*env)->SetByteArrayRegion(env, bytes, 0, (jsize)length, (const jbyte *)text);
	if (!(*env)->ExceptionCheck(env))
		(*env)->CallVoidMethod(env, app->activity->clazz, method, bytes);
	(*env)->DeleteLocalRef(env, bytes);
	if ((*env)->ExceptionCheck(env))
	{
		(*env)->ExceptionClear(env);
		fb_android_log("FreeBASIC Android could not append console output");
	}

cleanup:
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);
	fb_android_detach_java(app, attached);
}

static void fb_android_console_finished_java(FB_ANDROID_APP *app, int status)
{
	JNIEnv *env;
	jclass activity_class = NULL;
	jmethodID method;
	int attached = 0;

	env = fb_android_attach_java(app, &attached);
	if (!env)
		return;
	method = fb_android_get_activity_method(env, app->activity->clazz,
												"finishConsoleProgramFromNative", "(I)V",
												&activity_class);
	if (method)
		(*env)->CallVoidMethod(env, app->activity->clazz, method, status);
	if ((*env)->ExceptionCheck(env))
	{
		(*env)->ExceptionClear(env);
		fb_android_log("FreeBASIC Android could not finish the console overlay");
	}
	if (activity_class)
		(*env)->DeleteLocalRef(env, activity_class);
	fb_android_detach_java(app, attached);
}

static int fb_android_console_enabled(void)
{
	int override = atomic_load_explicit(&fb_android_console_override,
										 memory_order_acquire);
	if (override >= 0)
		return override;
#if defined(FB_ANDROID_DEFAULT_GUI)
	return FB_ANDROID_DEFAULT_GUI ? 0 : 1;
#else
	return &__fb_app_mode_gui_enabled ? 0 : 1;
#endif
}

static void fb_android_apply_app_mode(void)
{
	if (fb_hAndroidSetConsoleEnabled)
		fb_hAndroidSetConsoleEnabled(fb_android_console_enabled());
}

static void fb_android_render_console_if_enabled(void)
{
	if (fb_android_console_enabled() && fb_hAndroidConsoleRender)
		fb_hAndroidConsoleRender();
}

void fb_android_set_console_mode(int enabled)
{
	int console_enabled;

	atomic_store_explicit(&fb_android_console_override,
						  enabled < 0 ? -1 : (enabled ? 1 : 0),
						  memory_order_release);
	console_enabled = fb_android_console_enabled();
	if (fb_hAndroidSetConsoleEnabled)
		fb_hAndroidSetConsoleEnabled(console_enabled);
	if (console_enabled && fb_hAndroidConsoleRender)
		fb_hAndroidConsoleRender();
	fb_android_console_show_java(fb_android_active_app, console_enabled);
}

static int fb_android_mkdir_p(const char *path)
{
	char buffer[1024];
	size_t len;
	char *p;

	if (!path || !*path)
		return -1;

	len = strlen(path);
	if (len >= sizeof(buffer))
		return -1;

	memcpy(buffer, path, len + 1);
	for (p = buffer + 1; *p; ++p)
	{
		if (*p != '/')
			continue;
		*p = '\0';
		if (mkdir(buffer, 0700) != 0 && errno != EEXIST)
			return -1;
		*p = '/';
	}

	if (mkdir(buffer, 0700) != 0 && errno != EEXIST)
		return -1;

	return 0;
}

static int fb_android_join_path(char *dst, size_t dst_len, const char *left, const char *right)
{
	int written;

	if (!dst || !left || !right)
		return -1;

	if (*right == '\0')
		written = snprintf(dst, dst_len, "%s", left);
	else if (*left == '\0')
		written = snprintf(dst, dst_len, "%s", right);
	else
		written = snprintf(dst, dst_len, "%s/%s", left, right);

	if (written < 0 || (size_t)written >= dst_len)
		return -1;

	return 0;
}

static void fb_android_prepare_selfhost_environment(const char *files_dir,
											 const char *external_files_dir)
{
	Dl_info library_info;
	const char *separator;
	size_t directory_length;
	char native_library_dir[PATH_MAX];
	char toolchain_root[PATH_MAX];
	char toolchain_dir[PATH_MAX];
	char apk_builder_dir[PATH_MAX];
	char apk_export_dir[PATH_MAX];
	char fbc_path[PATH_MAX];
	char clang_path[PATH_MAX];
	char linker_path[PATH_MAX];
	char temporary_dir[PATH_MAX];

	if (!files_dir || !*files_dir)
		return;

	memset(&library_info, 0, sizeof(library_info));
	if (dladdr(&fb_android_app_path_marker, &library_info) == 0 ||
	    !library_info.dli_fname)
	{
		fb_android_log("FreeBASIC Android could not locate its native libraries");
		return;
	}

	separator = strrchr(library_info.dli_fname, '/');
	if (!separator || separator == library_info.dli_fname)
	{
		fb_android_log("FreeBASIC Android native library path is invalid");
		return;
	}

	directory_length = (size_t)(separator - library_info.dli_fname);
	if (directory_length >= sizeof(native_library_dir))
	{
		fb_android_log("FreeBASIC Android native library path is too long");
		return;
	}
	memcpy(native_library_dir, library_info.dli_fname, directory_length);
	native_library_dir[directory_length] = '\0';

	if (fb_android_join_path(toolchain_root, sizeof(toolchain_root),
							 files_dir, "toolchain") != 0 ||
	    fb_android_join_path(toolchain_dir, sizeof(toolchain_dir),
							 toolchain_root, FB_ANDROID_ABI_DIRECTORY) != 0 ||
	    fb_android_join_path(apk_builder_dir, sizeof(apk_builder_dir),
							 toolchain_root, "apk-builder") != 0 ||
	    fb_android_join_path(fbc_path, sizeof(fbc_path),
							 native_library_dir, "libfbc.so") != 0 ||
	    fb_android_join_path(clang_path, sizeof(clang_path),
							 native_library_dir, "libtiko-clang-driver.so") != 0 ||
	    fb_android_join_path(linker_path, sizeof(linker_path),
							 native_library_dir, "liblldexec.so") != 0 ||
	    fb_android_join_path(temporary_dir, sizeof(temporary_dir),
							 toolchain_dir, "tmp") != 0)
	{
		fb_android_log("FreeBASIC Android self-host paths are too long");
		return;
	}

	if (!external_files_dir || !*external_files_dir ||
	    fb_android_join_path(apk_export_dir, sizeof(apk_export_dir),
							 external_files_dir, "Tiko/ExportedApks") != 0 ||
	    fb_android_mkdir_p(apk_export_dir) != 0)
	{
		if (fb_android_join_path(apk_export_dir, sizeof(apk_export_dir),
							 files_dir, "ExportedApks") != 0 ||
		    fb_android_mkdir_p(apk_export_dir) != 0)
		{
			fb_android_log("FreeBASIC Android could not create an APK export directory");
			return;
		}
	}

	if (fb_android_mkdir_p(temporary_dir) != 0)
	{
		fb_android_log("FreeBASIC Android could not create toolchain temp directory");
		return;
	}

	if (setenv("TIKO_ANDROID_TOOLCHAIN_DIR", toolchain_dir, 1) != 0 ||
	    setenv("TIKO_ANDROID_FBC_TARGET", FB_ANDROID_FBC_TARGET, 1) != 0 ||
	    setenv("TIKO_ANDROID_CLANG_TARGET", FB_ANDROID_CLANG_TARGET, 1) != 0 ||
	    setenv("TIKO_ANDROID_APK_BUILDER_DIR", apk_builder_dir, 1) != 0 ||
	    setenv("TIKO_ANDROID_EXPORT_DIR", apk_export_dir, 1) != 0 ||
	    setenv("TIKO_FBC", fbc_path, 1) != 0 ||
	    setenv("CLANG", clang_path, 1) != 0 ||
	    setenv("AS", clang_path, 1) != 0 ||
	    setenv("LD", linker_path, 1) != 0 ||
	    setenv("TMPDIR", temporary_dir, 1) != 0)
		fb_android_log("FreeBASIC Android could not publish self-host tool paths");
}

static int fb_android_extract_asset_file(AAssetManager *assets, const char *asset_name, const char *dst_name)
{
	AAsset *asset;
	FILE *out;
	char parent[1024];
	char *slash;
	char buffer[4096];
	int ok = 1;

	asset = AAssetManager_open(assets, asset_name, AASSET_MODE_STREAMING);
	if (!asset)
		return 0;

	if (strlen(dst_name) >= sizeof(parent))
	{
		AAsset_close(asset);
		return -1;
	}

	strcpy(parent, dst_name);
	slash = strrchr(parent, '/');
	if (slash)
	{
		*slash = '\0';
		if (fb_android_mkdir_p(parent) != 0)
		{
			AAsset_close(asset);
			return -1;
		}
	}

	out = fopen(dst_name, "wb");
	if (!out)
	{
		AAsset_close(asset);
		return -1;
	}

	for (;;)
	{
		int got = AAsset_read(asset, buffer, sizeof(buffer));
		if (got > 0)
		{
			if (fwrite(buffer, 1, (size_t)got, out) != (size_t)got)
			{
				ok = 0;
				break;
			}
			continue;
		}
		if (got < 0)
			ok = 0;
		break;
	}

	fclose(out);
	AAsset_close(asset);
	return ok ? 1 : -1;
}

static void fb_android_extract_asset_tree(AAssetManager *assets, const char *asset_dir, const char *dst_dir)
{
	AAssetDir *dir;
	const char *entry;

	dir = AAssetManager_openDir(assets, asset_dir);
	if (!dir)
		return;

	while ((entry = AAssetDir_getNextFileName(dir)) != NULL)
	{
		char child_asset[1024];
		char child_dst[1024];
		int extracted;

		if (fb_android_join_path(child_asset, sizeof(child_asset), asset_dir, entry) != 0)
			continue;
		if (fb_android_join_path(child_dst, sizeof(child_dst), dst_dir, entry) != 0)
			continue;

		extracted = fb_android_extract_asset_file(assets, child_asset, child_dst);
		if (extracted == 0)
		{
			if (fb_android_mkdir_p(child_dst) == 0)
				fb_android_extract_asset_tree(assets, child_asset, child_dst);
		}
	}

	AAssetDir_close(dir);
}

static void fb_android_extract_asset_manifest(AAssetManager *assets, const char *dst_dir)
{
	AAsset *manifest;
	char line[1024];
	size_t used = 0;
	char ch;

	manifest = AAssetManager_open(assets, "_freebasic_asset_manifest.txt", AASSET_MODE_STREAMING);
	if (!manifest)
	{
		fb_android_extract_asset_tree(assets, "", dst_dir);
		return;
	}

	while (AAsset_read(manifest, &ch, 1) == 1)
	{
		if (ch == '\r')
			continue;

		if (ch != '\n')
		{
			if (used + 1 < sizeof(line))
				line[used++] = ch;
			continue;
		}

		if (used > 0)
		{
			char dst_name[1024];
			line[used] = '\0';
			if (fb_android_join_path(dst_name, sizeof(dst_name), dst_dir, line) == 0)
				fb_android_extract_asset_file(assets, line, dst_name);
			used = 0;
		}
	}

	if (used > 0)
	{
		char dst_name[1024];
		line[used] = '\0';
		if (fb_android_join_path(dst_name, sizeof(dst_name), dst_dir, line) == 0)
			fb_android_extract_asset_file(assets, line, dst_name);
	}

	AAsset_close(manifest);
}

/*
 * Gingerbread can pass a NULL internalDataPath even though getFilesDir()
 * works. Query it on the activity thread, where activity->env is valid.
 * Publish a private copy before starting the BASIC thread. Neither JNI
 * local references nor a borrowed Java string may cross that boundary.
 */
static void fb_android_find_files_dir(FB_ANDROID_APP *app)
{
	ANativeActivity *activity = app->activity;
	JNIEnv *env = activity->env;
	const char *path = activity->internalDataPath;
	jclass cls;
	jmethodID method;
	jobject dir;
	jstring name;

	if (path && path[0] == '/' && strlen(path) < sizeof(app->files_dir))
	{
		strcpy(app->files_dir, path);
		return;
	}

	if (!env)
		return;
	/* The frame owns the two classes, File and String until PopLocalFrame. */
	if ((*env)->PushLocalFrame(env, 4) < 0)
	{
		(*env)->ExceptionClear(env);
		return;
	}
	cls = (*env)->GetObjectClass(env, activity->clazz);
	if (!cls)
		goto done;
	method = (*env)->GetMethodID(env, cls, "getFilesDir", "()Ljava/io/File;");
	if (!method)
		goto done;
	dir = (*env)->CallObjectMethod(env, activity->clazz, method);
	if ((*env)->ExceptionCheck(env) || !dir)
		goto done;
	cls = (*env)->GetObjectClass(env, dir);
	if (!cls)
		goto done;
	method = (*env)->GetMethodID(env, cls, "getAbsolutePath", "()Ljava/lang/String;");
	if (!method)
		goto done;
	name = (jstring)(*env)->CallObjectMethod(env, dir, method);
	if ((*env)->ExceptionCheck(env) || !name)
		goto done;
	path = (*env)->GetStringUTFChars(env, name, NULL);
	if (path)
	{
		if (path[0] == '/' && strlen(path) < sizeof(app->files_dir))
			strcpy(app->files_dir, path);
		(*env)->ReleaseStringUTFChars(env, name, path);
	}
done:
	if ((*env)->ExceptionCheck(env))
		(*env)->ExceptionClear(env);
	(*env)->PopLocalFrame(env, NULL);
	if (!app->files_dir[0])
		fb_android_log("FreeBASIC Android could not resolve the private files directory");
}

static void fb_android_prepare_files_dir(FB_ANDROID_APP *app)
{
	const char *files_dir;

	if (!app || !app->activity)
		return;

	files_dir = app->files_dir;
	if (!files_dir || !*files_dir)
		return;

	if (fb_android_mkdir_p(files_dir) != 0)
	{
		fb_android_log("FreeBASIC Android could not create internal files directory");
		return;
	}

	if (chdir(files_dir) != 0)
	{
		fb_android_log("FreeBASIC Android could not enter internal files directory");
		return;
	}

	if (app->activity->assetManager)
		fb_android_extract_asset_manifest(app->activity->assetManager, files_dir);
	fb_android_prepare_selfhost_environment(
		files_dir, app->activity->externalDataPath
	);

	/* NativeActivity runs under app_process, whose executable directory is
	 * /system/bin. Assets and user preferences belong to the app sandbox.
	 * Publish both paths before BASIC starts any application-owned threads. */
	if (fb_hAndroidSetAppFilesPath)
		fb_hAndroidSetAppFilesPath(files_dir);
	if (setenv("HOME", files_dir, 1) != 0)
		fb_android_log("FreeBASIC Android could not set the private HOME directory");

	/* Desktop programs often run alongside shaders and use ../res for
	 * shared textures. Select a single packaged subdirectory after extraction,
	 * leaving HOME and EXEPATH at the private application root. */
	const char *work = getenv("FB_ANDROID_ASSET_CWD");
	if (work && *work)
	{
		if (strchr(work, '/') || strchr(work, '\\') ||
		    !strcmp(work, ".") || !strcmp(work, "..") || chdir(work) != 0)
			fb_android_log("FreeBASIC Android could not enter the asset directory");
	}
}

static void fb_android_set_nonblock(int fd)
{
	int flags = fcntl(fd, F_GETFL, 0);
	if (flags >= 0)
		fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

static void fb_android_redirect_stdio(FB_ANDROID_APP *app)
{
	if (pipe(app->stdin_pipe) == 0)
	{
		fb_android_set_nonblock(app->stdin_pipe[1]);
		if (dup2(app->stdin_pipe[0], STDIN_FILENO) == 0)
		{
			close(app->stdin_pipe[0]);
			app->stdin_pipe[0] = -1;
			setvbuf(stdin, NULL, _IONBF, 0);
		}
		else
		{
			close(app->stdin_pipe[0]);
			close(app->stdin_pipe[1]);
			app->stdin_pipe[0] = -1;
			app->stdin_pipe[1] = -1;
		}
	}
	else
	{
		app->stdin_pipe[0] = -1;
		app->stdin_pipe[1] = -1;
	}

	if (pipe(app->stdout_pipe) != 0)
	{
		app->stdout_pipe[0] = -1;
		app->stdout_pipe[1] = -1;
		return;
	}

	fb_android_set_nonblock(app->stdout_pipe[0]);
	dup2(app->stdout_pipe[1], STDOUT_FILENO);
	dup2(app->stdout_pipe[1], STDERR_FILENO);
	setvbuf(stdout, NULL, _IONBF, 0);
	setvbuf(stderr, NULL, _IONBF, 0);
}

static void fb_android_flush_program_output(FB_ANDROID_APP *app);
static void fb_android_request_finish(FB_ANDROID_APP *app);

static void *fb_android_program_thread(void *arg)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)arg;
	char startup_path[PATH_MAX];
	char *argv[3] = { (char *)"freebasic-android", NULL, NULL };
	int argc = 1;
	int rc;
	char message[96];
	jmp_buf exit_jump;
	int (*entry_fn)(int, char **) = NULL;
	const char *requested_startup_path;

	(void)app;

	fb_android_log("FreeBASIC Android program starting");
	fb_android_prepare_files_dir(app);
	requested_startup_path = getenv("TIKO_ANDROID_STARTUP_PATH");
	if (requested_startup_path && *requested_startup_path)
	{
		if (requested_startup_path[0] == '/')
		{
			if (strlen(requested_startup_path) < sizeof(startup_path))
			{
				strcpy(startup_path, requested_startup_path);
				argv[1] = startup_path;
				argc = 2;
			}
		}
		else if (app->files_dir[0] &&
				 fb_android_join_path(startup_path, sizeof(startup_path),
								  app->files_dir,
								  requested_startup_path) == 0)
		{
			argv[1] = startup_path;
			argc = 2;
		}
		if (argc == 1)
			fb_android_log("FreeBASIC Android startup path is too long or invalid");
	}
	if (fb_AllocateMainFBThread)
		fb_AllocateMainFBThread();

	/*
		Android audio warmup

		Traditional BASIC sound commands are often used as tiny gameplay
		effects. If the first SOUND or BEEP has to create the Android audio
		stream, the program appears to freeze at exactly the moment the user
		presses a button or fires a shot.

		When sfxlib is linked, initialize it before entering the BASIC main
		program. This keeps audio device startup out of menu/gameplay input
		paths while preserving normal no-sfx builds through the weak symbol.
	*/
	if (fb_sfxEnsureInit)
	{
		fb_android_log("FreeBASIC Android sfx warmup starting");
		if (fb_sfxEnsureInit() == 0)
			fb_android_log("FreeBASIC Android sfx warmup complete");
		else
			fb_android_log("FreeBASIC Android sfx warmup failed");
	}

	fb_android_exit_jump = &exit_jump;
	fb_android_exit_status = 0;
	if (fb_android_program_main)
		entry_fn = fb_android_program_main;
	else if (FB_ANDROID_PROGRAM_MAIN)
		entry_fn = FB_ANDROID_PROGRAM_MAIN;

	if (setjmp(exit_jump) == 0)
		rc = entry_fn != NULL ? entry_fn(argc, argv) : -1;
	else
		rc = fb_android_exit_status;
	fb_android_exit_jump = NULL;

	fb_android_flush_program_output(app);
	snprintf(message, sizeof(message), "FREEBASIC_ANDROID_EXIT:%d", rc);
	fb_android_log(message);

	/*
		NativeActivity applications are hosted by Android instead of by a
		normal process main(). Returning from the BASIC entry point only ends
		this worker thread; without an explicit finish request the Activity
		stays in the foreground even though the program is done.

		After logging the exit code, ask Android to close the Activity and then
		terminate the process. This keeps FreeBASIC's normal one-shot program
		contract and avoids a later launcher restart reusing stale native
		runtime state from the same cached Android process.
	*/
	fb_android_request_finish(app);
	usleep(250000);
	_exit(rc);
}

void __wrap_exit(int status)
{
	if (fb_android_exit_jump)
	{
		fb_android_exit_status = status;
		longjmp(*fb_android_exit_jump, 1);
	}
	_exit(status);
}

static void fb_android_publish_lifecycle(int started, int resumed, int focused)
{
	if (fb_hAndroidGfxSetLifecycle)
		fb_hAndroidGfxSetLifecycle(started, resumed, focused);
	if (fb_hAndroidSfxSetLifecycle)
		fb_hAndroidSfxSetLifecycle(started, resumed);
}

static void fb_android_set_lifecycle(FB_ANDROID_APP *app, int started, int resumed, int focused)
{
	pthread_mutex_lock(&app->mutex);
	app->started = started;
	app->resumed = resumed;
	app->focused = focused;
	if (app->looper)
		ALooper_wake(app->looper);
	pthread_cond_broadcast(&app->cond);
	pthread_mutex_unlock(&app->mutex);

	fb_android_publish_lifecycle(started, resumed, focused);
}

static void fb_android_maybe_start_program(FB_ANDROID_APP *app)
{
	if (app->program_thread_started || !app->window || !app->stdio_ready)
		return;

	app->program_thread_started = 1;
	{
		pthread_attr_t attrs;
		if (pthread_attr_init(&attrs) != 0)
		{
			app->program_thread_started = 0;
			return;
		}

		pthread_attr_setstacksize(&attrs, 4 * 1024 * 1024);
		if (pthread_create(&app->program_thread, &attrs, fb_android_program_thread, app) == 0)
		{
			pthread_attr_destroy(&attrs);
			pthread_detach(app->program_thread);
		}
		else
		{
			pthread_attr_destroy(&attrs);
			app->program_thread_started = 0;
		}
	}
}

static int fb_android_handle_input(FB_ANDROID_APP *app)
{
	AInputEvent *event = NULL;

	while (app->input_queue)
	{
		int handled = 0;
		int type;

#if __ANDROID_API__ < 11
		/* Gingerbread logs an input channel failure on each empty read.
		 * The looper owns this queue. Avoid the final EAGAIN after each
		 * batch of keys or touches without changing dispatch ordering. */
		if (AInputQueue_hasEvents(app->input_queue) <= 0)
			break;
#endif
		if (AInputQueue_getEvent(app->input_queue, &event) < 0)
			break;

		if (AInputQueue_preDispatchEvent(app->input_queue, event))
			continue;

		type = AInputEvent_getType(event);
		if (type == AINPUT_EVENT_TYPE_MOTION)
		{
			int32_t source = AInputEvent_getSource(event);

			if ((source & AINPUT_SOURCE_JOYSTICK) == AINPUT_SOURCE_JOYSTICK)
			{
				if (fb_hAndroidGamepadMotion)
					fb_hAndroidGamepadMotion(event);
			}
			else
			{
				if (fb_hAndroidTouchEvent)
					fb_hAndroidTouchEvent(event);
				else if (fb_hAndroidTouch)
				{
					int action = AMotionEvent_getAction(event) & AMOTION_EVENT_ACTION_MASK;
					float x = AMotionEvent_getX(event, 0);
					float y = AMotionEvent_getY(event, 0);
					fb_hAndroidTouch(x, y, action);
				}
			}
			handled = 1;
		}
		else if (type == AINPUT_EVENT_TYPE_KEY)
		{
			int32_t source = AInputEvent_getSource(event);

			/*
			 * Android input sources include low class bits shared by keyboards,
			 * D-pads, and gamepads.  A nonzero intersection therefore labels an
			 * ordinary keyboard as a gamepad.  Compare each complete source mask
			 * so keyboard events reach the graphics key translator.
			 */
			if (((source & AINPUT_SOURCE_GAMEPAD) == AINPUT_SOURCE_GAMEPAD) ||
			    ((source & AINPUT_SOURCE_DPAD) == AINPUT_SOURCE_DPAD) ||
			    ((source & AINPUT_SOURCE_JOYSTICK) == AINPUT_SOURCE_JOYSTICK))
			{
				if (fb_hAndroidGamepadKey)
					fb_hAndroidGamepadKey(event);
			}
			else
			{
				int32_t keycode = AKeyEvent_getKeyCode(event);
				int action = AKeyEvent_getAction(event);
				/* The IME gets Back before this handler. Let the Activity
				 * handle the remaining Back events as system navigation. */
				if (keycode == AKEYCODE_BACK)
				{
					AInputQueue_finishEvent(app->input_queue, event, 0);
					continue;
				}
				if (fb_hAndroidKey)
					fb_hAndroidKey(keycode, action, 0);
			}
			handled = 1;
		}

		AInputQueue_finishEvent(app->input_queue, event, handled);
	}

	return 1;
}

static void fb_android_handle_stdout(FB_ANDROID_APP *app)
{
	char buffer[512];
	ssize_t got;

	if (!app || app->stdout_pipe[0] < 0)
		return;
	pthread_mutex_lock(&app->stdout_mutex);

	for (;;)
	{
		got = read(app->stdout_pipe[0], buffer, sizeof(buffer));
		if (got > 0)
		{
			char logbuf[560];
			size_t copy = (size_t)got < sizeof(logbuf) - 1 ? (size_t)got : sizeof(logbuf) - 1;
			memcpy(logbuf, buffer, copy);
			logbuf[copy] = '\0';
			fb_android_log(logbuf);
			if (fb_android_console_enabled() && fb_hAndroidConsoleWrite)
				fb_hAndroidConsoleWrite(buffer, (size_t)got);
			if (fb_android_console_enabled())
				fb_android_console_append_java(app, buffer, (size_t)got);
			continue;
		}

		if (got < 0 && (errno == EAGAIN || errno == EWOULDBLOCK))
			break;
		break;
	}
	pthread_mutex_unlock(&app->stdout_mutex);
}

static void fb_android_flush_program_output(FB_ANDROID_APP *app)
{
	if (!app)
		return;

	fflush(stdout);
	fflush(stderr);

	if (app->stdout_pipe[0] >= 0)
		fb_android_handle_stdout(app);
}

/* ------------------------------------------------------------------------- */
/* Run a FreeBASIC shared program inside the active NativeActivity             */
/* ------------------------------------------------------------------------- */

int fb_android_run_shared_program(const char *program_path, int show_console)
{
	struct stat program_info;
	char error_message[256];
	void *volatile library = NULL;
	volatile int result = -1;
	int previous_status = fb_android_exit_status;
	int jump_result;
	jmp_buf program_exit_jump;
	jmp_buf *previous_jump = fb_android_exit_jump;

	if (!program_path || !*program_path || strlen(program_path) >= PATH_MAX)
	{
		fb_android_log("FreeBASIC Android shared-program path is invalid");
		return -1;
	}

	if (stat(program_path, &program_info) != 0 || !S_ISREG(program_info.st_mode))
	{
		fb_android_log("FreeBASIC Android shared program is missing or not a regular file");
		return -1;
	}

	/* Android 14+ requires dynamically loaded code to be read-only. */
	if (chmod(program_path, S_IRUSR | S_IRGRP | S_IROTH) != 0)
	{
		fb_android_log("FreeBASIC Android could not mark the program read-only");
		return -1;
	}

	fflush(stdout);
	fflush(stderr);
	fb_android_log(show_console ? "Tiko Android F5 program will show a console" :
									 "Tiko Android F5 program is graphical");
	fb_android_set_console_mode(show_console);

	jump_result = setjmp(program_exit_jump);
	if (jump_result == 0)
	{
		fb_android_exit_jump = &program_exit_jump;
		library = dlopen(program_path, RTLD_NOW | RTLD_LOCAL);
		if (!library)
		{
			const char *load_error = dlerror();
			snprintf(error_message, sizeof(error_message),
					 "FreeBASIC Android dlopen failed: %s",
					 load_error ? load_error : "unknown error");
			fb_android_log(error_message);
		}
		else
		{
			result = 0;
			if (dlclose((void *)library) != 0)
			{
				fb_android_log("FreeBASIC Android could not unload the program library");
				result = -1;
			}
		}
	}
	else
	{
		result = fb_android_exit_status;
	}

	fb_android_exit_jump = previous_jump;
	fb_android_exit_status = previous_status;
	fflush(stdout);
	fflush(stderr);
	if (fb_android_active_app)
		fb_android_flush_program_output(fb_android_active_app);
	if (show_console)
		fb_android_console_finished_java(fb_android_active_app, (int)result);
	else
		/* F5's GUI profile must keep the console hidden after the program
		 * returns, even when the host APK was built with console defaults. */
		fb_android_set_console_mode(0);

	return (int)result;
}

JNIEXPORT void JNICALL
Java_org_freebasic_android_FreeBasicNativeActivity_nativeConsoleDismissed(
	JNIEnv *env, jclass activity_class)
{
	(void)env;
	(void)activity_class;
	fb_android_set_console_mode(0);
}

JNIEXPORT void JNICALL
Java_org_freebasic_android_FreeBasicNativeActivity_nativeConsoleInput(
	JNIEnv *env, jclass activity_class, jstring line)
{
	FB_ANDROID_APP *app = fb_android_active_app;
	const char *utf_text;
	jsize utf_length;
	char input[4098];
	size_t input_length;
	size_t written = 0;

	(void)activity_class;
	if (!app || !env || !line)
		return;

	utf_text = (*env)->GetStringUTFChars(env, line, NULL);
	if (!utf_text)
		return;
	utf_length = (*env)->GetStringUTFLength(env, line);
	if (utf_length < 0 || (size_t)utf_length > sizeof(input) - 2)
	{
		(*env)->ReleaseStringUTFChars(env, line, utf_text);
		return;
	}

	input_length = (size_t)utf_length;
	memcpy(input, utf_text, input_length);
	if (input_length == 0 || input[input_length - 1] != '\n')
		input[input_length++] = '\n';
	(*env)->ReleaseStringUTFChars(env, line, utf_text);

	pthread_mutex_lock(&app->mutex);
	if (!app->destroyed && app->stdin_pipe[1] >= 0)
	{
		while (written < input_length)
		{
			ssize_t count = write(app->stdin_pipe[1], input + written,
								  input_length - written);
			if (count > 0)
			{
				written += (size_t)count;
				continue;
			}
			if (count < 0 && errno == EINTR)
				continue;
			fb_android_log("FreeBASIC Android could not write console input");
			break;
		}
	}
	pthread_mutex_unlock(&app->mutex);
}

static void fb_android_request_finish(FB_ANDROID_APP *app)
{
	ANativeActivity *activity = NULL;

	if (!app)
		return;

	pthread_mutex_lock(&app->mutex);
	if (!app->destroyed && !app->finish_requested)
	{
		app->finish_requested = 1;
		activity = app->activity;
	}
	pthread_mutex_unlock(&app->mutex);

	if (activity)
	{
		fb_android_log("FreeBASIC Android activity finishing");
		ANativeActivity_finish(activity);
	}
}

static void fb_android_attach_input_locked(FB_ANDROID_APP *app)
{
	if (app->looper && app->input_queue)
		AInputQueue_attachLooper(app->input_queue, app->looper, FB_ANDROID_LOOPER_INPUT, NULL, app);
}

static void *fb_android_looper_thread(void *arg)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)arg;

	app->looper = ALooper_prepare(ALOOPER_PREPARE_ALLOW_NON_CALLBACKS);
	fb_android_redirect_stdio(app);

	if (app->stdout_pipe[0] >= 0)
		ALooper_addFd(app->looper, app->stdout_pipe[0], FB_ANDROID_LOOPER_STDOUT, ALOOPER_EVENT_INPUT, NULL, app);

	pthread_mutex_lock(&app->mutex);
	app->stdio_ready = 1;
	fb_android_attach_input_locked(app);
	while (!app->destroyed)
	{
		if (app->window)
			break;
		pthread_cond_wait(&app->cond, &app->mutex);
	}
	fb_android_maybe_start_program(app);
	pthread_mutex_unlock(&app->mutex);

	fb_android_render_console_if_enabled();

	while (!app->destroyed)
	{
		int events = 0;
		void *data = NULL;
		/* An unlocked drawing loop may end in SLEEP with no more input.
		 * Post its last dirty page within one nominal 60 Hz frame. Keep
		 * the existing 50 ms idle poll for console and suspended apps. */
		int timeout = 50;
		if (fb_hAndroidFlushPending && fb_hAndroidFlushPending())
			timeout = 16;
		int ident = ALooper_pollOnce(timeout, NULL, &events, &data);

		(void)events;
		(void)data;

		if (ident == FB_ANDROID_LOOPER_INPUT)
			fb_android_handle_input(app);
		else if (ident == FB_ANDROID_LOOPER_STDOUT)
			fb_android_handle_stdout(app);
	}

	return NULL;
}

static void fb_android_on_start(ANativeActivity *activity)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (app)
		fb_android_set_lifecycle(app, 1, app->resumed, app->focused);
}

static void fb_android_on_resume(ANativeActivity *activity)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (app)
		fb_android_set_lifecycle(app, app->started, 1, app->focused);
}

static void fb_android_on_pause(ANativeActivity *activity)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (app)
		fb_android_set_lifecycle(app, app->started, 0, app->focused);
}

static void fb_android_on_stop(ANativeActivity *activity)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (app)
		fb_android_set_lifecycle(app, 0, 0, app->focused);
}

static void fb_android_on_window_focus_changed(ANativeActivity *activity, int has_focus)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (app)
		fb_android_set_lifecycle(app, app->started, app->resumed, has_focus ? 1 : 0);
}

static void fb_android_on_destroy(ANativeActivity *activity)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (!app)
		return;
	if (fb_android_active_app == app)
		fb_android_active_app = NULL;

	pthread_mutex_lock(&app->mutex);
	app->destroyed = 1;
	app->started = 0;
	app->resumed = 0;
	app->focused = 0;
	pthread_cond_broadcast(&app->cond);
	if (app->looper)
		ALooper_wake(app->looper);
	pthread_mutex_unlock(&app->mutex);

	fb_android_publish_lifecycle(0, 0, 0);

	if (app->looper_thread_started)
		pthread_join(app->looper_thread, NULL);

	if (app->stdout_pipe[0] >= 0)
		close(app->stdout_pipe[0]);
	if (app->stdout_pipe[1] >= 0)
		close(app->stdout_pipe[1]);
	if (app->stdin_pipe[1] >= 0)
		close(app->stdin_pipe[1]);

	if (fb_hAndroidSetWindow)
		fb_hAndroidSetWindow(NULL);
	if (fb_hAndroidSetActivity)
		fb_hAndroidSetActivity(NULL);
	if (fb_hNotifyAndroidSetActivity)
		fb_hNotifyAndroidSetActivity(NULL);
	pthread_cond_destroy(&app->cond);
	pthread_mutex_destroy(&app->stdout_mutex);
	pthread_mutex_destroy(&app->mutex);
	free(app);
	activity->instance = NULL;
}

static void fb_android_on_native_window_created(ANativeActivity *activity, ANativeWindow *window)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	pthread_mutex_lock(&app->mutex);
	app->window = window;
	pthread_cond_broadcast(&app->cond);
	pthread_mutex_unlock(&app->mutex);

	if (fb_hAndroidSetWindow)
		fb_hAndroidSetWindow(window);

	pthread_mutex_lock(&app->mutex);
	fb_android_maybe_start_program(app);
	pthread_cond_broadcast(&app->cond);
	pthread_mutex_unlock(&app->mutex);

	fb_android_render_console_if_enabled();
	if (fb_hAndroidUpdate)
		fb_hAndroidUpdate();
}

static void fb_android_on_native_window_resized(ANativeActivity *activity, ANativeWindow *window)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	if (!app)
		return;

	pthread_mutex_lock(&app->mutex);
	app->window = window;
	pthread_mutex_unlock(&app->mutex);

	if (fb_hAndroidSetWindow)
		fb_hAndroidSetWindow(window);
	fb_android_render_console_if_enabled();
	if (fb_hAndroidUpdate)
		fb_hAndroidUpdate();
}

static void fb_android_on_native_window_redraw_needed(ANativeActivity *activity, ANativeWindow *window)
{
	(void)activity;
	(void)window;

	fb_android_render_console_if_enabled();
	if (fb_hAndroidRedraw)
		fb_hAndroidRedraw();
	else if (fb_hAndroidUpdate)
		fb_hAndroidUpdate();
}

static void fb_android_on_native_window_destroyed(ANativeActivity *activity, ANativeWindow *window)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	(void)window;

	pthread_mutex_lock(&app->mutex);
	app->window = NULL;
	pthread_mutex_unlock(&app->mutex);

	if (fb_hAndroidSetWindow)
		fb_hAndroidSetWindow(NULL);
}

static void fb_android_on_input_queue_created(ANativeActivity *activity, AInputQueue *queue)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	pthread_mutex_lock(&app->mutex);
	app->input_queue = queue;
	fb_android_attach_input_locked(app);
	pthread_mutex_unlock(&app->mutex);
}

static void fb_android_on_input_queue_destroyed(ANativeActivity *activity, AInputQueue *queue)
{
	FB_ANDROID_APP *app = (FB_ANDROID_APP *)activity->instance;

	pthread_mutex_lock(&app->mutex);
	if (app->input_queue == queue)
	{
		if (app->looper)
			AInputQueue_detachLooper(queue);
		app->input_queue = NULL;
	}
	pthread_mutex_unlock(&app->mutex);
}

void ANativeActivity_onCreate(ANativeActivity *activity, void *saved_state, size_t saved_state_size)
{
	FB_ANDROID_APP *app;

	(void)saved_state;
	(void)saved_state_size;

	app = (FB_ANDROID_APP *)calloc(1, sizeof(*app));
	if (!app)
		return;

	app->activity = activity;
	fb_android_find_files_dir(app);
	app->started = 0;
	app->resumed = 0;
	app->focused = 0;
	app->stdout_pipe[0] = -1;
	app->stdout_pipe[1] = -1;
	app->stdin_pipe[0] = -1;
	app->stdin_pipe[1] = -1;
	pthread_mutex_init(&app->mutex, NULL);
	pthread_mutex_init(&app->stdout_mutex, NULL);
	pthread_cond_init(&app->cond, NULL);

	activity->instance = app;
	fb_android_active_app = app;
	activity->callbacks->onStart = fb_android_on_start;
	activity->callbacks->onResume = fb_android_on_resume;
	activity->callbacks->onPause = fb_android_on_pause;
	activity->callbacks->onStop = fb_android_on_stop;
	activity->callbacks->onDestroy = fb_android_on_destroy;
	activity->callbacks->onWindowFocusChanged = fb_android_on_window_focus_changed;
	activity->callbacks->onNativeWindowCreated = fb_android_on_native_window_created;
	activity->callbacks->onNativeWindowResized = fb_android_on_native_window_resized;
	activity->callbacks->onNativeWindowRedrawNeeded = fb_android_on_native_window_redraw_needed;
	activity->callbacks->onNativeWindowDestroyed = fb_android_on_native_window_destroyed;
	activity->callbacks->onInputQueueCreated = fb_android_on_input_queue_created;
	activity->callbacks->onInputQueueDestroyed = fb_android_on_input_queue_destroyed;

	if (fb_hAndroidSetKeyboardEnabled)
		fb_hAndroidSetKeyboardEnabled(FB_ANDROID_KEYBOARD_ENABLED);
	if (fb_hAndroidSetActivity)
		fb_hAndroidSetActivity(activity);
	if (fb_hNotifyAndroidSetActivity)
		fb_hNotifyAndroidSetActivity(activity);
	fb_android_apply_app_mode();
	fb_android_publish_lifecycle(0, 0, 0);
	if (pthread_create(&app->looper_thread, NULL, fb_android_looper_thread, app) == 0)
		app->looper_thread_started = 1;
	else
		fb_android_log("FreeBASIC Android looper thread failed to start");
	fb_android_log("FreeBASIC Android activity created");
}
/* end of fb_android_app.c */
