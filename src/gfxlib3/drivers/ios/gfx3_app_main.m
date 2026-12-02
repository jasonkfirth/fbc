/*
 * Project: FreeBASIC gfxlib3
 * File: ios/gfx3_app_main.m
 * Purpose: Start a FreeBASIC program inside a UIKit application's scene.
 * Responsibilities: Keep UIKit on the process main thread, open resources
 * beside the executable, and run the BASIC entry point on a worker.
 * Compiler argument generation and rasterization belong to other modules.
 */

#import <UIKit/UIKit.h>
#include <pthread.h>
#include <stdlib.h>
#include <unistd.h>

#include "gfx3_ios.h"

extern int fb_ios_basic_main(int argc, char **argv);
extern void fb_hIosSetAppFilesPath(const char *path);

/* The process argument storage remains live for the whole UIKit session. */
static int basic_argc;
static char **basic_argv;
static BOOL basic_started;

static void *run_basic_program(void *unused)
{
    (void)unused;
    @autoreleasepool {
        exit(fb_ios_basic_main(basic_argc, basic_argv));
    }
}

static void start_basic_program(void)
{
    pthread_attr_t attributes;
    pthread_t thread;
    int status = pthread_attr_init(&attributes);
    if (status == 0) {
        /* BASIC programs may place drawing buffers and game state on their
           stack. A default dispatch worker has a much smaller stack. */
        const size_t basic_stack_bytes = 16u * 1024u * 1024u;
        status = pthread_attr_setstacksize(&attributes, basic_stack_bytes);
        if (status == 0)
            status = pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
        if (status == 0)
            status = pthread_create(&thread, &attributes, run_basic_program, NULL);
        pthread_attr_destroy(&attributes);
    }
    if (status != 0) {
        NSLog(@"Could not start the FreeBASIC program: %d", status);
        exit(1);
    }
}

@interface FBGfxIosSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation FBGfxIosSceneDelegate

- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session
       options:(UISceneConnectionOptions *)options
{
    (void)session;
    (void)options;
    if (![scene isKindOfClass:[UIWindowScene class]] || basic_started)
        return;
    basic_started = YES;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [[UIViewController alloc] init];
    self.window.rootViewController.view.backgroundColor = UIColor.blackColor;
    [self.window makeKeyAndVisible];
    fb_gfx3_ios_register_window((__bridge void *)self.window);

    /* A BASIC game loop can block for input, so it cannot own UIKit's
       application thread. The graphics driver hands view work back to UIKit. */
    start_basic_program();
}

- (void)sceneDidBecomeActive:(UIScene *)scene
{
    (void)scene;
    fb_gfx3_ios_set_focus(1);
}

- (void)sceneWillResignActive:(UIScene *)scene
{
    (void)scene;
    fb_gfx3_ios_set_focus(0);
}

@end

@interface FBGfxIosAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation FBGfxIosAppDelegate
@end

static BOOL prepare_app_files(NSBundle *bundle)
{
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *documents = [files URLsForDirectory:NSDocumentDirectory
        inDomains:NSUserDomainMask].firstObject;
    NSError *error = nil;
    if (documents == nil || ![files createDirectoryAtURL:documents
        withIntermediateDirectories:YES attributes:nil error:&error]) {
        NSLog(@"Could not create the FreeBASIC files directory: %@", error);
        return NO;
    }
    NSURL *resources = [bundle.bundleURL URLByAppendingPathComponent:@"FBResources"
        isDirectory:YES];
    if ([files fileExistsAtPath:resources.path]) {
        NSArray<NSURL *> *entries = [files contentsOfDirectoryAtURL:resources
            includingPropertiesForKeys:nil options:0 error:&error];
        if (entries == nil) {
            NSLog(@"Could not read the bundled FreeBASIC resources: %@", error);
            return NO;
        }
        /* Use the same writable EXEPATH convention as the Android launcher.
           Only seed missing resources, leaving users' saves and config intact. */
        for (NSURL *source in entries) {
            NSURL *destination = [documents
                URLByAppendingPathComponent:source.lastPathComponent];
            if (![files fileExistsAtPath:destination.path] &&
                ![files copyItemAtURL:source toURL:destination error:&error]) {
                NSLog(@"Could not stage the FreeBASIC resource %@: %@", source, error);
                return NO;
            }
        }
    }
    if (chdir(documents.fileSystemRepresentation) != 0)
        return NO;
    fb_hIosSetAppFilesPath(documents.fileSystemRepresentation);
    return YES;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        if (!prepare_app_files(bundle))
            return 1;
        NSString *loader = [bundle.privateFrameworksPath
            stringByAppendingPathComponent:@"MoltenVK.framework/MoltenVK"];
        if (loader != nil && access(loader.fileSystemRepresentation, R_OK) == 0)
            setenv("FBGFX_VULKAN_LIBRARY", loader.fileSystemRepresentation, 0);
        basic_argc = argc;
        basic_argv = argv;
        return UIApplicationMain(argc, argv, nil,
            NSStringFromClass([FBGfxIosAppDelegate class]));
    }
}

/* end of ios/gfx3_app_main.m */
