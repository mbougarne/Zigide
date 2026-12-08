#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

static void (*zigide_menu_callback)(const char *);

@interface ZigideMenuTarget : NSObject
- (void)selectItem:(NSMenuItem *)item;
@end

@implementation ZigideMenuTarget
- (void)selectItem:(NSMenuItem *)item {
    if (zigide_menu_callback != NULL) zigide_menu_callback([item.representedObject UTF8String]);
}
@end

static void zigide_add_menu(NSMenu *bar, NSString *title, NSArray<NSArray<NSString *> *> *actions,
                            ZigideMenuTarget *target) {
    NSMenu *submenu = [[NSMenu alloc] initWithTitle:title];
    for (NSArray<NSString *> *action in actions) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:action[0]
            action:@selector(selectItem:) keyEquivalent:@""];
        item.target = target;
        item.representedObject = action[1];
        [submenu addItem:item];
    }
    NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    parent.submenu = submenu;
    const NSInteger windowIndex = NSApp.windowsMenu == nil ? -1 : [bar indexOfItemWithSubmenu:NSApp.windowsMenu];
    [bar insertItem:parent atIndex:windowIndex < 0 || [title isEqualToString:@"Help"] ? bar.numberOfItems : windowIndex];
    if ([title isEqualToString:@"Help"]) NSApp.helpMenu = submenu;
}

void zigide_install_menu(void (*callback)(const char *)) {
    static ZigideMenuTarget *target;
    zigide_menu_callback = callback;
    if (callback == NULL || target != nil || NSApp.mainMenu == nil) return;
    target = [ZigideMenuTarget new];
    NSMenu *bar = NSApp.mainMenu;
    zigide_add_menu(bar, @"File", @[
        @[@"New File…", @"new_file"], @[@"Open File…", @"open_file"],
        @[@"Open Folder…", @"open_folder"], @[@"Save", @"save"], @[@"Close Editor", @"close_editor"]
    ], target);
    zigide_add_menu(bar, @"Edit", @[
        @[@"Find in Document…", @"find_document"], @[@"Find in Workspace…", @"find_workspace"]
    ], target);
    zigide_add_menu(bar, @"View", @[
        @[@"Explorer", @"explorer"], @[@"Extensions", @"extensions"], @[@"Problems", @"problems"],
        @[@"Output", @"output"], @[@"Terminal", @"terminal"],
        @[@"Command Palette…", @"commands"], @[@"Settings", @"settings"]
    ], target);
    zigide_add_menu(bar, @"Help", @[
        @[@"Welcome and Walkthrough", @"welcome"]
    ], target);
}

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
