#import "Foundation.h"
#import <dlfcn.h>
@import ScreenCaptureKit;

#pragma mark - SkyLight lazy load

CGSHWCaptureWindowListFn         gCGSHWCaptureWindowList = NULL;
CGSMainConnectionIDFn            gCGSMainConnectionID    = NULL;
SLPSSetFrontProcessWithOptionsFn gSLPSSetFrontProcess    = NULL;
SLPSPostEventRecordToFn          gSLPSPostEventRecordTo  = NULL;
CGSCopySpacesForWindowsFn          gCGSCopySpacesForWindows          = NULL;
CGSGetActiveSpaceFn                gCGSGetActiveSpace                = NULL;
CGSCopyManagedDisplaySpacesFn      gCGSCopyManagedDisplaySpaces      = NULL;

const uint32_t kCGSWindowCaptureNominalResolution     = 1u << 9;
const uint32_t kCGSWindowCaptureIgnoreGlobalClipShape = 1u << 11;
const uint32_t kSLPSUserGeneratedMode                 = 0x200;

void LoadSkyLight(void) {
    if (gCGSHWCaptureWindowList) return;
    void *h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
    if (!h) return;
    gCGSMainConnectionID     = (CGSMainConnectionIDFn)   dlsym(h, "CGSMainConnectionID");
    gCGSHWCaptureWindowList  = (CGSHWCaptureWindowListFn)dlsym(h, "CGSHWCaptureWindowList");
    gSLPSSetFrontProcess     = (SLPSSetFrontProcessWithOptionsFn)dlsym(h, "_SLPSSetFrontProcessWithOptions");
    gSLPSPostEventRecordTo   = (SLPSPostEventRecordToFn)dlsym(h, "SLPSPostEventRecordTo");
    gCGSCopySpacesForWindows = (CGSCopySpacesForWindowsFn)dlsym(h, "CGSCopySpacesForWindows");
    gCGSGetActiveSpace       = (CGSGetActiveSpaceFn)     dlsym(h, "CGSGetActiveSpace");
    gCGSCopyManagedDisplaySpaces = (CGSCopyManagedDisplaySpacesFn)
                                   dlsym(h, "CGSCopyManagedDisplaySpaces");
}

#pragma mark - AX value-copy helpers

NSString *AXCopyString(AXUIElementRef element, CFStringRef attr) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attr, &value) != kAXErrorSuccess || !value) return nil;
    NSString *result = nil;
    if (CFGetTypeID(value) == CFStringGetTypeID()) {
        result = [(__bridge NSString *)value copy];
    }
    CFRelease(value);
    return result;
}

NSURL *AXCopyURL(AXUIElementRef element, CFStringRef attr) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attr, &value) != kAXErrorSuccess || !value) return nil;
    NSURL *result = nil;
    if (CFGetTypeID(value) == CFURLGetTypeID()) {
        result = [(__bridge NSURL *)value copy];
    }
    CFRelease(value);
    return result;
}

BOOL AXCopyPoint(AXUIElementRef element, CGPoint *out) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, kAXPositionAttribute, &value) != kAXErrorSuccess || !value) return NO;
    BOOL ok = AXValueGetValue((AXValueRef)value, kAXValueCGPointType, out);
    CFRelease(value);
    return ok;
}

BOOL AXCopySize(AXUIElementRef element, CGSize *out) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, kAXSizeAttribute, &value) != kAXErrorSuccess || !value) return NO;
    BOOL ok = AXValueGetValue((AXValueRef)value, kAXValueCGSizeType, out);
    CFRelease(value);
    return ok;
}

BOOL AXCopyBool(AXUIElementRef element, CFStringRef attr, BOOL *out) {
    CFTypeRef value = NULL;
    if (AXUIElementCopyAttributeValue(element, attr, &value) != kAXErrorSuccess || !value) return NO;
    BOOL ok = NO;
    if (CFGetTypeID(value) == CFBooleanGetTypeID()) {
        *out = CFBooleanGetValue((CFBooleanRef)value);
        ok = YES;
    }
    CFRelease(value);
    return ok;
}

AXUIElementRef CopyFirstChildWithRole(AXUIElementRef parent, CFStringRef wantedRole) {
    CFArrayRef children = NULL;
    if (AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute, (CFTypeRef *)&children) != kAXErrorSuccess || !children) {
        return NULL;
    }
    AXUIElementRef found = NULL;
    for (CFIndex i = 0; i < CFArrayGetCount(children); i++) {
        AXUIElementRef child = (AXUIElementRef)CFArrayGetValueAtIndex(children, i);
        NSString *role = AXCopyString(child, kAXRoleAttribute);
        if (role && [role isEqualToString:(__bridge NSString *)wantedRole]) {
            CFRetain(child);
            found = child;
            break;
        }
    }
    CFRelease(children);
    return found;
}

#pragma mark - Coord conversion

CGFloat PrimaryScreenHeight(void) {
    return NSScreen.screens.firstObject.frame.size.height;
}

CGPoint CocoaToAX(NSPoint cocoaPoint) {
    return CGPointMake(cocoaPoint.x, PrimaryScreenHeight() - cocoaPoint.y);
}

CGPoint AXToCocoa(CGPoint axPoint) {
    return CGPointMake(axPoint.x, PrimaryScreenHeight() - axPoint.y);
}

NSScreen *ScreenContainingCocoaPoint(NSPoint cocoaPoint) {
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(cocoaPoint, s.frame)) return s;
    }
    return NSScreen.screens.firstObject;
}

NSScreen *ScreenContainingAXPoint(CGPoint axPoint) {
    CGPoint c = AXToCocoa(axPoint);
    return ScreenContainingCocoaPoint(NSMakePoint(c.x, c.y));
}

#pragma mark - Permissions

BOOL MPAccessibilityIsGranted(void) {
    // AXIsProcessTrusted() (no options) re-reads the live trust state, unlike
    // the WithOptions variant which can return a stale cached value within a
    // process — so onboarding sees the grant land without a relaunch.
    return AXIsProcessTrusted();
}

BOOL MPRequestAccessibilityPermission(void) {
    NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
}

// Ground-truth Screen Recording check via ScreenCaptureKit. Unlike
// CGPreflightScreenCaptureAccess — which caches its result for the lifetime
// of the process and so never flips to YES until relaunch —
// SCShareableContent reflects the *current* grant. We run the async API and
// block briefly on a semaphore so the onboarding poll timer can call it
// synchronously. Success (content returned, no error) means granted.
static BOOL MPScreenCaptureKitProbe(void) {
    if (@available(macOS 12.3, *)) {
        __block BOOL granted = NO;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [SCShareableContent
            getShareableContentWithCompletionHandler:^(SCShareableContent *content,
                                                       NSError *error) {
            granted = (content != nil && error == nil);
            dispatch_semaphore_signal(sem);
        }];
        // Bounded wait — the probe is fast when granted; when denied the
        // handler still fires with an error quickly. 1.5s is a safe cap.
        dispatch_semaphore_wait(sem,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
        return granted;
    }
    return CGPreflightScreenCaptureAccess();
}

BOOL MPScreenRecordingIsGranted(void) {
    // Fast path: once preflight reports granted it's authoritative.
    if (CGPreflightScreenCaptureAccess()) return YES;
    // Preflight says NO — it may be stale within this process. Confirm with
    // the real ScreenCaptureKit API so a just-granted permission is seen
    // without relaunching.
    return MPScreenCaptureKitProbe();
}

BOOL MPRequestScreenRecordingPermission(void) {
    if (CGPreflightScreenCaptureAccess()) return YES;
    // Ask the system for the permission (shows the prompt the first time)…
    CGRequestScreenCaptureAccess();
    // …and force-register via a real capture attempt so the app reliably
    // appears in Privacy → Screen Recording even if the request alone didn't
    // surface it.
    return MPScreenRecordingIsGranted();
}

void MPRelaunchApp(void) {
    NSString *path = [[NSBundle mainBundle] bundlePath];
    // Relaunch via `open` after we exit, so LaunchServices starts a fresh
    // process that picks up the just-granted Accessibility state.
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/bin/sh";
    task.arguments = @[ @"-c",
        [NSString stringWithFormat:
            @"sleep 0.3; /usr/bin/open -n \"%@\"", path] ];
    @try { [task launch]; } @catch (__unused NSException *e) {}
    [NSApp terminate:nil];
    // terminate: is async; ensure we don't fall through into app startup.
    exit(0);
}

#pragma mark - Onboarding window

// A rounded "pill" button used throughout the onboarding window. Draws a
// filled capsule with a hover highlight; `prominent` paints it in the accent
// color (used for Continue), otherwise a subtle translucent fill.
@interface MPRoundButton : NSButton
@property (nonatomic) BOOL prominent;
@end

@implementation MPRoundButton {
    BOOL _hovering;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.bordered = NO;
        self.wantsLayer = YES;
        self.bezelStyle = NSBezelStyleRegularSquare;
        self.focusRingType = NSFocusRingTypeNone;
        self.imagePosition = NSNoImage;
    }
    return self;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *ta in self.trackingAreas) [self removeTrackingArea:ta];
    NSTrackingArea *ta = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp
               owner:self userInfo:nil];
    [self addTrackingArea:ta];
}

- (void)mouseEntered:(NSEvent *__unused)e { _hovering = YES; [self setNeedsDisplay:YES]; }
- (void)mouseExited:(NSEvent *__unused)e  { _hovering = NO;  [self setNeedsDisplay:YES]; }

- (NSSize)intrinsicContentSize {
    NSSize s = [self.attributedTitle size];
    return NSMakeSize(ceil(s.width) + 40, 34);
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect r = self.bounds;
    CGFloat radius = NSHeight(r) / 2.0;   // full pill
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r
                                                     xRadius:radius
                                                     yRadius:radius];
    NSColor *fill;
    if (!self.enabled) {
        fill = [[NSColor tertiaryLabelColor] colorWithAlphaComponent:0.18];
    } else if (self.prominent) {
        fill = _hovering ? [[NSColor controlAccentColor] highlightWithLevel:0.15]
                         : [NSColor controlAccentColor];
    } else {
        fill = _hovering ? [[NSColor labelColor] colorWithAlphaComponent:0.16]
                         : [[NSColor labelColor] colorWithAlphaComponent:0.09];
    }
    [fill setFill];
    [p fill];

    NSColor *textColor;
    if (!self.enabled) textColor = [NSColor disabledControlTextColor];
    else if (self.prominent) textColor = [NSColor whiteColor];
    else textColor = [NSColor labelColor];

    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = NSTextAlignmentCenter;
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: textColor,
        NSParagraphStyleAttributeName: ps,
    };
    NSString *title = self.title ?: @"";
    NSSize ts = [title sizeWithAttributes:attrs];
    NSRect tr = NSMakeRect(0, NSMidY(r) - ts.height / 2.0, NSWidth(r), ts.height);
    [title drawInRect:tr withAttributes:attrs];
}
@end

// A single permission row: label + status check + Grant button. Polls its
// own granted-state via a block so the controller can refresh all rows on a
// timer (TCC grants land asynchronously, often only after relaunch for AX).
@interface MPOnboardingRow : NSView
@property (nonatomic, copy) BOOL (^isGranted)(void);
@property (nonatomic, copy) void (^onGrant)(void);
- (instancetype)initWithTitle:(NSString *)title detail:(NSString *)detail;
- (BOOL)refresh;             // evaluates isGranted() and repaints
- (void)setGranted:(BOOL)g;  // paints a known state (no evaluation)
@end

@implementation MPOnboardingRow {
    NSImageView   *_status;
    MPRoundButton *_grantButton;
    NSTextField   *_titleLabel;
}

- (instancetype)initWithTitle:(NSString *)title detail:(NSString *)detail {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;

        _status = [[NSImageView alloc] init];
        _status.translatesAutoresizingMaskIntoConstraints = NO;
        _status.imageScaling = NSImageScaleProportionallyDown;
        [self addSubview:_status];

        _titleLabel = [NSTextField labelWithString:title];
        _titleLabel.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_titleLabel];

        NSTextField *detailLabel = [NSTextField wrappingLabelWithString:detail];
        detailLabel.font = [NSFont systemFontOfSize:11];
        detailLabel.textColor = [NSColor secondaryLabelColor];
        detailLabel.selectable = NO;
        detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:detailLabel];

        _grantButton = [[MPRoundButton alloc] initWithFrame:NSZeroRect];
        _grantButton.title = @"Grant";
        _grantButton.target = self;
        _grantButton.action = @selector(_grantClicked);
        _grantButton.translatesAutoresizingMaskIntoConstraints = NO;
        [_grantButton setContentHuggingPriority:NSLayoutPriorityRequired
                                 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [self addSubview:_grantButton];

        [NSLayoutConstraint activateConstraints:@[
            [_status.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_status.topAnchor     constraintEqualToAnchor:_titleLabel.topAnchor],
            [_status.widthAnchor   constraintEqualToConstant:20],
            [_status.heightAnchor  constraintEqualToConstant:20],

            [_titleLabel.topAnchor     constraintEqualToAnchor:self.topAnchor],
            [_titleLabel.leadingAnchor constraintEqualToAnchor:_status.trailingAnchor constant:8],

            [detailLabel.topAnchor      constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
            [detailLabel.leadingAnchor  constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [detailLabel.trailingAnchor constraintEqualToAnchor:_grantButton.leadingAnchor constant:-12],
            [detailLabel.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor],

            [_grantButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_grantButton.centerYAnchor  constraintEqualToAnchor:_titleLabel.centerYAnchor],
            [_grantButton.widthAnchor    constraintGreaterThanOrEqualToConstant:80],
        ]];
    }
    return self;
}

- (void)_grantClicked { if (self.onGrant) self.onGrant(); }

- (void)setGranted:(BOOL)granted {
    if (@available(macOS 11.0, *)) {
        NSString *sym = granted ? @"checkmark.circle.fill" : @"circle";
        _status.image = [NSImage imageWithSystemSymbolName:sym
                                  accessibilityDescription:nil];
        _status.contentTintColor = granted
            ? [NSColor systemGreenColor] : [NSColor tertiaryLabelColor];
    }
    _grantButton.enabled = !granted;
    _grantButton.title = granted ? @"Granted" : @"Grant";
    [_grantButton setNeedsDisplay:YES];
}

- (BOOL)refresh {
    BOOL granted = self.isGranted ? self.isGranted() : NO;
    [self setGranted:granted];
    return granted;
}
@end

// Modal onboarding controller. Owns the window, the two permission rows, the
// Continue/Quit buttons, and a poll timer that re-checks grants so Continue
// flips on the moment both are satisfied.
@interface MPOnboardingController : NSObject
@property (nonatomic) BOOL didContinue;
- (void)runModal;
@end

@implementation MPOnboardingController {
    NSWindow        *_window;
    MPOnboardingRow *_axRow;
    MPOnboardingRow *_srRow;
    MPRoundButton   *_continueButton;
    NSTimer         *_pollTimer;
    BOOL             _axGranted;
    BOOL             _srGranted;
}

- (void)runModal {
    NSRect frame = NSMakeRect(0, 0, 500, 360);
    // Borderless + translucent: we draw our own rounded blurred panel so it
    // looks like the launcher chrome rather than a stock titled window.
    _window = [[NSWindow alloc]
        initWithContentRect:frame
                  styleMask:NSWindowStyleMaskBorderless
                    backing:NSBackingStoreBuffered
                      defer:NO];
    _window.releasedWhenClosed = NO;
    _window.opaque = NO;
    _window.backgroundColor = [NSColor clearColor];
    _window.hasShadow = YES;
    _window.movableByWindowBackground = YES;

    // Blurred translucent backing with rounded corners.
    NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:frame];
    blur.material = NSVisualEffectMaterialHUDWindow;
    blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    blur.state = NSVisualEffectStateActive;
    blur.wantsLayer = YES;
    blur.layer.cornerRadius = 18;
    blur.layer.masksToBounds = YES;
    blur.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _window.contentView = blur;

    NSView *content = blur;

    NSTextField *heading = [NSTextField labelWithString:@"Set up Plint"];
    heading.font = [NSFont systemFontOfSize:22 weight:NSFontWeightBold];
    heading.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:heading];

    NSTextField *intro = [NSTextField wrappingLabelWithString:
        @"Plint shows live window previews when you hover the Dock and lets "
        @"you raise, close and arrange windows. Grant the two permissions "
        @"below to continue. Extra features ask for their own permissions "
        @"only when you turn them on in Settings."];
    intro.font = [NSFont systemFontOfSize:12];
    intro.textColor = [NSColor secondaryLabelColor];
    intro.selectable = NO;
    intro.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:intro];

    _axRow = [[MPOnboardingRow alloc]
        initWithTitle:@"Accessibility"
               detail:@"Required to read the Dock, capture hovers and manage windows."];
    _axRow.isGranted = ^BOOL{ return MPAccessibilityIsGranted(); };
    _axRow.onGrant = ^{
        MPRequestAccessibilityPermission();
        NSURL *url = [NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?"
            @"Privacy_Accessibility"];
        if (url) [[NSWorkspace sharedWorkspace] openURL:url];
    };
    [content addSubview:_axRow];

    _srRow = [[MPOnboardingRow alloc]
        initWithTitle:@"Screen Recording"
               detail:@"Used to capture window thumbnails for the previews."];
    _srRow.isGranted = ^BOOL{ return MPScreenRecordingIsGranted(); };
    _srRow.onGrant = ^{
        MPRequestScreenRecordingPermission();
        NSURL *url = [NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?"
            @"Privacy_ScreenCapture"];
        if (url) [[NSWorkspace sharedWorkspace] openURL:url];
    };
    [content addSubview:_srRow];

    _continueButton = [[MPRoundButton alloc] initWithFrame:NSZeroRect];
    _continueButton.title = @"Continue";
    _continueButton.prominent = YES;
    _continueButton.target = self;
    _continueButton.action = @selector(_continueClicked);
    _continueButton.keyEquivalent = @"\r";
    _continueButton.enabled = NO;
    _continueButton.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:_continueButton];

    MPRoundButton *quit = [[MPRoundButton alloc] initWithFrame:NSZeroRect];
    quit.title = @"Quit";
    quit.target = self;
    quit.action = @selector(_quitClicked);
    quit.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:quit];

    [NSLayoutConstraint activateConstraints:@[
        [heading.topAnchor      constraintEqualToAnchor:content.topAnchor constant:26],
        [heading.leadingAnchor  constraintEqualToAnchor:content.leadingAnchor constant:26],
        [heading.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-26],

        [intro.topAnchor      constraintEqualToAnchor:heading.bottomAnchor constant:10],
        [intro.leadingAnchor  constraintEqualToAnchor:heading.leadingAnchor],
        [intro.trailingAnchor constraintEqualToAnchor:heading.trailingAnchor],

        [_axRow.topAnchor      constraintEqualToAnchor:intro.bottomAnchor constant:24],
        [_axRow.leadingAnchor  constraintEqualToAnchor:heading.leadingAnchor],
        [_axRow.trailingAnchor constraintEqualToAnchor:heading.trailingAnchor],

        [_srRow.topAnchor      constraintEqualToAnchor:_axRow.bottomAnchor constant:20],
        [_srRow.leadingAnchor  constraintEqualToAnchor:heading.leadingAnchor],
        [_srRow.trailingAnchor constraintEqualToAnchor:heading.trailingAnchor],

        [_continueButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-26],
        [_continueButton.bottomAnchor   constraintEqualToAnchor:content.bottomAnchor constant:-24],
        [_continueButton.widthAnchor    constraintGreaterThanOrEqualToConstant:120],

        [quit.trailingAnchor constraintEqualToAnchor:_continueButton.leadingAnchor constant:-12],
        [quit.centerYAnchor  constraintEqualToAnchor:_continueButton.centerYAnchor],
        [quit.widthAnchor    constraintGreaterThanOrEqualToConstant:90],
    ]];

    [self _refreshState];

    // Poll every 0.7s — TCC grants (especially Screen Recording) land out of
    // band, and there's no reliable notification, so we re-check on a timer.
    // IMPORTANT: runModalForWindow: drives the run loop in NSModalPanelRunLoopMode,
    // so a timer added only to NSDefaultRunLoopMode would never fire during the
    // modal. Register it in the common modes so it ticks throughout onboarding.
    _pollTimer = [NSTimer timerWithTimeInterval:0.7
                                        repeats:YES
                                          block:^(NSTimer *__unused t) {
        [self _refreshState];
    }];
    // The modal loop runs in NSModalPanelRunLoopMode; register the timer there
    // so it keeps firing for the whole onboarding session.
    [[NSRunLoop currentRunLoop] addTimer:_pollTimer
                                 forMode:NSModalPanelRunLoopMode];

    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    // Run our own modal loop so we block main() until the user acts.
    [NSApp runModalForWindow:_window];

    [_pollTimer invalidate];
    _pollTimer = nil;
    [_window orderOut:nil];
}

- (void)_refreshState {
    // AX is a cheap, non-blocking live check — do it on the main thread.
    BOOL ax = [_axRow refresh];
    // Screen Recording uses a ScreenCaptureKit probe that may block briefly,
    // so run it off the main thread and fold the result back on main. We keep
    // the last known SR state so Continue reflects the freshest pair.
    BOOL (^srCheck)(void) = _srRow.isGranted;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL sr = srCheck ? srCheck() : NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_srGranted = sr;
            [self->_srRow setGranted:sr];
            self->_continueButton.enabled = self->_axGranted && sr;
            [self->_continueButton setNeedsDisplay:YES];
        });
    });
    _axGranted = ax;
    _continueButton.enabled = ax && _srGranted;
    [_continueButton setNeedsDisplay:YES];
}

- (void)_continueClicked {
    self.didContinue = YES;
    [NSApp stopModal];
}

- (void)_quitClicked {
    self.didContinue = NO;
    [NSApp stopModal];
}
@end

BOOL MPEnsureAccessibilityWithOnboarding(void) {
    // Already set up — proceed straight to normal startup.
    if (MPAccessibilityIsGranted() && MPScreenRecordingIsGranted()) {
        return YES;
    }

    MPOnboardingController *controller = [[MPOnboardingController alloc] init];
    [controller runModal];

    if (controller.didContinue) {
        // Both permissions granted in-window. Relaunch so the new process
        // starts with Accessibility active from the very first AX call
        // (the current process cached "not trusted" at launch). Does not
        // return.
        MPRelaunchApp();
    }
    return NO;
}

#pragma mark - Dynamic light/dark color

BOOL MPIsDarkAppearance(NSAppearance *a) {
    return [a.name isEqualToString:NSAppearanceNameDarkAqua] ||
           [a.name isEqualToString:NSAppearanceNameVibrantDark] ||
           [a.name isEqualToString:NSAppearanceNameAccessibilityHighContrastDarkAqua] ||
           [a.name isEqualToString:NSAppearanceNameAccessibilityHighContrastVibrantDark];
}

NSColor *MPDynColor(unsigned int lightHex, unsigned int darkHex) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
        unsigned int hex = MPIsDarkAppearance(a) ? darkHex : lightHex;
        CGFloat r = ((hex >> 16) & 0xff) / 255.0;
        CGFloat g = ((hex >>  8) & 0xff) / 255.0;
        CGFloat b = ( hex        & 0xff) / 255.0;
        return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
    }];
}

NSColor *MPColorAccent(void) {
    // Follow the user's system accent color (System Settings ▸ Appearance).
    // controlAccentColor already resolves per light/dark appearance and is the
    // exact color macOS uses for switches, checkboxes, segmented controls and
    // focus rings — basing everything on it makes our custom-drawn controls
    // match the system ones automatically. Fall back to our fixed blue on the
    // rare OS where it is unavailable.
    if (@available(macOS 10.14, *)) {
        NSColor *system = [NSColor controlAccentColor];
        if (system) return system;
    }
    return MPDynColor(0x0066D8, 0x4DA3FF);
}

CGColorRef MPResolvedCGColor(NSColor *color, NSView *view) {
    __block NSColor *resolved = color;
    if (@available(macOS 11.0, *)) {
        // Resolve against the view's appearance without mutating the global
        // drawing state (+currentAppearance setter is deprecated in 12.0).
        [view.effectiveAppearance performAsCurrentDrawingAppearance:^{
            resolved = [color colorUsingType:NSColorTypeComponentBased] ?: color;
        }];
    } else {
        resolved = [color colorUsingType:NSColorTypeComponentBased] ?: color;
    }
    return resolved.CGColor;
}

NSImage *MPSymbolImage(NSString *symbolName, CGFloat pointSize, NSFontWeight weight) {
    if (@available(macOS 11.0, *)) {
        NSImage *img = [NSImage imageWithSystemSymbolName:symbolName
                                 accessibilityDescription:nil];
        if (!img) return nil;
        NSImageSymbolConfiguration *cfg =
            [NSImageSymbolConfiguration configurationWithPointSize:pointSize
                                                            weight:weight];
        NSImage *configured = [img imageWithSymbolConfiguration:cfg];
        return configured ?: img;
    }
    return nil;
}

#pragma mark - Unified control colors

// The single base for hover/selection washes. selectedContentBackgroundColor
// is the fill macOS paints behind selected/emphasised list rows — it tracks
// the user's Highlight color (System Settings ▸ Appearance, defaults to the
// accent) and resolves per light/dark appearance. Basing every wash on it
// keeps our custom rows in the exact color language of native lists.
static NSColor *MPSelectionBase(void) {
    NSColor *base = nil;
    if (@available(macOS 10.14, *)) {
        base = [NSColor selectedContentBackgroundColor];
    }
    if (!base) base = MPColorAccent();
    return base;
}

NSColor *MPColorHover(void) {
    return [MPSelectionBase() colorWithAlphaComponent:0.12];
}

NSColor *MPColorSystemHighlightWash(void) {
    return [MPSelectionBase() colorWithAlphaComponent:0.16];
}

NSColor *MPColorSelection(void) {
    return [MPSelectionBase() colorWithAlphaComponent:0.22];
}

NSColor *MPColorSelectionBorder(void) {
    return [MPSelectionBase() colorWithAlphaComponent:0.85];
}

NSColor *MPColorAccentFill(void) {
    return MPColorAccent();
}

NSColor *MPColorOnAccent(void) {
    // Text/symbols drawn on top of a solid accent fill. White reads on every
    // standard macOS accent; matches AppKit's selectedMenuItemTextColor intent.
    return [NSColor whiteColor];
}

NSColor *MPColorCardBorder(void) {
    // A neutral mid-grey with alpha — reads cleanly over both light and dark
    // surfaces (a labelColor-derived border is pure black in light / pure
    // white in dark, which can look heavy). 50% grey sits between the two.
    return [NSColor colorWithCalibratedWhite:0.5 alpha:0.35];
}

NSColor *MPColorSidebarCardFill(void) {
    // The sidebar "material": darker than the content pane in light mode, a
    // touch lighter in dark mode — like the System Settings source list.
    // A flat labelColor wash darkens BOTH modes equally (the dark-mode wash is
    // white), so the light theme never reads as "darker"; resolve per-appearance
    // instead so each mode gets the right direction and weight.
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        BOOL dark = [appearance.name containsString:@"Dark"];
        return dark ? [[NSColor whiteColor] colorWithAlphaComponent:0.04]
                    : [[NSColor blackColor] colorWithAlphaComponent:0.05];
    }];
}

const CGFloat kMPPreviewListHeaderChromeH = 14.0 + 6.0 + 4.0 + 6.0;
