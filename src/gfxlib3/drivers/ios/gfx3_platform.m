/*
    Project: FreeBASIC gfxlib3
    File: ios/gfx3_platform.m
    Purpose: Present gfxlib3 through a UIKit view backed by CAMetalLayer.
    Responsibilities: Attach to the application's scene, publish drawable
        geometry, and translate the primary touch to a mouse gesture.
    UIKit application startup and Vulkan resource management are separate.
*/

#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#import <GameController/GameController.h>

#include "gfx3_ios.h"
#include "../../../gfxlib2/drivers/mobile_control.h"
#include "../../gfx3_platform.h"
#include "../../gfx3_input.h"
#include "../darwin/gfx3_main_thread.h"

/* UIKit owns the scene window. Registration and all view operations run
   on the main thread. The renderer owns the platform record itself. */
static __weak UIWindow *ios_window;

void fb_gfx3_ios_register_window(void *window)
{
    ios_window = (__bridge UIWindow *)window;
}

typedef struct FB_GFX3_IOS_WINDOW {
    FB_GFX3_INPUT_STATE *input;
    void *view;
    uint32_t logical_width;
    uint32_t logical_height;
    uint32_t client_width;
    uint32_t client_height;
    uint32_t flags;
} FB_GFX3_IOS_WINDOW;

@interface FBGfxIosView : UIView <UIKeyInput>
@property(nonatomic, assign) FB_GFX3_IOS_WINDOW *platform;
@property(nonatomic, strong) NSMutableDictionary<NSValue *, NSNumber *> *contactIds;
@property(nonatomic) int nextContactId;
@property(nonatomic, strong) UIView *hiddenInputView;
@property(nonatomic) BOOL wantsSoftKeyboard;
@property(nonatomic) CGFloat keyboardTop;
@property(nonatomic) CGFloat keyboardHeight;
@property(nonatomic, strong) NSMutableArray<GCController *> *controllerSlots;
@property(nonatomic) CFTimeInterval lastControllerPoll;
@end

static __weak FBGfxIosView *ios_active_view;

@implementation FBGfxIosView

+ (Class)layerClass
{
    return [CAMetalLayer class];
}

- (BOOL)canBecomeFirstResponder
{
    return YES;
}

- (UIView *)inputView
{
    /* Keep hardware keys routed to this responder while the on-screen
       keyboard is hidden. A program can request the normal UIKit input view. */
    return self.wantsSoftKeyboard ? nil : self.hiddenInputView;
}

- (void)keyboardFrameChanged:(NSNotification *)notification
{
    self.keyboardTop = 0;
    self.keyboardHeight = 0;
    if (self.window.windowScene == nil || self.platform == NULL)
        return;
    NSValue *endFrame = notification.userInfo[UIKeyboardFrameEndUserInfoKey];
    if (endFrame != nil && self.wantsSoftKeyboard) {
        CGRect frame = [self convertRect:endFrame.CGRectValue
            fromCoordinateSpace:self.window.windowScene.screen.coordinateSpace];
        CGRect covered = CGRectIntersection(self.bounds, frame);
        if (!CGRectIsNull(covered) && !CGRectIsEmpty(covered)) {
            self.keyboardTop = CGRectGetMinY(covered);
            self.keyboardHeight = CGRectGetHeight(covered);
        }
    }
    fb_gfx3_input_platform_keyboard_state(self.platform->input, TRUE,
        self.keyboardHeight > 0.0);
}

static ssize_t ios_button(GCControllerButtonInput *button, ssize_t flag)
{
    return button.isPressed ? flag : 0;
}

- (void)publishControllers
{
    /* Preserve first-seen GETXPAD slots when a device disconnects. Poll
       at most 120 times per second even if the renderer submits faster. */
    CFTimeInterval now = CACurrentMediaTime();
    if (now - self.lastControllerPoll < 1.0 / 120.0)
        return;
    self.lastControllerPoll = now;
    NSArray<GCController *> *current = GCController.controllers;
    for (GCController *controller in current) {
        if (self.controllerSlots.count == FB_GFX3_INPUT_GAMEPAD_MAX)
            break;
        if (controller.extendedGamepad != nil &&
            ![self.controllerSlots containsObject:controller])
            [self.controllerSlots addObject:controller];
    }
    for (NSUInteger index = 0; index < self.controllerSlots.count; ++index) {
        GCController *controller = self.controllerSlots[index];
        GCExtendedGamepad *pad = controller.extendedGamepad;
        BOOL connected = pad != nil && [current containsObject:controller];
        float axes[FB_GFX3_INPUT_GAMEPAD_AXIS_COUNT] = {0};
        ssize_t buttons = 0;
        ssize_t dpad = 0;
        float leftTrigger = 0.0f, rightTrigger = 0.0f;
        if (connected) {
            axes[0] = pad.leftThumbstick.xAxis.value;
            axes[1] = -pad.leftThumbstick.yAxis.value;
            axes[2] = pad.rightThumbstick.xAxis.value;
            axes[3] = -pad.rightThumbstick.yAxis.value;
            leftTrigger = pad.leftTrigger.value;
            rightTrigger = pad.rightTrigger.value;
            buttons = ios_button(pad.buttonA, XPAD_BUTTON_A) |
                ios_button(pad.buttonB, XPAD_BUTTON_B) |
                ios_button(pad.buttonX, XPAD_BUTTON_X) |
                ios_button(pad.buttonY, XPAD_BUTTON_Y) |
                ios_button(pad.leftShoulder, XPAD_BUTTON_L1) |
                ios_button(pad.rightShoulder, XPAD_BUTTON_R1) |
                ios_button(pad.leftThumbstickButton, XPAD_BUTTON_L3) |
                ios_button(pad.rightThumbstickButton, XPAD_BUTTON_R3) |
                ios_button(pad.buttonMenu, XPAD_BUTTON_START) |
                ios_button(pad.buttonOptions, XPAD_BUTTON_SELECT) |
                ios_button(pad.buttonHome, XPAD_BUTTON_GUIDE) |
                ios_button(pad.leftTrigger, XPAD_BUTTON_L2) |
                ios_button(pad.rightTrigger, XPAD_BUTTON_R2);
            dpad = ios_button(pad.dpad.up, XPAD_DPAD_UP) |
                ios_button(pad.dpad.right, XPAD_DPAD_RIGHT) |
                ios_button(pad.dpad.down, XPAD_DPAD_DOWN) |
                ios_button(pad.dpad.left, XPAD_DPAD_LEFT);
        }
        fb_gfx3_input_platform_gamepad_replace(self.platform->input,
            (int)index + 1, connected, buttons, axes, leftTrigger,
            rightTrigger, dpad);
    }
}

- (BOOL)hasText
{
    /* The BASIC program owns editable text; the view only delivers input. */
    return YES;
}

- (void)insertText:(NSString *)text
{
    if (self.platform == NULL)
        return;
    for (NSUInteger index = 0; index < text.length; ++index) {
        uint32_t value = [text characterAtIndex:index];
        if (CFStringIsSurrogateHighCharacter((UniChar)value) &&
            index + 1 < text.length) {
            UniChar low = [text characterAtIndex:index + 1];
            if (CFStringIsSurrogateLowCharacter(low)) {
                value = CFStringGetLongCharacterForSurrogatePair((UniChar)value, low);
                ++index;
            }
        }
        if (value == '\n')
            value = '\r';
        if (value < 128u)
            fb_gfx3_input_platform_character(self.platform->input, (int)value, 1);
        else
            fb_gfx3_input_platform_text(self.platform->input, value);
    }
}

- (void)deleteBackward
{
    if (self.platform != NULL)
        fb_gfx3_input_platform_character(self.platform->input, '\b', 1);
}

static int ios_scancode(UIKeyboardHIDUsage usage)
{
    static const int letters[] = {
        SC_A, SC_B, SC_C, SC_D, SC_E, SC_F, SC_G, SC_H, SC_I, SC_J,
        SC_K, SC_L, SC_M, SC_N, SC_O, SC_P, SC_Q, SC_R, SC_S, SC_T,
        SC_U, SC_V, SC_W, SC_X, SC_Y, SC_Z
    };
    if (usage >= UIKeyboardHIDUsageKeyboardA &&
        usage <= UIKeyboardHIDUsageKeyboardZ)
        return letters[usage - UIKeyboardHIDUsageKeyboardA];
    switch (usage) {
    case UIKeyboardHIDUsageKeyboardLeftArrow: return SC_LEFT;
    case UIKeyboardHIDUsageKeyboardRightArrow: return SC_RIGHT;
    case UIKeyboardHIDUsageKeyboardUpArrow: return SC_UP;
    case UIKeyboardHIDUsageKeyboardDownArrow: return SC_DOWN;
    case UIKeyboardHIDUsageKeyboardReturnOrEnter: return SC_ENTER;
    case UIKeyboardHIDUsageKeyboardEscape: return SC_ESCAPE;
    case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: return SC_BACKSPACE;
    case UIKeyboardHIDUsageKeyboardDeleteForward: return SC_DELETE;
    case UIKeyboardHIDUsageKeyboardSpacebar: return SC_SPACE;
    case UIKeyboardHIDUsageKeyboardTab: return SC_TAB;
    case UIKeyboardHIDUsageKeyboardLeftShift: return SC_LSHIFT;
    case UIKeyboardHIDUsageKeyboardRightShift: return SC_RSHIFT;
    case UIKeyboardHIDUsageKeyboardLeftControl:
    case UIKeyboardHIDUsageKeyboardRightControl: return SC_CONTROL;
    case UIKeyboardHIDUsageKeyboardLeftAlt: return SC_ALT;
    case UIKeyboardHIDUsageKeyboardRightAlt: return SC_ALTGR;
    default: return 0;
    }
}

- (void)publishPresses:(NSSet<UIPress *> *)presses pressed:(BOOL)pressed
{
    if (self.platform == NULL)
        return;
    for (UIPress *press in presses) {
        UIKey *key = press.key;
        if (key == nil)
            continue;
        int scancode = ios_scancode(key.keyCode);
        int ascii = 0;
        if (key.characters.length == 1) {
            UniChar character = [key.characters characterAtIndex:0];
            if (character > 0 && character <= 127)
                ascii = (int)character;
        }
        if (scancode != 0 || ascii != 0)
            fb_gfx3_input_platform_key(self.platform->input,
                pressed ? EVENT_KEY_PRESS : EVENT_KEY_RELEASE, scancode, ascii);
        if (pressed) {
            if (ascii != 0)
                [self insertText:key.characters];
            else if (scancode != 0)
                fb_gfx3_input_platform_character(self.platform->input,
                    fb_hScancodeToExtendedKey(scancode), 1);
        }
    }
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
    (void)event;
    [self publishPresses:presses pressed:YES];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
    (void)event;
    [self publishPresses:presses pressed:NO];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event
{
    [self pressesEnded:presses withEvent:event];
}

- (void)publishTouches:(UIEvent *)event
{
    FB_GFX3_IOS_WINDOW *window = self.platform;
    if (window == NULL)
        return;

    FB_GFX3_TOUCH_CONTACT contacts[FB_GFX3_INPUT_TOUCH_MAX];
    FB_GFX3_PRESENTATION_LAYOUT layout;
    BOOL mapToFramebuffer = !(window->flags & FB_GFX3_WINDOW_RESIZABLE) &&
        fb_gfx3_platform_presentation_layout(window->logical_width,
            window->logical_height, window->client_width,
            window->client_height, &layout) == FB_GFX3_OK;
    uint32_t count = 0;
    BOOL primaryDoubleClick = NO;
    NSMutableSet<NSValue *> *activeTouches = [NSMutableSet set];
    for (UITouch *touch in [event touchesForView:self]) {
        if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled)
            continue;
        NSValue *key = [NSValue valueWithNonretainedObject:touch];
        [activeTouches addObject:key];
        if (count == FB_GFX3_INPUT_TOUCH_MAX)
            continue;
        NSNumber *identifier = self.contactIds[key];
        if (identifier == nil) {
            if (self.nextContactId == INT_MAX)
                continue;
            identifier = @(++self.nextContactId);
            self.contactIds[key] = identifier;
        }
        CGPoint point = [touch locationInView:self];
        FB_GFX3_TOUCH_CONTACT contact = { identifier.intValue, (int)point.x, (int)point.y };
        if (mapToFramebuffer)
            fb_gfx3_platform_client_to_logical(&layout, window->logical_width,
                window->logical_height, contact.x, contact.y, &contact.x, &contact.y);
        /* UIKit returns a set. Keep the public indices and emulated mouse
           anchored on the oldest contact while newer fingers move. */
        uint32_t index = count;
        while (index > 0 && contacts[index - 1].id > contact.id) {
            contacts[index] = contacts[index - 1];
            --index;
        }
        contacts[index] = contact;
        if (index == 0)
            primaryDoubleClick = touch.tapCount > 1;
        ++count;
    }
    for (NSValue *key in self.contactIds.allKeys) {
        if (![activeTouches containsObject:key])
            [self.contactIds removeObjectForKey:key];
    }
    if (count == 0)
        self.nextContactId = 0;
    int previous = fb_gfx3_input_platform_touch_replace(window->input, contacts, count);
    if (count > 0) {
        if (previous == 0)
            fb_gfx3_input_platform_mouse_enter(window->input);
        fb_gfx3_input_platform_mouse_move(window->input, contacts[0].x, contacts[0].y);
        if (previous == 0)
            fb_gfx3_input_platform_mouse_button(window->input, BUTTON_LEFT, TRUE, primaryDoubleClick);
    } else if (previous > 0) {
        fb_gfx3_input_platform_mouse_button(window->input, BUTTON_LEFT, FALSE, FALSE);
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    (void)touches;
    [self publishTouches:event];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    [self touchesBegan:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    [self touchesBegan:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    [self touchesBegan:touches withEvent:event];
}

@end

void fb_gfx3_ios_set_focus(int focused)
{
    FBGfxIosView *view = ios_active_view;
    FB_GFX3_IOS_WINDOW *platform = view.platform;
    if (platform == NULL)
        return;
    if (!focused) {
        [view.contactIds removeAllObjects];
        view.nextContactId = 0;
        fb_gfx3_input_platform_touch_replace(platform->input, NULL, 0);
    }
    fb_gfx3_input_platform_focus(platform->input, focused);
}

static void ios_publish_geometry(void *opaque)
{
    FB_GFX3_IOS_WINDOW *platform = opaque;
    FBGfxIosView *view = (__bridge FBGfxIosView *)platform->view;
    [view publishControllers];
    int show_keyboard;
    if (fb_gfx3_input_take_soft_keyboard_request(platform->input, &show_keyboard)) {
        view.wantsSoftKeyboard = show_keyboard != 0;
        if (!view.wantsSoftKeyboard) {
            view.keyboardTop = 0;
            view.keyboardHeight = 0;
            fb_gfx3_input_platform_keyboard_state(platform->input, TRUE, FALSE);
        }
        [view reloadInputViews];
    }
    CGSize size = view.bounds.size;
    if (size.width < 1.0 || size.height < 1.0)
        return;

    uint32_t width = (uint32_t)size.width;
    uint32_t height = (uint32_t)size.height;
    if ((platform->flags & FB_GFX3_WINDOW_RESIZABLE) &&
        (platform->client_width != width || platform->client_height != height))
        fb_gfx3_input_platform_resize(platform->input, width, height);
    platform->client_width = width;
    platform->client_height = height;
    CAMetalLayer *layer = (CAMetalLayer *)view.layer;
    /* Use one layer pixel per UIKit point. Present and input then share a
       single geometry on Retina displays as well as standard displays. */
    if (!CGSizeEqualToSize(layer.drawableSize, size))
        layer.drawableSize = size;
}

static void ios_attach_view(void *opaque)
{
    FB_GFX3_IOS_WINDOW *platform = opaque;
    UIView *parent = ios_window.rootViewController.view;
    if (parent == nil)
        return;
    FBGfxIosView *view = [[FBGfxIosView alloc] initWithFrame:parent.bounds];
    view.platform = platform;
    view.multipleTouchEnabled = YES;
    view.contactIds = [NSMutableDictionary dictionary];
    view.controllerSlots = [NSMutableArray array];
    view.hiddenInputView = [[UIView alloc] initWithFrame:CGRectZero];
    view.contentScaleFactor = 1.0;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    platform->view = (__bridge_retained void *)view;
    [parent addSubview:view];
    UILayoutGuide *usable = parent.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [view.topAnchor constraintEqualToAnchor:usable.topAnchor],
        [view.bottomAnchor constraintEqualToAnchor:usable.bottomAnchor],
        [view.leadingAnchor constraintEqualToAnchor:usable.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:usable.trailingAnchor]
    ]];
    [parent layoutIfNeeded];
    ios_active_view = view;
    [[NSNotificationCenter defaultCenter] addObserver:view
        selector:@selector(keyboardFrameChanged:)
        name:UIKeyboardWillChangeFrameNotification object:nil];
    [view becomeFirstResponder];
    ios_publish_geometry(platform);
    fb_gfx3_input_platform_focus(platform->input, TRUE);
    fb_gfx3_input_platform_keyboard_state(platform->input, TRUE, FALSE);
}

static int ios_create_window(void **destination,
    const FB_GFX3_PLATFORM_WINDOW_CONFIG *config)
{
    if (destination == NULL || config == NULL || config->input == NULL ||
        config->width == 0 || config->height == 0)
        return FB_GFX3_INVALID;
    FB_GFX3_IOS_WINDOW *platform = calloc(1, sizeof(*platform));
    if (platform == NULL)
        return FB_GFX3_OUT_OF_MEMORY;
    platform->input = config->input;
    platform->logical_width = config->width;
    platform->logical_height = config->height;
    platform->flags = config->flags;
    if (fb_gfx3_darwin_main_call(ios_attach_view, platform) != FB_GFX3_OK ||
        platform->view == NULL) {
        free(platform);
        return FB_GFX3_UNSUPPORTED;
    }
    *destination = platform;
    return FB_GFX3_OK;
}

typedef struct FB_GFX3_IOS_HANDLES {
    FB_GFX3_IOS_WINDOW *platform;
    uintptr_t instance;
    uintptr_t layer;
} FB_GFX3_IOS_HANDLES;

static void ios_read_handles(void *opaque)
{
    FB_GFX3_IOS_HANDLES *handles = opaque;
    UIView *view = (__bridge UIView *)handles->platform->view;
    handles->instance = (uintptr_t)handles->platform->view;
    handles->layer = (uintptr_t)(__bridge void *)view.layer;
}

static int ios_native_handles(void *opaque, uintptr_t *instance,
    uintptr_t *layer)
{
    if (opaque == NULL || instance == NULL || layer == NULL)
        return FB_GFX3_INVALID;
    FB_GFX3_IOS_HANDLES handles = { opaque, 0, 0 };
    if (fb_gfx3_darwin_main_call(ios_read_handles, &handles) != FB_GFX3_OK ||
        handles.layer == 0)
        return FB_GFX3_FAILED;
    *instance = handles.instance;
    *layer = handles.layer;
    return FB_GFX3_OK;
}

static void ios_detach_view(void *opaque)
{
    FB_GFX3_IOS_WINDOW *platform = opaque;
    FBGfxIosView *view = CFBridgingRelease(platform->view);
    view.platform = NULL;
    [[NSNotificationCenter defaultCenter] removeObserver:view];
    if (ios_active_view == view)
        ios_active_view = nil;
    [view resignFirstResponder];
    [view removeFromSuperview];
    platform->view = NULL;
}

static void ios_destroy_window(void *opaque)
{
    if (opaque == NULL)
        return;
    if (fb_gfx3_darwin_main_call(ios_detach_view, opaque) == FB_GFX3_OK)
        free(opaque);
}

static int ios_client_size(void *opaque, uint32_t *width, uint32_t *height)
{
    FB_GFX3_IOS_WINDOW *platform = opaque;
    if (platform == NULL || width == NULL || height == NULL)
        return FB_GFX3_INVALID;
    *width = platform->client_width;
    *height = platform->client_height;
    return FB_GFX3_OK;
}

static void ios_read_desktop(void *opaque)
{
    CGSize *size = opaque;
    *size = ios_window.rootViewController.view.safeAreaLayoutGuide.layoutFrame.size;
}

typedef struct FB_GFX3_IOS_MOBILE_QUERY {
    int what;
    ssize_t *p1, *p2, *p3, *p4;
} FB_GFX3_IOS_MOBILE_QUERY;

static void ios_query_mobile(void *opaque)
{
    FB_GFX3_IOS_MOBILE_QUERY *query = opaque;
    FBGfxIosView *view = ios_active_view;
    switch (query->what) {
    case GET_WINDOW_METRICS: {
        CGSize size = CGSizeZero;
        ios_read_desktop(&size);
        *query->p1 = (ssize_t)size.width;
        *query->p2 = (ssize_t)size.height;
        /* The renderer uses one pixel per UIKit point, equivalent to
           Android's baseline density-independent layout coordinate. */
        *query->p3 = 160;
        switch (ios_window.windowScene.interfaceOrientation) {
        case UIInterfaceOrientationLandscapeRight: *query->p4 = 90; break;
        case UIInterfaceOrientationPortraitUpsideDown: *query->p4 = 180; break;
        case UIInterfaceOrientationLandscapeLeft: *query->p4 = 270; break;
        default: *query->p4 = 0; break;
        }
        break;
    }
    case GET_SOFT_KEYBOARD:
        *query->p1 = view.keyboardHeight > 0.0 ? -1 : 0;
        *query->p2 = view != nil ? -1 : 0;
        *query->p3 = (ssize_t)view.keyboardTop;
        *query->p4 = (ssize_t)view.keyboardHeight;
        break;
    case SET_SOFT_KEYBOARD:
        if (view.platform != NULL) {
            fb_gfx3_input_request_soft_keyboard(view.platform->input, *query->p1 != 0);
            ios_publish_geometry(view.platform);
        }
        break;
    default:
        /* UIKit does not require predeclared keyboard-hit regions. */
        break;
    }
}

void fb_gfx3_ios_mobile_control(int what, ssize_t *p1, ssize_t *p2,
    ssize_t *p3, ssize_t *p4)
{
    if (what == GET_DEVICE_CLASS || what == GET_TOUCH_CAPABILITY) {
        *p1 = what == GET_DEVICE_CLASS ? FB_GFX_DEVICE_CLASS_HANDHELD : -1;
        *p2 = *p3 = *p4 = 0;
        return;
    }
    FB_GFX3_IOS_MOBILE_QUERY query = { what, p1, p2, p3, p4 };
    fb_gfx3_darwin_main_call(ios_query_mobile, &query);
}

static int ios_desktop_info(ssize_t *width, ssize_t *height, ssize_t *depth,
    ssize_t *refresh)
{
    CGSize size = CGSizeZero;
    if (fb_gfx3_darwin_main_call(ios_read_desktop, &size) != FB_GFX3_OK ||
        size.width < 1.0 || size.height < 1.0)
        return FB_GFX3_UNSUPPORTED;
    if (width != NULL)
        *width = (ssize_t)size.width;
    if (height != NULL)
        *height = (ssize_t)size.height;
    if (depth != NULL)
        *depth = 32;
    if (refresh != NULL)
        *refresh = 0;
    return FB_GFX3_OK;
}

static void ios_poll(void *opaque)
{
    if (opaque != NULL)
        fb_gfx3_darwin_main_call(ios_publish_geometry, opaque);
}

static int ios_show(void *opaque)
{
    return opaque != NULL ? FB_GFX3_OK : FB_GFX3_INVALID;
}

static int ios_set_title(void *opaque, const char *title)
{
    /* iOS scenes do not have native title bars. */
    return opaque != NULL && title != NULL ? FB_GFX3_OK : FB_GFX3_INVALID;
}

int fb_gfx3_platform_keyboard_overlay(void *opaque,
    FB_GFX3_ANDROID_KEYBOARD_OVERLAY *overlay)
{
    /* The UIKit keyboard is composed by the OS outside our Metal image. */
    (void)opaque;
    if (overlay == NULL)
        return FB_GFX3_INVALID;
    memset(overlay, 0, sizeof(*overlay));
    return FB_GFX3_OK;
}

const FB_GFX3_PLATFORM_VTABLE *fb_gfx3_platform_default(void)
{
    static const FB_GFX3_PLATFORM_VTABLE operations = {
        .name = "iOS UIKit",
        .create_window = ios_create_window,
        .native_handles = ios_native_handles,
        .destroy = ios_destroy_window,
        .client_size = ios_client_size,
        .desktop_info = ios_desktop_info,
        .pump_events = ios_poll,
        .show_window = ios_show,
        .set_window_title = ios_set_title
    };
    return &operations;
}

/* end of ios/gfx3_platform.m */
