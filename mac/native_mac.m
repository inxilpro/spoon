// macOS services Blood's pkg/ui does not offer: Spoon's own menu items and Sparkle.
//
// Sparkle is loaded at runtime from Contents/Frameworks/Sparkle.framework instead of being
// linked, so a bare `blood build` binary (no bundle, no framework) still runs; it just has no
// updater. scripts/build-app.sh embeds the framework, and Info.plist supplies SUFeedURL and
// SUPublicEDKey. The same pattern as inxilpro/napkin.

#import <AppKit/AppKit.h>
#import <objc/message.h>
#include <stdatomic.h>
#include <stdint.h>

// ---- Menus --------------------------------------------------------------------------------

static atomic_int g_show_ignored = 0;

@interface SpoonMenuTarget : NSObject
- (void)toggleIgnored:(NSMenuItem *)sender;
@end

@implementation SpoonMenuTarget
- (void)toggleIgnored:(NSMenuItem *)sender {
    int on = !atomic_load(&g_show_ignored);
    atomic_store(&g_show_ignored, on);
    sender.state = on ? NSControlStateValueOn : NSControlStateValueOff;
}
@end

static SpoonMenuTarget *g_menu_target = nil;

// pkg/ui builds the menu bar when its window opens, after main() has asked for these items,
// so wait for it to exist.
static void add_items(int attempts_left) {
    NSMenu *app_menu = NSApp.mainMenu.itemArray.firstObject.submenu;
    if (app_menu == nil) {
        if (attempts_left > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                add_items(attempts_left - 1);
            });
        }
        return;
    }
    if ([app_menu indexOfItemWithTitle:@"About Spoon"] < 0) {
        NSMenuItem *about = [[NSMenuItem alloc] initWithTitle:@"About Spoon" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
        about.target = NSApp;
        [app_menu insertItem:about atIndex:0];
        [app_menu insertItem:[NSMenuItem separatorItem] atIndex:1];
    }

    NSMenu *view = nil;
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        if ([top.submenu.title isEqualToString:@"View"]) view = top.submenu;
    }
    if (view == nil) {
        NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"View" action:nil keyEquivalent:@""];
        view = [[NSMenu alloc] initWithTitle:@"View"];
        top.submenu = view;
        NSInteger window = [NSApp.mainMenu indexOfItemWithTitle:@"Window"];
        [NSApp.mainMenu insertItem:top atIndex:window >= 0 ? window : NSApp.mainMenu.numberOfItems];
    }
    if (view.numberOfItems > 0) [view insertItem:[NSMenuItem separatorItem] atIndex:0];
    NSMenuItem *ignored = [[NSMenuItem alloc] initWithTitle:@"Show Ignored Items" action:@selector(toggleIgnored:) keyEquivalent:@"i"];
    ignored.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
    ignored.target = g_menu_target;
    ignored.state = atomic_load(&g_show_ignored) ? NSControlStateValueOn : NSControlStateValueOff;
    [view insertItem:ignored atIndex:0];
}

/// Adds About Spoon and View > Show Ignored Items once pkg/ui has built the menu bar.
int32_t spoon_install_menus(void) {
    [NSApplication sharedApplication];
    g_menu_target = [[SpoonMenuTarget alloc] init];
    dispatch_async(dispatch_get_main_queue(), ^{
        add_items(50);
    });
    return 1;
}

/// 1 while View > Show Ignored Items is checked.
int32_t spoon_show_ignored(void) {
    return atomic_load(&g_show_ignored);
}

// ---- Sparkle ------------------------------------------------------------------------------

static id g_updater_controller = nil;

static void add_check_for_updates_item(int attempts_left) {
    NSMenu *app_menu = NSApp.mainMenu.itemArray.firstObject.submenu;
    if (app_menu == nil || [app_menu indexOfItemWithTitle:@"About Spoon"] < 0) {
        if (attempts_left > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                add_check_for_updates_item(attempts_left - 1);
            });
        }
        return;
    }
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"Check for Updates…"
                                                  action:NSSelectorFromString(@"checkForUpdates:")
                                           keyEquivalent:@""];
    item.target = g_updater_controller;
    [app_menu insertItem:item atIndex:[app_menu indexOfItemWithTitle:@"About Spoon"] + 1];
}

/// Starts Sparkle. Returns 1 when the updater runs and 0 outside a bundle that embeds it.
int32_t spoon_updater_start(void) {
    NSBundle *main = NSBundle.mainBundle;
    if ([main objectForInfoDictionaryKey:@"SUFeedURL"] == nil) return 0;

    NSString *path = [main.privateFrameworksPath stringByAppendingPathComponent:@"Sparkle.framework"];
    NSBundle *sparkle = [NSBundle bundleWithPath:path];
    NSError *error = nil;
    if (sparkle == nil || ![sparkle loadAndReturnError:&error]) {
        NSLog(@"Spoon: Sparkle not loaded from %@: %@", path, error);
        return 0;
    }
    Class controller_class = NSClassFromString(@"SPUStandardUpdaterController");
    if (controller_class == Nil) {
        NSLog(@"Spoon: SPUStandardUpdaterController missing from %@", path);
        return 0;
    }

    [NSApplication sharedApplication];
    id (*init_controller)(id, SEL, BOOL, id, id) = (id (*)(id, SEL, BOOL, id, id))objc_msgSend;
    g_updater_controller = init_controller(
        [controller_class alloc],
        NSSelectorFromString(@"initWithStartingUpdater:updaterDelegate:userDriverDelegate:"),
        YES, nil, nil);
    if (g_updater_controller == nil) return 0;

    dispatch_async(dispatch_get_main_queue(), ^{
        add_check_for_updates_item(50);
    });
    return 1;
}
