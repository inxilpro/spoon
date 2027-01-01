// macOS services Blood's pkg/ui does not offer: Spoon's own menu items, Sparkle, the label
// printer, the Keychain item holding the companion's SSH key, copying text, and QR codes.
//
// Sparkle is loaded at runtime from Contents/Frameworks/Sparkle.framework instead of being
// linked, so a bare `blood build` binary (no bundle, no framework) still runs; it just has no
// updater. scripts/build-app.sh embeds the framework, and Info.plist supplies SUFeedURL and
// SUPublicEDKey. The same pattern as inxilpro/napkin.

#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>
#import <Security/Security.h>
#import <objc/message.h>
#include <stdatomic.h>
#include <stdint.h>

// ---- Menus --------------------------------------------------------------------------------

static atomic_int g_show_ignored = 0;
static atomic_int g_open_settings = 0;

@interface SpoonMenuTarget : NSObject
- (void)toggleIgnored:(NSMenuItem *)sender;
- (void)openSettings:(NSMenuItem *)sender;
- (void)passToSystem:(NSMenuItem *)sender;
@end

@implementation SpoonMenuTarget
// pkg/ui takes key presses off the event queue itself and offers a Command chord only to the
// app's own menus, so the Apple menu's shortcuts (Lock Screen, Control-Command-Q) never reach
// AppKit while Spoon is in front. A hidden item claims the chord and hands the key press to
// AppKit, which runs the Apple menu's item. The item gives the chord up while AppKit looks,
// or AppKit would find it again.
- (void)passToSystem:(NSMenuItem *)sender {
    NSEvent *e = NSApp.currentEvent;
    if (e == nil || e.type != NSEventTypeKeyDown) return;
    NSString *key = sender.keyEquivalent;
    sender.keyEquivalent = @"";
    [NSApp sendEvent:e];
    sender.keyEquivalent = key;
}
- (void)openSettings:(NSMenuItem *)sender {
    (void)sender;
    atomic_store(&g_open_settings, 1);
}
- (void)toggleIgnored:(NSMenuItem *)sender {
    int on = !atomic_load(&g_show_ignored);
    atomic_store(&g_show_ignored, on);
    sender.state = on ? NSControlStateValueOn : NSControlStateValueOff;
}
@end

static SpoonMenuTarget *g_menu_target = nil;

int32_t spoon_restore_folder(uint8_t *out, size_t cap) {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = NO;
    panel.canChooseDirectories = YES;
    panel.canCreateDirectories = YES;
    panel.prompt = @"Restore Here";
    panel.message = @"Spoon will create a new folder here and verify the restored files.";
    if ([panel runModal] != NSModalResponseOK) return 0;
    NSData *path = [panel.URL.path dataUsingEncoding:NSUTF8StringEncoding];
    if (path.length > cap) return 0;
    [path getBytes:out length:path.length];
    return (int32_t)path.length;
}

// ---- Keychain and clipboard ---------------------------------------------------------------
//
// Spoon's private key for its companion is a generic password in the login Keychain, for
// service com.cmorrell.spoon, readable after the first unlock and never synced to other Macs.
// Its access list holds the app that made it; Developer ID builds share one designated
// requirement, so updates read it without asking.

static NSString *const kSpoonKeychainService = @"com.cmorrell.spoon";

static NSDictionary *spoon_keychain_query(const uint8_t *account, size_t account_len) {
    NSString *acct = [[NSString alloc] initWithBytes:account length:account_len encoding:NSUTF8StringEncoding];
    if (acct == nil) return nil;
    return @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kSpoonKeychainService,
        (__bridge id)kSecAttrAccount: acct,
    };
}

/// Copies the secret into `out`; returns its length, 0 when there is none, or -1 when it does
/// not fit.
int32_t spoon_keychain_get(const uint8_t *account, size_t account_len, uint8_t *out, size_t cap) {
    NSMutableDictionary *q = [spoon_keychain_query(account, account_len) mutableCopy];
    if (q == nil) return 0;
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef found = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &found) != errSecSuccess || found == NULL) return 0;
    NSData *data = (__bridge_transfer NSData *)found;
    if (data.length > cap) return -1;
    [data getBytes:out length:data.length];
    return (int32_t)data.length;
}

/// Stores the secret, replacing an earlier one; 1 when it did.
int32_t spoon_keychain_put(const uint8_t *account, size_t account_len, const uint8_t *secret, size_t secret_len) {
    NSDictionary *q = spoon_keychain_query(account, account_len);
    if (q == nil) return 0;
    SecItemDelete((__bridge CFDictionaryRef)q);
    NSMutableDictionary *add = [q mutableCopy];
    add[(__bridge id)kSecValueData] = [NSData dataWithBytes:secret length:secret_len];
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    add[(__bridge id)kSecAttrLabel] = @"Spoon companion SSH key";
    return SecItemAdd((__bridge CFDictionaryRef)add, NULL) == errSecSuccess ? 1 : 0;
}

int32_t spoon_keychain_delete(const uint8_t *account, size_t account_len) {
    NSDictionary *q = spoon_keychain_query(account, account_len);
    if (q == nil) return 0;
    OSStatus st = SecItemDelete((__bridge CFDictionaryRef)q);
    return (st == errSecSuccess || st == errSecItemNotFound) ? 1 : 0;
}

/// Puts UTF-8 text on the clipboard; 1 when it did.
int32_t spoon_copy_text(const uint8_t *text, size_t len) {
    NSString *s = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
    if (s == nil) return 0;
    __block BOOL ok = NO;
    void (^copy)(void) = ^{
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        ok = [pb setString:s forType:NSPasteboardTypeString];
    };
    if ([NSThread isMainThread]) copy(); else dispatch_sync(dispatch_get_main_queue(), copy);
    return ok ? 1 : 0;
}

// A UTF-8 name in Unicode's canonical decomposition (NFD), for comparing a catalog's name
// with the one hdiutil wrote on a disc. Returns its length in bytes, or -1 when the name is
// not UTF-8 or the result does not fit in `cap`. Any thread.
int64_t spoon_decompose(const uint8_t *name, size_t len, uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSString *s = [[NSString alloc] initWithBytes:name length:len encoding:NSUTF8StringEncoding];
        if (s == nil) return -1;
        NSData *d = [s.decomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
        if (d == nil || d.length > cap) return -1;
        [d getBytes:out length:d.length];
        return (int64_t)d.length;
    }
}

// Spoon.app's folder, for the firewall's rule about it.
int32_t spoon_app_path(uint8_t *out, size_t cap) {
    NSData *path = [NSBundle.mainBundle.bundlePath dataUsingEncoding:NSUTF8StringEncoding];
    if (path == nil || path.length > cap) return 0;
    [path getBytes:out length:path.length];
    return (int32_t)path.length;
}

// ---- Staying reachable for the phone page -------------------------------------------------
//
// The window writes what the phone page shows on its 250 ms timer. With the display asleep or
// the window hidden, App Nap stretches that timer to many seconds, and the page shows old
// progress. Level 1 opts out of App Nap; level 2, while a job runs, also keeps the Mac from
// idle sleep (the display may still sleep), since a sleeping Mac cannot answer the phone.
static id<NSObject> g_activity = nil;
static int32_t g_activity_level = 0;

int32_t spoon_keep_awake(int32_t level) {
    if (level == g_activity_level) return level;
    NSProcessInfo *info = NSProcessInfo.processInfo;
    if (g_activity != nil) [info endActivity:g_activity];
    g_activity = nil;
    if (level == 1) {
        g_activity = [info beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                                             reason:@"Spoon's phone page is on"];
    } else if (level >= 2) {
        g_activity = [info beginActivityWithOptions:NSActivityUserInitiated
                                             reason:@"Spoon is copying or burning with the phone page on"];
    }
    g_activity_level = level;
    return level;
}

/// The QR code of `text` as modules: writes one byte per module (1 dark, 0 light), row by row
/// from the top, and returns how many modules a side has, or 0 when it does not fit in `cap`.
int32_t spoon_qr_modules(const uint8_t *text, size_t len, uint8_t *out, size_t cap) {
    @autoreleasepool {
        CIFilter *qr = [CIFilter filterWithName:@"CIQRCodeGenerator"];
        if (qr == nil || len == 0) return 0;
        [qr setValue:[NSData dataWithBytes:text length:len] forKey:@"inputMessage"];
        [qr setValue:@"M" forKey:@"inputCorrectionLevel"];
        CIImage *code = qr.outputImage;
        CIContext *ci = [CIContext contextWithOptions:@{ kCIContextUseSoftwareRenderer: @YES }];
        CGImageRef img = code ? [ci createCGImage:code fromRect:code.extent] : NULL;
        if (img == NULL) return 0;
        size_t n = CGImageGetWidth(img);
        if (n == 0 || n * n > cap || CGImageGetHeight(img) != n) { CGImageRelease(img); return 0; }
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
        CGContextRef ctx = CGBitmapContextCreate(NULL, n, n, 8, n, gray, (CGBitmapInfo)kCGImageAlphaNone);
        CGColorSpaceRelease(gray);
        if (ctx == NULL) { CGImageRelease(img); return 0; }
        CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
        CGContextDrawImage(ctx, CGRectMake(0, 0, n, n), img);
        CGImageRelease(img);
        // A bitmap context's first row in memory is the image's top row.
        const uint8_t *px = CGBitmapContextGetData(ctx);
        for (size_t i = 0; i < n * n; i++) out[i] = px[i] < 128 ? 1 : 0;
        CGContextRelease(ctx);
        return (int32_t)n;
    }
}

// ---- spoon:// links -----------------------------------------------------------------------
//
// Labels carry a QR code of spoon://drive/HDD-001 or spoon://disc/DISC-0001. Info.plist claims
// the scheme; macOS hands an opened link to Spoon as a GetURL Apple event, which waits here
// until the window takes it (spoon_take_link).

static NSLock *g_link_lock = nil;
static NSString *g_link = nil;

@interface SpoonLinkHandler : NSObject
- (void)getURL:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)reply;
@end

@implementation SpoonLinkHandler
- (void)getURL:(NSAppleEventDescriptor *)event withReplyEvent:(NSAppleEventDescriptor *)reply {
    NSString *url = [event paramDescriptorForKeyword:keyDirectObject].stringValue;
    if (url == nil) return;
    [g_link_lock lock];
    g_link = [url copy];
    [g_link_lock unlock];
    [NSApp activateIgnoringOtherApps:YES];
}
@end

static SpoonLinkHandler *g_link_handler = nil;

/// The spoon:// link opened since the last call, copied into `out` (UTF-8, NUL-terminated);
/// returns its length, or 0 when none came.
int32_t spoon_take_link(uint8_t *out, size_t cap) {
    if (g_link_lock == nil || cap == 0) return 0;
    [g_link_lock lock];
    NSString *link = g_link;
    g_link = nil;
    [g_link_lock unlock];
    if (link == nil) return 0;
    NSUInteger used = 0;
    [link getBytes:out maxLength:cap - 1 usedLength:&used encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, link.length) remainingRange:NULL];
    out[used] = 0;
    return (int32_t)used;
}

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
    if ([app_menu indexOfItemWithTitle:@"Settings…"] < 0) {
        NSMenuItem *settings = [[NSMenuItem alloc] initWithTitle:@"Settings…" action:@selector(openSettings:) keyEquivalent:@","];
        settings.target = g_menu_target;
        [app_menu insertItem:settings atIndex:2];
        [app_menu insertItem:[NSMenuItem separatorItem] atIndex:3];
    }

    if ([app_menu indexOfItemWithTitle:@"Lock Screen"] < 0) {
        NSMenuItem *lock = [[NSMenuItem alloc] initWithTitle:@"Lock Screen" action:@selector(passToSystem:) keyEquivalent:@"q"];
        lock.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagControl;
        lock.target = g_menu_target;
        lock.hidden = YES;
        lock.allowsKeyEquivalentWhenHidden = YES;
        [app_menu addItem:lock];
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

/// Adds About Spoon and View > Show Ignored Items once pkg/ui has built the menu bar, and starts
/// taking spoon:// links.
int32_t spoon_install_menus(void) {
    [NSApplication sharedApplication];
    g_menu_target = [[SpoonMenuTarget alloc] init];
    // Before the app finishes launching, so a link that launched Spoon is not lost.
    g_link_lock = [[NSLock alloc] init];
    g_link_handler = [[SpoonLinkHandler alloc] init];
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_link_handler
                                                     andSelector:@selector(getURL:withReplyEvent:)
                                                   forEventClass:kInternetEventClass
                                                      andEventID:kAEGetURL];
    dispatch_async(dispatch_get_main_queue(), ^{
        add_items(50);
    });
    return 1;
}

/// 1 while View > Show Ignored Items is checked.
int32_t spoon_show_ignored(void) {
    return atomic_load(&g_show_ignored);
}

/// 1 once after Spoon > Settings… was chosen.
int32_t spoon_take_settings(void) {
    return atomic_exchange(&g_open_settings, 0);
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

// ---- Label printer ------------------------------------------------------------------------
//
// Prints one label at a time on a NIIMBOT D11 (or D11S, D110) over Bluetooth LE. NIIMBOT does
// not publish the protocol; this follows the reverse-engineered one in niimbluelib
// (github.com/MultiMote/niimbluelib), whose OldD11PrintTask and D110PrintTask are the two
// sequences these printers take. Frames are 55 55 cmd len data xor AA AA on one GATT
// characteristic that both takes writes and sends notifications.
//
// spoon_label_print returns at once: the printing runs on a queue of its own, so it never holds
// up the window or a copy or burn, and the window polls spoon_label_status for how it went.

#import <CoreBluetooth/CoreBluetooth.h>

enum { LABEL_IDLE = 0, LABEL_WORKING = 1, LABEL_PRINTED = 2, LABEL_FAILED = 3 };

// The D11's print head is 96 dots (12 mm) across, at 8 dots per mm.
#define HEAD_DOTS 96
#define DOTS_PER_MM 8

static NSLock *g_label_lock = nil;
static int g_label_state = LABEL_IDLE;
static NSString *g_label_message = @"";

static void label_init(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ g_label_lock = [[NSLock alloc] init]; });
}

// What happened on the last print, step by step, in label-printer.log beside the catalog: the
// devices the scan saw, the printer's services, and every request and reply.
static NSFileHandle *g_label_log = nil;

static NSString *label_log_path(void) {
    NSString *home = NSProcessInfo.processInfo.environment[@"SPOON_HOME"];
    if (home.length == 0) home = [NSHomeDirectory() stringByAppendingPathComponent:@"Spoon"];
    return [home stringByAppendingPathComponent:@"label-printer.log"];
}

static void label_log_open(void) {
    NSString *path = label_log_path();
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    [NSData.data writeToFile:path atomically:NO];
    g_label_log = [NSFileHandle fileHandleForWritingAtPath:path];
}

static void label_log(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void label_log(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSString *stamp = [NSISO8601DateFormatter stringFromDate:NSDate.date timeZone:NSTimeZone.localTimeZone
                                               formatOptions:NSISO8601DateFormatWithTime | NSISO8601DateFormatWithFractionalSeconds];
    [g_label_log writeData:[[NSString stringWithFormat:@"%@  %@\n", stamp, line] dataUsingEncoding:NSUTF8StringEncoding]];
}

static NSString *hex(NSData *d) {
    NSMutableString *out = [NSMutableString string];
    const uint8_t *b = d.bytes;
    for (NSUInteger i = 0; i < d.length && i < 64; i++) [out appendFormat:@"%02X ", b[i]];
    if (d.length > 64) [out appendFormat:@"… (%lu bytes)", (unsigned long)d.length];
    return out;
}

static NSString *const NIIMBOT_SERVICE = @"E7810A71-73AE-499D-8C15-FAA9AEF0C3F2";
static NSString *const NIIMBOT_CHANNEL = @"BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F";

static void label_set(int state, NSString *message) {
    label_init();
    [g_label_lock lock];
    g_label_state = state;
    g_label_message = [message copy];
    [g_label_lock unlock];
}

/// The newline-separated fields Spoon passes: the QR code's text, the title, then detail lines.
static NSArray<NSString *> *label_fields(const uint8_t *bytes, size_t len) {
    NSString *s = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
    return [s ?: @"" componentsSeparatedByString:@"\n"];
}

/// Draws `text` at `y` (from the top) within `width` points, shrinking the font from `size` down
/// to `min_size` to fit and cutting the end off if it still does not. Returns the line's height.
static CGFloat draw_line(NSString *text, CGFloat x, CGFloat y, CGFloat width, CGFloat size, CGFloat min_size, NSFontWeight weight) {
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attrs = nil;
    for (CGFloat s = size; s >= min_size; s -= 1) {
        attrs = @{ NSFontAttributeName: [NSFont systemFontOfSize:s weight:weight],
                   NSForegroundColorAttributeName: NSColor.blackColor,
                   NSParagraphStyleAttributeName: para };
        if ([text sizeWithAttributes:attrs].width <= width) break;
    }
    NSFont *font = attrs[NSFontAttributeName];
    CGFloat h = ceil(font.ascender - font.descender);
    [text drawWithRect:NSMakeRect(x, y, width, h)
               options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
            attributes:attrs];
    return h;
}

/// The label as it reads, `length_mm` long and the head's 96 dots tall, in 8-bit gray (0 is
/// black), already cut to pure black and white the way the printer prints it.
static CGContextRef label_render(NSArray<NSString *> *fields, int length_mm) {
    int w = length_mm * DOTS_PER_MM, h = HEAD_DOTS;
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, (size_t)w, gray, (CGBitmapInfo)kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    if (ctx == NULL) return NULL;
    CGContextSetGrayFillColor(ctx, 1, 1);
    CGContextFillRect(ctx, CGRectMake(0, 0, w, h));

    NSString *qr_text = fields.count > 0 ? fields[0] : @"";
    // Two millimetres at each end, where the printer starts and stops the label.
    CGFloat margin = 2 * DOTS_PER_MM, x = margin, edge = 5;

    // The QR code, square on the left, with whole dots per module so it stays sharp. Drawn
    // before the text's flip so it is not mirrored.
    CIFilter *qr = [CIFilter filterWithName:@"CIQRCodeGenerator"];
    if (qr_text.length > 0 && qr != nil && w - 2 * margin >= 200) {
        [qr setValue:[qr_text dataUsingEncoding:NSUTF8StringEncoding] forKey:@"inputMessage"];
        [qr setValue:@"M" forKey:@"inputCorrectionLevel"];
        CIImage *code = qr.outputImage;
        CIContext *ci = [CIContext contextWithOptions:@{ kCIContextUseSoftwareRenderer: @YES }];
        CGImageRef img = code ? [ci createCGImage:code fromRect:code.extent] : NULL;
        if (img != NULL) {
            size_t modules = CGImageGetWidth(img);
            size_t scale = (size_t)(h - 2 * 4) / modules;
            if (scale >= 2) {
                CGFloat side = (CGFloat)(modules * scale);
                CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
                CGContextDrawImage(ctx, CGRectMake(x, (h - side) / 2, side, side), img);
                x += side + 8;
            }
            CGImageRelease(img);
        }
    }

    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx, 0, h);
    CGContextScaleCTM(ctx, 1, -1);
    NSGraphicsContext *g = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:YES];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = g;
    CGFloat width = w - margin - x, y = edge - 2;
    NSUInteger details = fields.count > 2 ? fields.count - 2 : 0;
    // The title gets what the detail lines leave: up to three of them at about 2.3 mm a line.
    CGFloat detail_size = details >= 3 ? 17 : 19;
    CGFloat title_size = details >= 3 ? 30 : details == 2 ? 34 : 44;
    if (fields.count > 1) y += draw_line(fields[1], x, y, width, title_size, 18, NSFontWeightBold) - 3;
    for (NSUInteger i = 2; i < fields.count && i < 5; i++) {
        y += draw_line(fields[i], x, y, width, detail_size, 13, NSFontWeightSemibold) - 2;
    }
    [NSGraphicsContext restoreGraphicsState];
    CGContextRestoreGState(ctx);

    // A thermal head prints a dot or not: anything darker than mid-gray is a dot.
    uint8_t *px = CGBitmapContextGetData(ctx);
    size_t bpr = CGBitmapContextGetBytesPerRow(ctx);
    for (int r = 0; r < h; r++) {
        for (int c = 0; c < w; c++) {
            uint8_t *p = &px[(size_t)r * bpr + (size_t)c];
            *p = *p < 150 ? 0 : 255;
        }
    }
    return ctx;
}

/// Writes the label as Spoon would print it to `path` as a PNG, for checking a layout without a
/// printer. Returns 1, or 0 when it could not.
int32_t spoon_label_png(const uint8_t *fields, size_t fields_len, int32_t length_mm, const uint8_t *path, size_t path_len) {
    @autoreleasepool {
        CGContextRef ctx = label_render(label_fields(fields, fields_len), length_mm);
        if (ctx == NULL) return 0;
        CGImageRef img = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
        CGImageRelease(img);
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        NSString *to = [[NSString alloc] initWithBytes:path length:path_len encoding:NSUTF8StringEncoding];
        return to != nil && [png writeToFile:to atomically:YES] ? 1 : 0;
    }
}

/// One printer line (one dot row across the head, in feed order): 12 bytes, most significant
/// bit first, a set bit printing a dot.
typedef struct { uint8_t bits[HEAD_DOTS / 8]; } LabelRow;

/// The label turned for the printer, which feeds it lengthwise: row r is column r of the
/// picture, read from its bottom edge to its top (niimbluelib's "left" print direction).
static NSData *label_rows(CGContextRef ctx) {
    size_t w = CGBitmapContextGetWidth(ctx), h = CGBitmapContextGetHeight(ctx);
    size_t bpr = CGBitmapContextGetBytesPerRow(ctx);
    const uint8_t *px = CGBitmapContextGetData(ctx);
    NSMutableData *rows = [NSMutableData dataWithLength:w * sizeof(LabelRow)];
    LabelRow *out = rows.mutableBytes;
    for (size_t r = 0; r < w; r++) {
        for (size_t c = 0; c < (size_t)HEAD_DOTS && c < h; c++) {
            if (px[(h - 1 - c) * bpr + r] == 0) out[r].bits[c / 8] |= (uint8_t)(0x80 >> (c % 8));
        }
    }
    return rows;
}

static NSData *frame(uint8_t cmd, NSData *data) {
    NSMutableData *f = [NSMutableData dataWithCapacity:data.length + 7];
    uint8_t head[4] = { 0x55, 0x55, cmd, (uint8_t)data.length };
    [f appendBytes:head length:4];
    [f appendData:data];
    uint8_t x = cmd ^ (uint8_t)data.length;
    const uint8_t *d = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) x ^= d[i];
    uint8_t tail[3] = { x, 0xAA, 0xAA };
    [f appendBytes:tail length:3];
    return f;
}

static NSData *bytes_of(const uint8_t *b, size_t n) { return [NSData dataWithBytes:b length:n]; }

/// The packets that send the picture: runs of blank rows as one 0x84, rows with a few dots as
/// their positions (0x83), others as bitmaps (0x85). Repeated rows are sent once with a count.
static NSArray<NSData *> *image_packets(NSData *rows_data) {
    NSMutableArray<NSData *> *out = [NSMutableArray array];
    const LabelRow *rows = rows_data.bytes;
    size_t n = rows_data.length / sizeof(LabelRow);
    static const LabelRow blank = { { 0 } };
    size_t r = 0;
    while (r < n) {
        size_t run = 1;
        while (r + run < n && run < 255 && memcmp(&rows[r + run], &rows[r], sizeof(LabelRow)) == 0) run++;
        uint8_t pos[2] = { (uint8_t)(r >> 8), (uint8_t)r };
        if (memcmp(&rows[r], &blank, sizeof(LabelRow)) == 0) {
            uint8_t d[3] = { pos[0], pos[1], (uint8_t)run };
            [out addObject:frame(0x84, bytes_of(d, 3))];
        } else {
            // Dots per third of the head (4 bytes each), which the printer checks.
            uint8_t counts[3] = { 0, 0, 0 };
            int total = 0;
            for (int b = 0; b < HEAD_DOTS / 8; b++) {
                int k = __builtin_popcount(rows[r].bits[b]);
                counts[b / 4] += (uint8_t)k;
                total += k;
            }
            NSMutableData *d = [NSMutableData dataWithBytes:pos length:2];
            [d appendBytes:counts length:3];
            uint8_t rep = (uint8_t)run;
            [d appendBytes:&rep length:1];
            if (total <= 6) {
                for (int c = 0; c < HEAD_DOTS; c++) {
                    if (rows[r].bits[c / 8] & (0x80 >> (c % 8))) {
                        uint8_t at[2] = { 0, (uint8_t)c };
                        [d appendBytes:at length:2];
                    }
                }
                [out addObject:frame(0x83, d)];
            } else {
                [d appendBytes:rows[r].bits length:sizeof(LabelRow)];
                [out addObject:frame(0x85, d)];
            }
        }
        r += run;
    }
    return out;
}

static NSString *printer_error(uint8_t code) {
    switch (code) {
        case 0x01: return @"the printer's lid is open";
        case 0x02: case 0x08: return @"the printer is out of labels";
        case 0x03: return @"the printer's battery is low; charge it";
        case 0x06: return @"the printer did not accept the label data";
        case 0x07: return @"the printer is too hot; let it cool";
        case 0x09: return @"the printer is busy";
        case 0x10: case 0x1c: return @"the printer does not recognise the label roll";
        default: return [NSString stringWithFormat:@"the printer reported error %d", code];
    }
}

@interface SpoonLabelPrinter : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

@implementation SpoonLabelPrinter {
    dispatch_queue_t _queue;
    dispatch_semaphore_t _event;
    dispatch_semaphore_t _writable;
    CBCentralManager *_central;
    CBPeripheral *_peripheral;
    CBCharacteristic *_channel;
    BOOL _connected, _subscribed, _gone, _no_channel;
    NSInteger _services_left;           // services whose characteristics are still being listed
    NSMutableSet<NSUUID *> *_seen;      // devices the scan has logged
    NSString *_name;
    NSMutableData *_rx;
    NSMutableArray<NSData *> *_packets; // whole frames, oldest first
    int _page_index;                    // the last page number the printer announced (0xE0)
}

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.cmorrell.spoon.label-printer", DISPATCH_QUEUE_SERIAL);
        _event = dispatch_semaphore_create(0);
        _writable = dispatch_semaphore_create(0);
        _rx = [NSMutableData data];
        _packets = [NSMutableArray array];
        _seen = [NSMutableSet set];
    }
    return self;
}

static dispatch_time_t after_ms(int64_t ms) { return dispatch_time(DISPATCH_TIME_NOW, ms * (int64_t)NSEC_PER_MSEC); }

/// Waits for `done` to hold, checking each time a delegate callback signals, for up to `ms`.
- (BOOL)waitFor:(BOOL (^)(void))done ms:(int64_t)ms {
    dispatch_time_t until = after_ms(ms);
    while (YES) {
        __block BOOL ok = NO;
        dispatch_sync(_queue, ^{ ok = done(); });
        if (ok) return YES;
        if (dispatch_semaphore_wait(_event, until) != 0) {
            dispatch_sync(_queue, ^{ ok = done(); });
            return ok;
        }
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    label_log(@"Bluetooth state %ld", (long)central.state);
    dispatch_semaphore_signal(_event);
}

/// A NIIMBOT printer: its name starts with D11 (D11, D11S, D110), or it advertises their service.
static BOOL is_printer(NSString *name, NSArray<CBUUID *> *services) {
    return [name hasPrefix:@"D11"] || [services containsObject:[CBUUID UUIDWithString:NIIMBOT_SERVICE]];
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)p advertisementData:(NSDictionary *)ad RSSI:(NSNumber *)rssi {
    NSString *name = ad[CBAdvertisementDataLocalNameKey] ?: p.name;
    NSArray<CBUUID *> *services = ad[CBAdvertisementDataServiceUUIDsKey];
    if (name.length > 0 && ![_seen containsObject:p.identifier]) {
        [_seen addObject:p.identifier];
        label_log(@"saw %@ (RSSI %@, services %@)", name, rssi, services);
    }
    if (_peripheral != nil || !is_printer(name, services)) return;
    _peripheral = p;
    _name = name;
    [central stopScan];
    dispatch_semaphore_signal(_event);
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)p {
    _connected = YES;
    label_log(@"connected to %@", p.name);
    p.delegate = self;
    [p discoverServices:nil];
    dispatch_semaphore_signal(_event);
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)p error:(NSError *)error {
    label_log(@"could not connect: %@", error);
    _gone = YES;
    dispatch_semaphore_signal(_event);
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)p error:(NSError *)error {
    label_log(@"disconnected: %@", error);
    _gone = YES;
    dispatch_semaphore_signal(_event);
}

- (void)peripheral:(CBPeripheral *)p didDiscoverServices:(NSError *)error {
    label_log(@"services %@ (error %@)", p.services, error);
    // Every service but the standard ones every device has: older printers may use a short
    // 16-bit UUID of their own.
    NSArray *standard = @[ [CBUUID UUIDWithString:@"1800"], [CBUUID UUIDWithString:@"1801"],
                           [CBUUID UUIDWithString:@"180A"], [CBUUID UUIDWithString:@"180F"] ];
    _services_left = 0;
    for (CBService *s in p.services) {
        if ([standard containsObject:s.UUID]) continue;
        _services_left++;
        [p discoverCharacteristics:nil forService:s];
    }
    if (_services_left == 0) {
        _no_channel = YES;
        dispatch_semaphore_signal(_event);
    }
}

/// Picks the channel once every service has listed its characteristics, preferring the one
/// NIIMBOT printers use, so a look-alike characteristic in another service is not taken first.
- (void)peripheral:(CBPeripheral *)p didDiscoverCharacteristicsForService:(CBService *)s error:(NSError *)error {
    for (CBCharacteristic *c in s.characteristics) label_log(@"  %@ in %@: properties 0x%lx", c.UUID, s.UUID, (unsigned long)c.properties);
    if (--_services_left > 0) return;
    CBUUID *known = [CBUUID UUIDWithString:NIIMBOT_CHANNEL];
    for (CBService *service in p.services) {
        for (CBCharacteristic *c in service.characteristics) {
            BOOL fits = (c.properties & CBCharacteristicPropertyNotify) &&
                        (c.properties & (CBCharacteristicPropertyWriteWithoutResponse | CBCharacteristicPropertyWrite));
            if (fits && (_channel == nil || [c.UUID isEqual:known])) _channel = c;
        }
    }
    if (_channel == nil) {
        label_log(@"no characteristic both notifies and takes writes");
        _no_channel = YES;
        dispatch_semaphore_signal(_event);
        return;
    }
    label_log(@"using %@", _channel.UUID);
    [p setNotifyValue:YES forCharacteristic:_channel];
}

- (void)peripheral:(CBPeripheral *)p didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)c error:(NSError *)error {
    label_log(@"notifications on %@: %d (error %@)", c.UUID, c.isNotifying, error);
    if (error == nil && c.isNotifying) _subscribed = YES;
    else _no_channel = YES;
    dispatch_semaphore_signal(_event);
}

/// Notifications do not line up with frames: one can hold several, or part of one.
- (void)peripheral:(CBPeripheral *)p didUpdateValueForCharacteristic:(CBCharacteristic *)c error:(NSError *)error {
    if (c.value == nil) return;
    label_log(@"<- %@", hex(c.value));
    [_rx appendData:c.value];
    while (YES) {
        const uint8_t *b = _rx.bytes;
        NSUInteger n = _rx.length, start = 0;
        while (start + 1 < n && !(b[start] == 0x55 && b[start + 1] == 0x55)) start++;
        if (start > 0) {
            [_rx replaceBytesInRange:NSMakeRange(0, start) withBytes:NULL length:0];
            continue;
        }
        if (n < 7) break;
        NSUInteger size = (NSUInteger)b[3] + 7;
        if (n < size) break;
        NSData *f = [_rx subdataWithRange:NSMakeRange(0, size)];
        [_rx replaceBytesInRange:NSMakeRange(0, size) withBytes:NULL length:0];
        const uint8_t *fb = f.bytes;
        if (fb[2] == 0xE0 && fb[3] >= 2) _page_index = (fb[4] << 8) | fb[5];
        [_packets addObject:f];
    }
    dispatch_semaphore_signal(_event);
}

- (void)peripheralIsReadyToSendWriteWithoutResponse:(CBPeripheral *)p {
    dispatch_semaphore_signal(_writable);
}

/// Writes raw bytes, in pieces the link takes, then pauses 10 ms as niimbluelib does.
- (BOOL)write:(NSData *)bytes {
    __block NSUInteger max = 20;
    dispatch_sync(_queue, ^{ max = MAX((NSUInteger)20, [self->_peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithoutResponse]); });
    for (NSUInteger at = 0; at < bytes.length; at += max) {
        NSData *piece = [bytes subdataWithRange:NSMakeRange(at, MIN(max, bytes.length - at))];
        for (int tries = 0;; tries++) {
            __block BOOL sent = NO, gone = NO;
            dispatch_sync(_queue, ^{
                gone = self->_gone;
                BOOL quiet = (self->_channel.properties & CBCharacteristicPropertyWriteWithoutResponse) != 0;
                if (!gone && (!quiet || self->_peripheral.canSendWriteWithoutResponse)) {
                    [self->_peripheral writeValue:piece forCharacteristic:self->_channel
                                             type:quiet ? CBCharacteristicWriteWithoutResponse : CBCharacteristicWriteWithResponse];
                    sent = YES;
                }
            });
            if (gone) return NO;
            if (sent) break;
            if (tries > 20) return NO;
            dispatch_semaphore_wait(_writable, after_ms(100));
        }
    }
    usleep(10 * 1000);
    return YES;
}

/// Sends a request and waits up to `ms` for a frame with command `reply` (or an error frame).
/// Returns the reply's data; nil on a timeout, with `*error` set when the printer refused.
- (NSData *)send:(uint8_t)cmd data:(NSData *)data reply:(uint8_t)reply ms:(int64_t)ms error:(NSString **)error {
    dispatch_sync(_queue, ^{
        // Only replies to this request count; keep nothing older.
        [self->_packets removeAllObjects];
    });
    NSData *f = frame(cmd, data);
    if (cmd == 0xC1) {
        NSMutableData *c = [NSMutableData dataWithBytes:"\x03" length:1];
        [c appendData:f];
        f = c;
    }
    label_log(@"-> %@", hex(f));
    if (![self write:f]) {
        if (error) *error = @"the connection to the printer dropped";
        return nil;
    }
    __block NSData *got = nil;
    __block NSString *failed = nil;
    [self waitFor:^BOOL {
        if (self->_gone) {
            failed = @"the connection to the printer dropped";
            return YES;
        }
        while (self->_packets.count > 0) {
            NSData *p = self->_packets.firstObject;
            [self->_packets removeObjectAtIndex:0];
            const uint8_t *b = p.bytes;
            if (b[2] == reply) {
                got = [p subdataWithRange:NSMakeRange(4, b[3])];
                return YES;
            }
            if (b[2] == 0xDB && b[3] >= 1) {
                failed = printer_error(b[4]);
                return YES;
            }
            if (b[2] == 0x00) {
                failed = [NSString stringWithFormat:@"the printer does not support command 0x%02X", cmd];
                return YES;
            }
        }
        return NO;
    } ms:ms];
    if (error) *error = failed;
    return failed ? nil : got;
}

static NSData *one(uint8_t v) { return [NSData dataWithBytes:&v length:1]; }

/// Prints `rows` (one LabelRow per dot row). Returns nil, or what went wrong.
- (NSString *)printRows:(NSData *)rows density:(int)density {
    // Bluetooth: macOS asks the person the first time; without leave there is nothing to do.
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:_queue options:@{ CBCentralManagerOptionShowPowerAlertKey: @NO }];
    [self waitFor:^BOOL { return self->_central.state != CBManagerStateUnknown && self->_central.state != CBManagerStateResetting; } ms:30000];
    switch (_central.state) {
        case CBManagerStatePoweredOn: break;
        case CBManagerStatePoweredOff: return @"Bluetooth is off. Turn it on in Control Center and print again.";
        case CBManagerStateUnauthorized: return @"Spoon may not use Bluetooth. Allow it in System Settings › Privacy & Security › Bluetooth, then print again.";
        case CBManagerStateUnsupported: return @"This Mac has no Bluetooth LE.";
        default: return @"Bluetooth did not start. Try again in a moment.";
    }

    label_set(LABEL_WORKING, @"Looking for the label printer…");
    dispatch_sync(_queue, ^{
        // A printer already connected to this Mac (paired in System Settings, or held by
        // another app) does not advertise, so a scan never sees it.
        NSArray<CBPeripheral *> *held = [self->_central retrieveConnectedPeripheralsWithServices:@[ [CBUUID UUIDWithString:NIIMBOT_SERVICE] ]];
        label_log(@"already connected: %@", held);
        if (held.count > 0) {
            self->_peripheral = held.firstObject;
            self->_name = held.firstObject.name ?: @"the label printer";
            return;
        }
        [self->_central scanForPeripheralsWithServices:nil options:@{ CBCentralManagerScanOptionAllowDuplicatesKey: @YES }];
    });
    if (![self waitFor:^BOOL { return self->_peripheral != nil; } ms:20000]) {
        dispatch_sync(_queue, ^{ [self->_central stopScan]; });
        __block NSUInteger seen = 0;
        dispatch_sync(_queue, ^{ seen = self->_seen.count; });
        return [NSString stringWithFormat:@"No D11 label printer found (Bluetooth saw %lu other device%@). Turn it on and bring it near the Mac. If the NIIMBOT app on your phone is connected to it, disconnect it there first.", (unsigned long)seen, seen == 1 ? @"" : @"s"];
    }
    label_log(@"found %@", _name);

    label_set(LABEL_WORKING, [NSString stringWithFormat:@"Connecting to %@…", _name]);
    dispatch_sync(_queue, ^{ [self->_central connectPeripheral:self->_peripheral options:nil]; });
    BOOL ready = [self waitFor:^BOOL { return self->_subscribed || self->_gone || self->_no_channel; } ms:20000];
    if (!ready || _gone || !_subscribed) {
        NSString *why = !_connected ? @"it did not accept the connection"
                      : _no_channel ? @"it has no channel Spoon knows how to talk on"
                      : _gone ? @"it dropped the connection"
                      : @"it did not finish setting up the connection";
        return [NSString stringWithFormat:@"Could not connect to %@: %@. Turn it off and on, then print again.", _name, why];
    }

    NSString *err = nil;
    NSData *r = nil;
    for (int tries = 0; tries < 3 && r == nil; tries++) {
        r = [self send:0xC1 data:one(1) reply:0xC2 ms:1500 error:&err];
    }
    if (r == nil || r.length < 1) return [NSString stringWithFormat:@"%@ did not answer: %@.", _name, err ?: @"no reply"];
    uint8_t connect_result = ((const uint8_t *)r.bytes)[0];

    // Model 512 is the D11, 514 the D11S, 2304 and 2305 the D110; others print differently.
    int model = 0;
    NSData *m = [self send:0x40 data:one(8) reply:0x48 ms:1500 error:NULL];
    if (m.length == 1) model = ((const uint8_t *)m.bytes)[0] << 8;
    if (m.length >= 2) model = (((const uint8_t *)m.bytes)[0] << 8) | ((const uint8_t *)m.bytes)[1];
    if (model != 0 && model != 512 && model != 514 && model != 2304 && model != 2305) {
        return [NSString stringWithFormat:@"%@ (model %d) is not a D11 or D110, which is all Spoon knows how to print on.", _name, model];
    }
    // A D11 that answers Connect with 2 has the D110's firmware; it also sends the page width.
    BOOL d110 = model == 2304 || model == 2305 || (model == 512 && connect_result == 2);

    label_set(LABEL_WORKING, [NSString stringWithFormat:@"Printing on %@…", _name]);
    uint16_t n = (uint16_t)(rows.length / sizeof(LabelRow));
    struct { uint8_t cmd, reply; NSData *data; BOOL optional; } setup[] = {
        { 0x21, 0x31, one((uint8_t)density), NO },   // density, 1 to 3
        { 0x23, 0x33, one(1), NO },                  // labels with gaps
        { 0x01, 0x02, one(1), NO },                  // print start
        { 0x20, 0x30, one(1), YES },                 // clear the print buffer (old D11 needs it)
        { 0x03, 0x04, one(1), NO },                  // page start
        { 0x13, 0x14, d110 ? [NSData dataWithBytes:(uint8_t[]){ n >> 8, n & 0xff, 0, HEAD_DOTS } length:4]
                          : [NSData dataWithBytes:(uint8_t[]){ n >> 8, n & 0xff } length:2], NO },
        { 0x15, 0x16, [NSData dataWithBytes:(uint8_t[]){ 0, 1 } length:2], NO }, // one copy
    };
    for (size_t i = 0; i < sizeof setup / sizeof setup[0]; i++) {
        NSString *e = nil;
        NSData *got = [self send:setup[i].cmd data:setup[i].data reply:setup[i].reply ms:2000 error:&e];
        if (got == nil && !setup[i].optional) {
            [self send:0xF3 data:one(1) reply:0xF4 ms:1000 error:NULL];
            return [NSString stringWithFormat:@"The label did not print: %@.", e ?: @"the printer stopped answering"];
        }
        if (got.length >= 1 && ((const uint8_t *)got.bytes)[0] == 0 && (setup[i].cmd == 0x01 || setup[i].cmd == 0x03)) {
            [self send:0xF3 data:one(1) reply:0xF4 ms:1000 error:NULL];
            return @"The printer would not start the label. Check that the lid is closed and a roll is loaded.";
        }
    }
    for (NSData *p in image_packets(rows)) {
        if (![self write:p]) return @"The connection to the printer dropped while sending the label.";
    }
    NSString *e = nil;
    if ([self send:0xE3 data:one(1) reply:0xE4 ms:10000 error:&e] == nil) {
        [self send:0xF3 data:one(1) reply:0xF4 ms:1000 error:NULL];
        return [NSString stringWithFormat:@"The label did not print: %@.", e ?: @"the printer stopped answering"];
    }

    // Done when the printer says page 1 is out: the old D11 announces it (0xE0); the D110 says
    // so when asked (0xA3). Ending the job before that cuts the label short.
    BOOL out = NO;
    for (int i = 0; i < 60 && !out; i++) {
        __block int page = 0;
        dispatch_sync(_queue, ^{ page = self->_page_index; });
        if (page >= 1) break;
        NSString *se = nil;
        NSData *st = [self send:0xA3 data:one(1) reply:0xB3 ms:400 error:&se];
        if (se != nil && ![se hasPrefix:@"the printer does not support"]) {
            [self send:0xF3 data:one(1) reply:0xF4 ms:1000 error:NULL];
            return [NSString stringWithFormat:@"The label did not print: %@.", se];
        }
        if (st.length >= 2 && ((((const uint8_t *)st.bytes)[0] << 8) | ((const uint8_t *)st.bytes)[1]) >= 1) out = YES;
        if (st.length == 10 && ((const uint8_t *)st.bytes)[6] != 0) {
            [self send:0xF3 data:one(1) reply:0xF4 ms:1000 error:NULL];
            return [NSString stringWithFormat:@"The label did not print: %@.", printer_error(((const uint8_t *)st.bytes)[6])];
        }
        dispatch_sync(_queue, ^{ page = self->_page_index; });
        if (page >= 1) break;
        if (!out) usleep(300 * 1000);
    }
    [self send:0xF3 data:one(1) reply:0xF4 ms:2000 error:NULL];
    return nil;
}

- (void)disconnect {
    dispatch_sync(_queue, ^{
        if (self->_peripheral != nil) [self->_central cancelPeripheralConnection:self->_peripheral];
    });
}
@end

static atomic_int g_label_busy = 0;

/// For testing the print flow without a printer: with SPOON_FAKE_PRINTER set, a label takes
/// two seconds and lands in label-printer.png beside label-printer.log; set to "fail", it fails.
static NSString *fake_print(NSArray<NSString *> *fields, int length_mm, NSString *mode) {
    label_log(@"fake printer (%@)", mode);
    label_set(LABEL_WORKING, @"Printing on the fake printer…");
    NSString *png = [label_log_path().stringByDeletingPathExtension stringByAppendingPathExtension:@"png"];
    NSData *f = [[fields componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *p = [png dataUsingEncoding:NSUTF8StringEncoding];
    spoon_label_png(f.bytes, f.length, length_mm, p.bytes, p.length);
    sleep(2);
    return [mode isEqualToString:@"fail"] ? @"The fake printer failed, as SPOON_FAKE_PRINTER=fail asks." : nil;
}

/// Starts printing a label: `fields` holds newline-separated text (the QR code's text, the
/// title, then up to three detail lines), `length_mm` is the label's length and `density` 1 to 3.
/// Returns 1 when it started, 0 while another label is still printing.
int32_t spoon_label_print(const uint8_t *fields, size_t fields_len, int32_t length_mm, int32_t density) {
    int expected = 0;
    if (!atomic_compare_exchange_strong(&g_label_busy, &expected, 1)) return 0;
    NSArray<NSString *> *f = label_fields(fields, fields_len);
    NSString *title = f.count > 1 ? f[1] : @"label";
    label_set(LABEL_WORKING, [NSString stringWithFormat:@"Printing %@…", title]);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            CGContextRef ctx = label_render(f, length_mm);
            NSString *failure = @"Could not draw the label.";
            if (ctx != NULL) {
                NSData *rows = label_rows(ctx);
                CGContextRelease(ctx);
                label_log_open();
                label_log(@"printing %@ (%d mm)", title, length_mm);
                NSString *fake = NSProcessInfo.processInfo.environment[@"SPOON_FAKE_PRINTER"];
                if (fake.length > 0) {
                    failure = fake_print(f, length_mm, fake);
                } else {
                    SpoonLabelPrinter *printer = [[SpoonLabelPrinter alloc] init];
                    failure = [printer printRows:rows density:density < 1 ? 1 : density > 3 ? 3 : density];
                    [printer disconnect];
                }
            }
            label_log(@"done: %@", failure ?: @"printed");
            [g_label_log closeFile];
            g_label_log = nil;
            if (failure == nil) {
                label_set(LABEL_PRINTED, [NSString stringWithFormat:@"Printed the label for %@.", title]);
            } else {
                label_set(LABEL_FAILED, failure);
            }
            atomic_store(&g_label_busy, 0);
        }
    });
    return 1;
}

/// How the last label went: LABEL_IDLE (none yet), LABEL_WORKING, LABEL_PRINTED or
/// LABEL_FAILED, with a sentence about it in `out` (UTF-8, NUL-terminated, cut to fit).
int32_t spoon_label_status(uint8_t *out, size_t cap) {
    label_init();
    [g_label_lock lock];
    int state = g_label_state;
    NSString *msg = g_label_message;
    [g_label_lock unlock];
    if (cap > 0) {
        NSUInteger used = 0;
        [msg getBytes:out maxLength:cap - 1 usedLength:&used encoding:NSUTF8StringEncoding options:0 range:NSMakeRange(0, msg.length) remainingRange:NULL];
        out[used] = 0;
    }
    return state;
}
