#import <AppKit/AppKit.h>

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
