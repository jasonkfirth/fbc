/*
    Project: FreeBASIC iOS Simulator qualification
    File: simulator-probe.m
    Purpose: Call FreeBASIC-generated code from a running UIKit app.
    Responsibilities: Own the UIKit scene and publish the result in the app
        container so the host can confirm the call completed.
    The FreeBASIC runtime and graphics backends are outside this probe.
*/

#import <UIKit/UIKit.h>
#include <stdint.h>

extern int32_t fbc_ios_simulator_probe(int32_t left, int32_t right);

@interface FbcProbeSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic, strong) UIWindow *window;
@end

@implementation FbcProbeSceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
    options:(UISceneConnectionOptions *)options
{
    (void)session;
    (void)options;
    if (![scene isKindOfClass:[UIWindowScene class]])
        return;

    int32_t result = fbc_ios_simulator_probe(6, 7);
    NSString *message = [NSString stringWithFormat:@"FreeBASIC result: %d", result];
    UILabel *label = [[UILabel alloc] init];
    label.text = message;
    label.textAlignment = NSTextAlignmentCenter;
    label.backgroundColor = [UIColor systemBackgroundColor];
    label.textColor = [UIColor labelColor];

    UIViewController *controller = [[UIViewController alloc] init];
    controller.view = label;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = controller;
    [self.window makeKeyAndVisible];

    /* simctl launch reports that the process started. The result file shows
       that UIKit reached the scene and executed the FreeBASIC function. */
    NSString *resultFile = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Caches/freebasic-probe.txt"];
    NSError *error = nil;
    if (![message writeToFile:resultFile atomically:YES
        encoding:NSUTF8StringEncoding error:&error])
        NSLog(@"Could not write the FreeBASIC probe result: %@", error);
}

@end

@interface FbcProbeAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation FbcProbeAppDelegate
@end

int main(int argc, char **argv)
{
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil,
            NSStringFromClass([FbcProbeAppDelegate class]));
    }
}

/* end of simulator-probe.m */
