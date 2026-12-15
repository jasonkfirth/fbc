/*
	Project: FreeBASIC Android graphics input
	-----------------------------------------

	File: gfx_android_joystick_devices.inc

	Purpose:

		Enumerate the connected Android gamepad and joystick devices through
		InputDevice so the Gfxlib2 and Gfxlib3 event snapshots can retire
		disconnected devices and accept reconnects.

	Responsibilities:

		- query InputDevice.getDeviceIds() and getSources()
		- attach and detach the calling thread from the Android Java VM as needed
		- treat Java API failures as an unknown snapshot, not as device removal

	This file intentionally does not contain:

		- controller axis or button decoding
		- platform event dispatch
		- caller-specific rescan timing or snapshot storage
*/

static int fb_android_list_gamepad_devices(JavaVM *vm, int *device_ids,
	int capacity, int *device_count)
{
	JNIEnv *env = NULL;
	jclass input_device_class = NULL;
	jmethodID get_device_ids = NULL;
	jmethodID get_device = NULL;
	jmethodID get_sources = NULL;
	jintArray device_id_array = NULL;
	jint get_env_result;
	jint gamepad_source = 0x00000401;
	jint joystick_source = 0x01000010;
	jint dpad_source = 0x00000201;
	jsize input_device_count;
	int attached = FALSE;
	int found = 0;
	int result = FALSE;
	jsize i;

	if (device_count != NULL)
		*device_count = 0;
	if ((vm == NULL) || (device_ids == NULL) || (capacity <= 0) ||
	    (device_count == NULL))
		return FALSE;

	get_env_result = (*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6);
	if (get_env_result == JNI_EDETACHED) {
		if ((*vm)->AttachCurrentThread(vm, &env, NULL) != JNI_OK)
			return FALSE;
		attached = TRUE;
	} else if (get_env_result != JNI_OK) {
		return FALSE;
	}

	input_device_class = (*env)->FindClass(env, "android/view/InputDevice");
	if ((input_device_class == NULL) || (*env)->ExceptionCheck(env)) {
		if ((*env)->ExceptionCheck(env))
			(*env)->ExceptionClear(env);
		goto cleanup;
	}
	get_device_ids = (*env)->GetStaticMethodID(env, input_device_class,
		"getDeviceIds", "()[I");
	get_device = (*env)->GetStaticMethodID(env, input_device_class,
		"getDevice", "(I)Landroid/view/InputDevice;");
	get_sources = (*env)->GetMethodID(env, input_device_class,
		"getSources", "()I");
	if ((get_device_ids == NULL) || (get_device == NULL) ||
	    (get_sources == NULL) || (*env)->ExceptionCheck(env)) {
		if ((*env)->ExceptionCheck(env))
			(*env)->ExceptionClear(env);
		goto cleanup;
	}

	device_id_array = (jintArray)(*env)->CallStaticObjectMethod(env,
		input_device_class, get_device_ids);
	if ((device_id_array == NULL) || (*env)->ExceptionCheck(env)) {
		if ((*env)->ExceptionCheck(env))
			(*env)->ExceptionClear(env);
		goto cleanup;
	}
	input_device_count = (*env)->GetArrayLength(env, device_id_array);
	if ((*env)->ExceptionCheck(env)) {
		(*env)->ExceptionClear(env);
		goto cleanup;
	}

	for (i = 0; i < input_device_count; ++i) {
		jint device_id;
		jint sources;
		jobject device;
		int is_gamepad;

		(*env)->GetIntArrayRegion(env, device_id_array, i, 1, &device_id);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			goto cleanup;
		}
		device = (*env)->CallStaticObjectMethod(env, input_device_class,
			get_device, device_id);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			goto cleanup;
		}
		if (device == NULL)
			continue;
		sources = (*env)->CallIntMethod(env, device, get_sources);
		(*env)->DeleteLocalRef(env, device);
		if ((*env)->ExceptionCheck(env)) {
			(*env)->ExceptionClear(env);
			goto cleanup;
		}

		/* Android InputDevice source masks; SOURCE_GAMEPAD may include DPAD. */
		is_gamepad = (((sources & gamepad_source) == gamepad_source) ||
			((sources & joystick_source) == joystick_source) ||
			((sources & dpad_source) == dpad_source));
		if (!is_gamepad)
			continue;
		if (found >= capacity)
			goto cleanup;
		device_ids[found++] = (int)device_id;
	}

	*device_count = found;
	result = TRUE;

cleanup:
	if (device_id_array != NULL)
		(*env)->DeleteLocalRef(env, device_id_array);
	if (input_device_class != NULL)
		(*env)->DeleteLocalRef(env, input_device_class);
	if (attached)
		(*vm)->DetachCurrentThread(vm);
	return result;
}

/* end of gfx_android_joystick_devices.inc */
