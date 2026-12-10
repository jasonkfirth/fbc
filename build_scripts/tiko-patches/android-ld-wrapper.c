/*
    Project: Tiko Android self-host toolchain
    -----------------------------------------

    File: android-ld-wrapper.c

    Purpose:

        Launch the APK-bundled LLD binary with the driver name expected for
        normal Android ELF linking.

    Responsibilities:

        * locate the adjacent LLD executable in the installed APK library dir
        * forward the original linker arguments with argv[0] set to ld.lld

    This file intentionally does NOT contain:

        * compiler selection or FreeBASIC argument handling
        * Android app lifecycle or UI code
*/

#define _GNU_SOURCE

#include <dlfcn.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* dladdr uses this address to find the directory containing the wrapper. */
static const char wrapper_marker;

static const char *system_library_directory_for_target(const char *target)
{
    if (target != NULL && strncmp(target, "--target=", 9) == 0)
        target += 9;

#if defined(__aarch64__)
    if (target == NULL || *target == '\0' ||
        strncmp(target, "aarch64-linux-android", 21) == 0)
        return "-L/system/lib64";
#elif defined(__arm__)
    if (target == NULL || *target == '\0' ||
        strncmp(target, "armv7a-linux-androideabi", 24) == 0 ||
        strncmp(target, "arm-linux-androideabi", 21) == 0)
        return "-L/system/lib";
#elif defined(__x86_64__)
    if (target == NULL || *target == '\0' ||
        strncmp(target, "x86_64-linux-android", 20) == 0)
        return "-L/system/lib64";
#else
#error "Tiko's Android LLD wrapper does not support this ABI"
#endif

    /* Cross-ABI links must use the target libraries in the NDK sysroot. */
    return NULL;
}

int main(int argc, char **argv)
{
    Dl_info self_info;
    char lld_path[PATH_MAX];
    const char *separator;
    size_t directory_length;
    char **lld_arguments;
    const char *system_library_directory;
    size_t argument_count;
    size_t argument_output_index;
    int index;

    if (argc < 1 || argv == NULL || argv[0] == NULL)
    {
        fprintf(stderr, "Android LLD wrapper received invalid arguments\n");
        return 2;
    }

    memset(&self_info, 0, sizeof(self_info));
    if (dladdr((const void *)&wrapper_marker, &self_info) == 0 ||
        self_info.dli_fname == NULL)
    {
        fprintf(stderr, "Android LLD wrapper could not locate itself\n");
        return 2;
    }

    separator = strrchr(self_info.dli_fname, '/');
    if (separator == NULL)
    {
        fprintf(stderr, "Android LLD wrapper path has no directory\n");
        return 2;
    }

    directory_length = (size_t)(separator - self_info.dli_fname);
    if (directory_length > sizeof(lld_path) - sizeof("/liblldraw.so"))
    {
        fprintf(stderr, "Android LLD wrapper path is too long\n");
        return 2;
    }

    memcpy(lld_path, self_info.dli_fname, directory_length);
    memcpy(lld_path + directory_length, "/liblldraw.so",
           sizeof("/liblldraw.so"));

    if ((size_t)argc > (SIZE_MAX / sizeof(*lld_arguments)) - 2)
    {
        fprintf(stderr, "Android LLD wrapper argument count is too large\n");
        return 2;
    }

    argument_count = (size_t)argc + 2;
    lld_arguments = calloc(argument_count, sizeof(*lld_arguments));
    if (lld_arguments == NULL)
    {
        fprintf(stderr, "Android LLD wrapper could not allocate arguments\n");
        return 2;
    }

    lld_arguments[0] = (char *)"ld.lld";
    system_library_directory = system_library_directory_for_target(
        getenv("TIKO_ANDROID_CLANG_TARGET")
    );
    argument_output_index = 1;
    if (system_library_directory != NULL)
        lld_arguments[argument_output_index++] =
            (char *)system_library_directory;
    for (index = 1; index < argc; ++index)
        lld_arguments[argument_output_index++] = argv[index];
    lld_arguments[argument_output_index] = NULL;

    execv(lld_path, lld_arguments);
    fprintf(stderr, "Android LLD wrapper could not execute %s: ", lld_path);
    perror(NULL);
    free(lld_arguments);
    return 127;
}

/* end of android-ld-wrapper.c */
