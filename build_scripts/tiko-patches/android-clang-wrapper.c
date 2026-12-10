/*
    Project: Tiko Android self-host toolchain
    -----------------------------------------

    File: android-clang-wrapper.c

    Purpose:

        Run the APK-bundled Clang with the private Android sysroot and linker
        paths used by an on-device FreeBASIC compiler.

    Responsibilities:

        * locate the adjacent Clang and LLD executables in the APK library dir
        * pass the app-private resource directory and sysroot to Clang
        * provide a writable temporary directory for compiler intermediates

    This file intentionally does NOT contain:

        * FreeBASIC command-line parsing or project configuration
        * program execution or Android UI code
*/

#define _GNU_SOURCE

#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(__aarch64__)
#define TIKO_ANDROID_DEFAULT_CLANG_TARGET "aarch64-linux-android24"
#elif defined(__arm__)
#define TIKO_ANDROID_DEFAULT_CLANG_TARGET "armv7a-linux-androideabi24"
#elif defined(__x86_64__)
#define TIKO_ANDROID_DEFAULT_CLANG_TARGET "x86_64-linux-android24"
#else
#error "Tiko's Android Clang wrapper does not support this ABI"
#endif

/* dladdr uses this address to locate the adjacent APK-bundled tools. */
static const char wrapper_marker;

static int join_path(char *destination, size_t capacity,
                     const char *directory, const char *filename)
{
    int written;

    if (destination == NULL || capacity == 0 ||
        directory == NULL || filename == NULL)
        return -1;

    written = snprintf(destination, capacity, "%s/%s", directory, filename);
    if (written < 0 || (size_t)written >= capacity)
        return -1;

    return 0;
}

static int set_private_temporary_directory(const char *toolchain_directory)
{
    char temporary_directory[PATH_MAX];

    if (join_path(temporary_directory, sizeof(temporary_directory),
                  toolchain_directory, "tmp") != 0)
        return -1;

    if (mkdir(temporary_directory, 0700) != 0 && errno != EEXIST)
    {
        perror("Android Clang wrapper could not create TMPDIR");
        return -1;
    }

    if (setenv("TMPDIR", temporary_directory, 1) != 0)
    {
        perror("Android Clang wrapper could not set TMPDIR");
        return -1;
    }

    return 0;
}

int main(int argc, char **argv)
{
    Dl_info self_info;
    char tool_directory[PATH_MAX];
    char clang_path[PATH_MAX];
    char linker_path[PATH_MAX];
    char resource_path[PATH_MAX];
    char sysroot_path[PATH_MAX];
    char sysroot_argument[PATH_MAX + sizeof("--sysroot=")];
    char resource_argument[PATH_MAX + sizeof("-resource-dir=")];
    char linker_argument[PATH_MAX + sizeof("--ld-path=")];
    char target_argument[PATH_MAX + sizeof("--target=")];
    const char *toolchain_directory;
    const char *target_environment;
    const char *separator;
    size_t directory_length;
    char **clang_arguments;
    size_t argument_count;
    size_t argument_output_index;
    size_t index;
    int written;
    int target_environment_set;

    if (argc < 1 || argv == NULL || argv[0] == NULL)
    {
        fprintf(stderr, "Android Clang wrapper received invalid arguments\n");
        return 2;
    }

    toolchain_directory = getenv("TIKO_ANDROID_TOOLCHAIN_DIR");
    if (toolchain_directory == NULL || *toolchain_directory == '\0')
    {
        fprintf(stderr, "TIKO_ANDROID_TOOLCHAIN_DIR is not set\n");
        return 2;
    }

    memset(&self_info, 0, sizeof(self_info));
    if (dladdr((const void *)&wrapper_marker, &self_info) == 0 ||
        self_info.dli_fname == NULL)
    {
        fprintf(stderr, "Android Clang wrapper could not locate itself\n");
        return 2;
    }

    separator = strrchr(self_info.dli_fname, '/');
    if (separator == NULL)
    {
        fprintf(stderr, "Android Clang wrapper path has no directory\n");
        return 2;
    }

    directory_length = (size_t)(separator - self_info.dli_fname);
    if (directory_length == 0 || directory_length >= sizeof(tool_directory))
    {
        fprintf(stderr, "Android Clang wrapper path is invalid\n");
        return 2;
    }

    memcpy(tool_directory, self_info.dli_fname, directory_length);
    tool_directory[directory_length] = '\0';

    if (join_path(clang_path, sizeof(clang_path), tool_directory,
                  "libclangexec.so") != 0 ||
        join_path(linker_path, sizeof(linker_path), tool_directory,
                  "liblldexec.so") != 0 ||
        join_path(resource_path, sizeof(resource_path), toolchain_directory,
                  "clang/21") != 0 ||
        join_path(sysroot_path, sizeof(sysroot_path), toolchain_directory,
                  "sysroot") != 0)
    {
        fprintf(stderr, "Android Clang wrapper path is too long\n");
        return 2;
    }

    written = snprintf(sysroot_argument, sizeof(sysroot_argument),
                       "--sysroot=%s", sysroot_path);
    if (written < 0 || (size_t)written >= sizeof(sysroot_argument))
    {
        fprintf(stderr, "Android Clang wrapper sysroot option is too long\n");
        return 2;
    }

    written = snprintf(resource_argument, sizeof(resource_argument),
                       "-resource-dir=%s", resource_path);
    if (written < 0 || (size_t)written >= sizeof(resource_argument))
    {
        fprintf(stderr, "Android Clang wrapper resource option is too long\n");
        return 2;
    }

    written = snprintf(linker_argument, sizeof(linker_argument),
                       "--ld-path=%s", linker_path);
    if (written < 0 || (size_t)written >= sizeof(linker_argument))
    {
        fprintf(stderr, "Android Clang wrapper linker option is too long\n");
        return 2;
    }

    target_environment = getenv("TIKO_ANDROID_CLANG_TARGET");
    target_environment_set =
        target_environment != NULL && *target_environment != '\0';
    if (!target_environment_set)
        target_environment = TIKO_ANDROID_DEFAULT_CLANG_TARGET;
    if (strncmp(target_environment, "--target=", 9) == 0)
        written = snprintf(target_argument, sizeof(target_argument), "%s",
                           target_environment);
    else
        written = snprintf(target_argument, sizeof(target_argument),
                           "--target=%s", target_environment);
    if (written < 0 || (size_t)written >= sizeof(target_argument))
    {
        fprintf(stderr, "Android Clang wrapper target option is too long\n");
        return 2;
    }

    if (set_private_temporary_directory(toolchain_directory) != 0)
        return 2;

    if ((size_t)argc > (SIZE_MAX / sizeof(*clang_arguments)) - 5)
    {
        fprintf(stderr, "Android Clang wrapper argument count is too large\n");
        return 2;
    }

    argument_count = (size_t)argc + 5;
    clang_arguments = calloc(argument_count, sizeof(*clang_arguments));
    if (clang_arguments == NULL)
    {
        fprintf(stderr, "Android Clang wrapper could not allocate arguments\n");
        return 2;
    }

    clang_arguments[0] = clang_path;
    clang_arguments[1] = target_argument;
    clang_arguments[2] = sysroot_argument;
    clang_arguments[3] = resource_argument;
    clang_arguments[4] = linker_argument;
    argument_output_index = 5;
    for (index = 1; index < (size_t)argc; ++index)
    {
        if (target_environment_set &&
            (strcmp(argv[index], "--target") == 0 ||
             strcmp(argv[index], "-target") == 0))
        {
            if (index + 1 < (size_t)argc)
                ++index;
            continue;
        }
        if (target_environment_set &&
            (strncmp(argv[index], "--target=", 9) == 0 ||
             strncmp(argv[index], "-target=", 8) == 0))
            continue;

        clang_arguments[argument_output_index++] = argv[index];
    }
    clang_arguments[argument_output_index] = NULL;

    execv(clang_path, clang_arguments);
    fprintf(stderr, "Android Clang wrapper could not execute %s: ", clang_path);
    perror(NULL);
    free(clang_arguments);
    return 127;
}

/* end of android-clang-wrapper.c */
