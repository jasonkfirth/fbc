/*
    Project: FreeBASIC OMA packages for macOS
    File: macos-oma-launcher.c
    Purpose: Launch an OMA game from its Finder application bundle.
    Responsibilities: Copy default game files to Application Support on the
        first launch, select that working directory, and run the game.
    This file intentionally does NOT contain: game logic or signing policy.
*/

#include <CoreFoundation/CoreFoundation.h>
#include <copyfile.h>
#include <errno.h>
#include <limits.h>
#include <removefile.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int path_join(char *path, size_t capacity, const char *base,
    const char *name)
{
    int length = snprintf(path, capacity, "%s/%s", base, name);

    return (length >= 0) && ((size_t)length < capacity);
}

static int ensure_directory(const char *path)
{
    struct stat info;

    if (mkdir(path, 0700) == 0)
        return 1;
    return (errno == EEXIST) && (stat(path, &info) == 0) &&
        S_ISDIR(info.st_mode);
}

static int prepare_game_data(const char *defaults, const char *support,
    const char *destination)
{
    char temporary[PATH_MAX];
    char initial_data[PATH_MAX];
    struct stat info;
    int result = 0;

    if (stat(destination, &info) == 0)
        return S_ISDIR(info.st_mode);
    if ((errno != ENOENT) || !path_join(temporary, sizeof(temporary),
        support, ".oma-game-XXXXXX") || (mkdtemp(temporary) == NULL))
        return 0;

    /* Only publish a complete first-run copy. A second launch can reuse the
       data installed by the first without replacing a player's saves. */
    if (path_join(initial_data, sizeof(initial_data), temporary, "data") &&
        (copyfile(defaults, initial_data, NULL,
            COPYFILE_DATA | COPYFILE_RECURSIVE) == 0)) {
        result = renamex_np(initial_data, destination, RENAME_EXCL) == 0;
        if (!result && (errno == EEXIST))
            result = (stat(destination, &info) == 0) && S_ISDIR(info.st_mode);
    }
    (void)removefile(temporary, NULL, REMOVEFILE_RECURSIVE);
    return result;
}

static int launch_error(const char *message)
{
    CFStringRef detail = CFStringCreateWithCString(NULL, message,
        kCFStringEncodingUTF8);

    fprintf(stderr, "%s\n", message);
    if (detail != NULL) {
        (void)CFUserNotificationDisplayAlert(0, kCFUserNotificationStopAlertLevel,
            NULL, NULL, NULL, CFSTR("Could not start the game"), detail,
            CFSTR("OK"), NULL, NULL, NULL);
        CFRelease(detail);
    }
    return 1;
}

int main(int argc, char **argv)
{
    CFBundleRef bundle = CFBundleGetMainBundle();
    CFStringRef identifier;
    CFURLRef url;
    const char *home = getenv("HOME");
    char name[128];
    char resources[PATH_MAX];
    char support[PATH_MAX];
    char library[PATH_MAX];
    char data[PATH_MAX];
    char defaults[PATH_MAX];
    char executable[PATH_MAX];
    char moltenvk[PATH_MAX];
    int valid;

    if ((argc < 1) || (bundle == NULL) || (home == NULL) || (home[0] != '/'))
        return launch_error("The game must run from its application bundle.");
    identifier = CFBundleGetIdentifier(bundle);
    if ((identifier == NULL) || !CFStringGetCString(identifier, name,
        sizeof(name), kCFStringEncodingUTF8) || (strchr(name, '/') != NULL))
        return launch_error("The game bundle identifier is missing.");
    url = CFBundleCopyResourcesDirectoryURL(bundle);
    if (url == NULL)
        return launch_error("The game resources are missing.");
    valid = CFURLGetFileSystemRepresentation(url, 1,
        (UInt8 *)resources, sizeof(resources));
    CFRelease(url);
    if (!valid || !path_join(library, sizeof(library), home, "Library") ||
        !path_join(support, sizeof(support), library, "Application Support") ||
        !path_join(data, sizeof(data), support, name) ||
        !path_join(defaults, sizeof(defaults), resources, "GameData") ||
        !path_join(executable, sizeof(executable), resources, "../MacOS/game"))
        return launch_error("A game path is too long.");
    if (!ensure_directory(library) || !ensure_directory(support))
        return launch_error("Could not open your Application Support folder.");

    if (CFBundleGetValueForInfoDictionaryKey(bundle,
        CFSTR("OMABundledMoltenVK")) == kCFBooleanTrue) {
        /* gfxlib3 loads Vulkan at runtime. Resolve MoltenVK next to the
           signed game even if Finder runs the app from a translocated path. */
        if (!path_join(moltenvk, sizeof(moltenvk), resources,
            "../Frameworks/libMoltenVK.dylib") ||
            (access(moltenvk, R_OK) != 0) ||
            (setenv("FBGFX_VULKAN_LIBRARY", moltenvk, 1) != 0) ||
            (setenv("FBGFX", "vulkan", 1) != 0))
            return launch_error("Could not configure the bundled graphics driver.");
    }

    /* Keep the signed bundle read-only. The games expect to read and write
       relative paths for both their original resources and player data. */
    if (!prepare_game_data(defaults, support, data))
        return launch_error("Could not prepare the game data in Application Support.");
    if (chdir(data) != 0)
        return launch_error("Could not open the game data folder.");

    argv[0] = executable;
    execv(executable, argv);
    return launch_error("The native game executable could not be started.");
}

/* end of macos-oma-launcher.c */
