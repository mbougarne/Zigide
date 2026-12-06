#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

void zigide_configure_titlebar(void *window) {
    NSWindow *target = (__bridge NSWindow *)window;
    target.styleMask |= NSWindowStyleMaskFullSizeContentView;
    target.titleVisibility = NSWindowTitleHidden;
    target.titlebarAppearsTransparent = YES;
    target.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    target.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
}

void zigide_set_window_appearance(void *window, bool dark) {
    NSWindow *target = (__bridge NSWindow *)window;
    target.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
}

float zigide_titlebar_inset(void *window) {
    NSWindow *target = (__bridge NSWindow *)window;
    NSButton *zoom = [target standardWindowButton:NSWindowZoomButton];
    if (zoom == nil || (target.styleMask & NSWindowStyleMaskFullScreen)) return 76;
    return MAX(76, NSMaxX([zoom convertRect:zoom.bounds toView:nil]) + 8);
}

void *zigide_watch_escape(void *window, bool (*cancel)(void)) {
    NSWindow *target = (__bridge NSWindow *)window;
    id monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
        handler:^NSEvent *(NSEvent *event) {
            if (event.window == target && event.keyCode == kVK_Escape &&
                !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl |
                                         NSEventModifierFlagOption | NSEventModifierFlagShift)) && cancel()) {
                return nil;
            }
            return event;
        }];
    return (__bridge_retained void *)monitor;
}

void zigide_unwatch_escape(void *watch) {
    if (watch != NULL) [NSEvent removeMonitor:(__bridge_transfer id)watch];
}

void zigide_discard_marked_text(void *window) {
    NSResponder *responder = [(__bridge NSWindow *)window firstResponder];
    if ([responder conformsToProtocol:@protocol(NSTextInputClient)]) {
        id<NSTextInputClient> client = (id<NSTextInputClient>)responder;
        [NSTextInputContext.currentInputContext discardMarkedText];
        if ([client hasMarkedText]) [client unmarkText];
    }
}

void *zigide_watch_activation(void (*callback)(void)) {
    id observer = [NSNotificationCenter.defaultCenter
        addObserverForName:NSApplicationDidBecomeActiveNotification
        object:NSApp queue:NSOperationQueue.mainQueue
        usingBlock:^(__unused NSNotification *notification) { callback(); }];
    return (__bridge_retained void *)observer;
}

void zigide_unwatch_activation(void *watch) {
    if (watch != NULL) {
        id observer = (__bridge_transfer id)watch;
        [NSNotificationCenter.defaultCenter removeObserver:observer];
    }
}

void zigide_hide_application(void) {
    [NSApp hide:nil];
}

void zigide_startup_alert(const char *message) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleCritical;
        alert.messageText = @"Zigide could not start";
        alert.informativeText = [NSString stringWithUTF8String:message];
        [alert runModal];
    }
}
