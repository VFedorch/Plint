#import "Preview.h"
#import "PreviewHeader.h"
#import "MediaRemote.h"
#import "MediaControlView.h"
#import "SystemMonitorView.h"
#import "OutlookCalendarView.h"
#import "DockerContainerView.h"
#import "BrowserTabs.h"
#import "BrowserTabsRowView.h"
#import "NewTabFooterView.h"
#import "LauncherView.h"
#import "MPLauncherSearchPanel.h"
#import "MPSnippetComposerPanel.h"
#import "MPInputSource.h"
#import "SnippetStore.h"
#import "PreviewSettings.h"
#import "Windows.h"
#import "LauncherShared.h"
#import <unistd.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kActivityMonitorBundleID = @"com.apple.ActivityMonitor";
static NSString *const kOutlookBundleID         = @"com.microsoft.Outlook";
static NSString *const kDockerBundleID          = @"com.docker.docker";
static NSString *const kDockerDesktopBundleID   = @"com.electron.dockerdesktop";

// Resolve a Dock entry's bundle identifier from its file URL. Works even when
// the app is not currently running (NSRunningApplication path needs a pid).
static NSString *BundleIDForDockItem(DockItem *item) {
    if (!item.bundleURL) return nil;
    return [NSBundle bundleWithURL:item.bundleURL].bundleIdentifier;
}

// Resolve the bundle identifier of a running pid (nil if pid invalid or
// process not registered with the workspace).
static NSString *BundleIDForPID(pid_t pid) {
    return [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
}

// Docker exposes two bundle ids depending on how it was packaged — the
// classic CLI bundle and the Electron Desktop one. Centralised so the
// matcher is consistent for both running-pid and dock-item code paths.
static BOOL IsDockerBundleID(NSString *bid) {
    return [bid isEqualToString:kDockerBundleID] ||
           [bid isEqualToString:kDockerDesktopBundleID];
}

static BOOL IsSystemMonitorDockItem(DockItem *item) {
    return [BundleIDForDockItem(item) isEqualToString:kActivityMonitorBundleID];
}

static BOOL IsOutlookApp(pid_t pid) {
    return [BundleIDForPID(pid) isEqualToString:kOutlookBundleID];
}

static BOOL IsDockerDockItem(DockItem *item) {
    return IsDockerBundleID(BundleIDForDockItem(item));
}

static BOOL IsDockerApp(pid_t pid) {
    return IsDockerBundleID(BundleIDForPID(pid));
}

// Bundle of close/minimize/maximize callbacks for a "single-window" preview
// (Outlook calendar, Docker containers) — every view that replaces the
// thumbnail row shares the exact same dismiss-menu + window-action wiring,
// only the log label differs.
typedef struct {
    void (^close)(void);
    void (^minimize)(void);
    void (^maximize)(void);
} MPWindowControlBlocks;

static MPWindowControlBlocks MakeWindowControlBlocks(PreviewMenuView * __weak weakOwner,
                                                     pid_t pid,
                                                     CGWindowID wid,
                                                     BOOL isOnlyWindow) {
    void (^dismissMenu)(void) = ^{
        [[weakOwner enclosingMenuItem].menu cancelTrackingWithoutAnimation];
    };
    MPWindowControlBlocks b;
    b.close = ^{
        dismissMenu();
        if (isOnlyWindow)   QuitApp(pid);
        else if (wid)       CloseWindow(pid, wid);
    };
    b.minimize = ^{
        dismissMenu();
        if (wid) MinimizeWindow(pid, wid);
    };
    b.maximize = ^{
        dismissMenu();
        if (wid) MaximizeWindow(pid, wid);
    };
    return b;
}

// Common "open the source app" fallback used by every full-replacement
// preview (system monitor, calendar, docker). The chain:
//   1. If a real CG window exists AND the caller has a raise callback, raise it.
//   2. Else, if the app is running with at least one window, activate all
//      its windows (just brings them forward — no new window spawned).
//   3. Else, if the app is running but has *no* windows, re-open the app
//      bundle with NSWorkspace. AppKit translates that into the standard
//      `applicationShouldHandleReopen:hasVisibleWindows:NO` callback, which
//      apps like Docker Desktop / Outlook use as their "show main window"
//      trigger. This is exactly what clicking the Dock icon does.
//   4. Else, if a Dock bundle URL is known, launch from disk (covers the
//      "open Activity Monitor by clicking its Dock placeholder" path).
// Pass `dockURL=nil` to use the running app's own bundleURL for steps 3-4.
static void OpenAppOrFallback(CGWindowID firstWid,
                              pid_t pid,
                              NSURL *dockURL,
                              void (^onWid)(CGWindowID)) {
    if (firstWid && onWid) {
        onWid(firstWid);
        return;
    }
    NSRunningApplication *app =
        [NSRunningApplication runningApplicationWithProcessIdentifier:pid];

    // Resolve a URL we can hand to NSWorkspace for the reopen / launch
    // paths below. Prefer the explicit dockURL when the caller has one
    // (it survives even after the process exits); otherwise fall back to
    // the running app's bundleURL.
    NSURL *bundleURL = dockURL ?: app.bundleURL;

    if (app) {
        // App alive — try plain activation first. If no window opens up
        // (Docker Desktop with all windows closed, Outlook in background,
        // etc.), nudge AppKit to fire the reopen handler so the app shows
        // its main window. We can't easily detect "did activation actually
        // show a window?" synchronously, so we always issue the reopen
        // when there's no firstWid — it's idempotent for apps that are
        // already showing a window because activate wins the race.
        [app activateWithOptions:NSApplicationActivateAllWindows];
        if (bundleURL && firstWid == 0) {
            NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
            cfg.activates = YES;
            [[NSWorkspace sharedWorkspace] openApplicationAtURL:bundleURL
                                                  configuration:cfg
                                              completionHandler:nil];
        }
        return;
    }
    if (bundleURL) {
        NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
        cfg.activates = YES;
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:bundleURL
                                              configuration:cfg
                                          completionHandler:nil];
    }
}

// Geometry inputs/outputs for the icon → popUp anchor math. Both callers
// (showMenuForItem and showLauncher) compute the same 4 quantities from a
// dock-icon AX frame, the screen's primary height, and the desired view
// size — so it's a single struct + helper instead of two near-identical
// switch statements.
typedef struct {
    NSPoint loc;          // popUpMenuPositioningItem:atLocation:
    NSRect  menuRect;     // hit-region for the rendered menu
    NSRect  iconCocoaRect; // hit-region for the source icon (cocoa coords)
} MPMenuAnchor;

static MPMenuAnchor MPComputeMenuAnchor(NSRect iconAXFrame,
                                        DockOrientation orient,
                                        NSSize viewSize,
                                        CGFloat primaryH,
                                        NSScreen *anchorScreen) {
    MPMenuAnchor a;
    CGFloat iconCenterX      = iconAXFrame.origin.x + iconAXFrame.size.width / 2.0;
    CGFloat iconTopCocoaY    = primaryH - iconAXFrame.origin.y;
    CGFloat iconBottomCocoaY = primaryH - iconAXFrame.origin.y - iconAXFrame.size.height;
    CGFloat iconCenterCocoaY = (iconTopCocoaY + iconBottomCocoaY) / 2.0;
    CGFloat iconLeftX  = iconAXFrame.origin.x;
    CGFloat iconRightX = iconAXFrame.origin.x + iconAXFrame.size.width;

    a.iconCocoaRect = NSMakeRect(iconAXFrame.origin.x, iconBottomCocoaY,
                                 iconAXFrame.size.width, iconAXFrame.size.height);

    // Anchor formula: `loc` = the menu's top-left corner in Cocoa coords.
    // This is the documented behaviour when `popUpMenuPositioningItem:` is
    // called with item=nil — AppKit then draws the menu DOWNWARD from loc.
    // (With item=menuItem AppKit applies an extra visibleFrame clamp that
    // breaks always-visible Dock placement.)
    NSRect vf = anchorScreen ? anchorScreen.visibleFrame
                              : NSMakeRect(-CGFLOAT_MAX / 2, -CGFLOAT_MAX / 2,
                                           CGFLOAT_MAX, CGFLOAT_MAX);

    switch (orient) {
        case DockOrientationTop: {
            // Menu hangs below icon. Top-left at iconBottomCocoaY (clamped
            // under menubar).
            CGFloat menuTopY    = MIN(iconBottomCocoaY, NSMaxY(vf));
            CGFloat menuBottomY = menuTopY - viewSize.height;
            a.loc      = NSMakePoint(iconCenterX - viewSize.width / 2.0,
                                     menuTopY);
            a.menuRect = NSMakeRect(a.loc.x, menuBottomY,
                                    viewSize.width, viewSize.height);
            break;
        }
        case DockOrientationLeft: {
            CGFloat menuLeftX   = MAX(iconRightX, NSMinX(vf));
            CGFloat menuBottomY = iconCenterCocoaY - viewSize.height / 2.0;
            CGFloat menuTopY    = menuBottomY + viewSize.height;
            a.loc      = NSMakePoint(menuLeftX, menuTopY);
            a.menuRect = NSMakeRect(menuLeftX, menuBottomY,
                                    viewSize.width, viewSize.height);
            break;
        }
        case DockOrientationRight: {
            CGFloat menuRightX  = MIN(iconLeftX, NSMaxX(vf));
            CGFloat menuLeftX   = menuRightX - viewSize.width;
            CGFloat menuBottomY = iconCenterCocoaY - viewSize.height / 2.0;
            CGFloat menuTopY    = menuBottomY + viewSize.height;
            a.loc      = NSMakePoint(menuLeftX, menuTopY);
            a.menuRect = NSMakeRect(menuLeftX, menuBottomY,
                                    viewSize.width, viewSize.height);
            break;
        }
        case DockOrientationBottom:
        default: {
            // Menu sits above icon. Top-left = iconTopCocoaY + h, clamped
            // out of any always-visible Dock strip via vf.bottom + h.
            CGFloat menuBottomY = MAX(iconTopCocoaY, NSMinY(vf));
            CGFloat menuTopY    = menuBottomY + viewSize.height;
            a.loc      = NSMakePoint(iconCenterX - viewSize.width / 2.0,
                                     menuTopY);
            a.menuRect = NSMakeRect(a.loc.x, menuBottomY,
                                    viewSize.width, viewSize.height);
            break;
        }
    }
    return a;
}

// Disable the 4pt top/bottom padding strips that NSMenu draws around its
// content for custom-view items. AppKit reserves these strips at popUp time
// and triggers visible scroll-arrow chevrons whenever they don't fit. With
// padding off, the chevrons never appear.
//
// Documented-private API, stable from Lion onward; used by shipping apps
// (Hammerspoon et al). respondsToSelector: makes it fail-soft if it ever
// goes away. onEdge: 1 = top, 3 = bottom.
@interface NSMenu (MPNoPaddingHack)
- (void)_setHasPadding:(BOOL)pad onEdge:(NSUInteger)edge;
@end

static void MPApplyNoPaddingHack(NSMenu *menu) {
    SEL sel = @selector(_setHasPadding:onEdge:);
    if (![menu respondsToSelector:sel]) return;
    [menu _setHasPadding:NO onEdge:1];
    [menu _setHasPadding:NO onEdge:3];
}

// Tight confinementRect (just 4pt slack on every side) around the computed
// menuRect. Tells AppKit's NSMenuDelegate which screen rect the menu must
// stay inside. Replaces popUpMenuPositioningItem:'s built-in visibleFrame
// clamp, which placed previews mid-screen when the Dock was always visible.
//
// Slack tuning:
//   * Any meaningful vertical slack relocates the menu inside confinement
//     (slides down/up). Position regression.
//   * Sub-pixel slack keeps position correct.
// Net: 4pt is the largest value that hasn't relocated the menu in testing,
// chosen to give AppKit's parallel-edge layout a hair of breathing room.
static NSRect MPBuildConfinementRect(NSRect menuRect, DockOrientation orient) {
    (void)orient;
    return NSInsetRect(menuRect, -4.0, -4.0);
}

// AppKit's custom-view NSMenuItem is hosted inside an NSMenuScrollView whose
// clip viewport is sized 2pt shorter than the content row (1pt top + 1pt
// bottom inset). Subview-tree dump confirmed:
//
//   NSPopupMenuWindow 720x492
//   └─ NSMenuScrollView 720x492
//      └─ NSClipView 720x492              ← visible region
//         └─ NSTableViewBackedMenuRepresentation 720x494
//            └─ NSTableRowView 720x494
//               └─ NSCustomMenuItemView 720x494 ← our view, 2pt overflow
//
// Side effects: bottom ~1pt of our content lived under the clip, and the
// scroll wheel scrolled the menu by ~2pt. Confinement, padding flags and
// view wrapping all leave that 2pt delta untouched — it comes from a
// private layout pass.
//
// Fix: from menuWillOpen:, walk the popup window's subviews, find the
// NSMenuScrollView, and grow its clipView down by the overflow amount.
// That collapses the scrollable region to zero (no mouse-wheel hijack)
// and brings the bottom row fully into view. Strictly public API on the
// window AppKit gave us — no private selectors.
// Round the launcher menu window's corners. NSPopupMenuWindow has its own
// system background; we round the contentView's superview layer (the themed
// frame view) so the whole menu — including the system blur — gets the radius.
// Larger than the sidebar card radius (kSearchFieldCornerRadius=17) so the
// outer menu reads as the bigger enclosing shape.
static const CGFloat kLauncherMenuCornerRadius = 22;

// Window corner radius on macOS is NOT a CALayer property — it's computed by
// private NSThemeFrame methods (_cornerRadius / _getCachedWindowCornerRadius /
// _topCornerSize / _bottomCornerSize), which the system uses to build the
// window's shape mask, background and border. To round the launcher's popup we
// swizzle those methods on the menu frame's class and return our radius, but
// ONLY while the launcher menu is up (a global flag) so every other menu and
// window in the app keeps its native shape.
static BOOL gMPLauncherMenuActive = NO;

typedef CGFloat (*MPCornerRadiusIMP)(id, SEL);
typedef NSImage *(*MPCornerMaskIMP)(id, SEL);

static MPCornerRadiusIMP gOrigWinCornerRadius;
static MPCornerMaskIMP   gOrigWinCornerMask;

static BOOL MPWindowIsLauncherMenu(id winSelf) {
    if (!gMPLauncherMenuActive) return NO;
    NSString *cls = NSStringFromClass([winSelf class]);
    return [cls containsString:@"PopupMenuWindow"] || [cls containsString:@"MenuWindow"];
}

// A rounded-rect mask image with cap insets, used as the window's corner mask
// (this is the documented way to reshape a window/visual-effect view).
static NSImage *MPRoundedMaskImage(CGFloat radius) {
    CGFloat d = radius * 2 + 1;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(d, d) flipped:NO
                             drawingHandler:^BOOL(NSRect rect) {
        [[NSColor blackColor] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius] fill];
        return YES;
    }];
    img.capInsets = NSEdgeInsetsMake(radius, radius, radius, radius);
    img.resizingMode = NSImageResizingModeStretch;
    return img;
}

static CGFloat MPSwizzledWinCornerRadius(id self, SEL _cmd) {
    if (MPWindowIsLauncherMenu(self)) return kLauncherMenuCornerRadius;
    return gOrigWinCornerRadius ? gOrigWinCornerRadius(self, _cmd) : 0;
}
static NSImage *MPSwizzledWinCornerMask(id self, SEL _cmd) {
    if (MPWindowIsLauncherMenu(self)) return MPRoundedMaskImage(kLauncherMenuCornerRadius);
    return gOrigWinCornerMask ? gOrigWinCornerMask(self, _cmd) : nil;
}

static void MPInstallMenuCornerSwizzle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // The popup's shape comes from NSPopupMenuWindow itself: it implements
        // both -_cornerRadius and -_cornerMask. Swizzle those (gated on the
        // launcher-active flag) so only our menu is reshaped.
        Class cls = NSClassFromString(@"NSPopupMenuWindow");
        if (!cls) { return; }
        struct { SEL sel; IMP imp; void *orig; } hooks[] = {
            { @selector(_cornerRadius), (IMP)MPSwizzledWinCornerRadius, &gOrigWinCornerRadius },
            { @selector(_cornerMask),   (IMP)MPSwizzledWinCornerMask,   &gOrigWinCornerMask },
        };
        for (size_t i = 0; i < sizeof(hooks)/sizeof(hooks[0]); i++) {
            Method m = class_getInstanceMethod(cls, hooks[i].sel);
            if (!m) continue;
            *(IMP *)hooks[i].orig = method_getImplementation(m);
            method_setImplementation(m, hooks[i].imp);
        }
    });
}

// Force the popup to recompute its shape now that the swizzled radius is live.
static void MPRoundMenuCorners(NSWindow *menuWindow) {
    if (!menuWindow.contentView) return;
    if ([menuWindow respondsToSelector:@selector(_cornerMaskChanged)]) {
        ((void(*)(id,SEL))objc_msgSend)(menuWindow, @selector(_cornerMaskChanged));
    }
    [menuWindow invalidateShadow];
    [menuWindow displayIfNeeded];
}

static void MPDisableMenuScrollClip(NSWindow *menuWindow) {
    if (!menuWindow.contentView) return;
    NSScrollView *menuScroll = nil;
    for (NSView *v in menuWindow.contentView.subviews) {
        if ([NSStringFromClass([v class]) isEqualToString:@"NSMenuScrollView"]
            && [v isKindOfClass:[NSScrollView class]]) {
            menuScroll = (NSScrollView *)v;
            break;
        }
    }
    if (!menuScroll) return;
    NSClipView *clip = menuScroll.contentView;
    NSView *doc = menuScroll.documentView;
    if (!clip || !doc) return;
    NSRect cf = clip.frame;
    NSRect df = doc.frame;
    if (df.size.height > cf.size.height) {
        CGFloat delta = df.size.height - cf.size.height;
        cf.size.height += delta;
        cf.origin.y -= delta;       // grow downward in Cocoa coords
        clip.frame = cf;
    }
    menuScroll.verticalScrollElasticity = NSScrollElasticityNone;
    menuScroll.hasVerticalScroller = NO;
    [clip scrollToPoint:NSZeroPoint];
    [menuScroll reflectScrolledClipView:clip];
}

// NSMenu clamps a custom-view item's width to a fraction of the screen,
// shrinking our PreviewMenuView below its natural content width. Once the
// popup window exists we walk it, find our view, and let it (re)enable its
// horizontal scroller based on its real on-screen width. Forward-declared so
// the function can message the view without importing its private interface.
@interface PreviewMenuView (MPMenuScrollSync)
- (void)syncHorizontalScrollerForVisibleWidth:(CGFloat)visibleW;
- (void)syncVerticalScrollerForVisibleHeight:(CGFloat)visibleH;
- (CGFloat)naturalContentWidth;
- (CGFloat)naturalContentHeight;
@end

static PreviewMenuView *MPFindPreviewMenuView(NSView *root) {
    if ([root isKindOfClass:[PreviewMenuView class]]) {
        return (PreviewMenuView *)root;
    }
    for (NSView *sub in root.subviews) {
        PreviewMenuView *found = MPFindPreviewMenuView(sub);
        if (found) return found;
    }
    return nil;
}

// Counteract NSMenu's custom-view width clamp: grow the popup window up to the
// screen's usable width (or the content width, whichever is smaller), keep it
// on-screen, then let the preview view enable its horizontal scroller for any
// remaining overflow. Without this the menu stays pinned to NSMenu's internal
// cap (~screen fraction) even on a wide display.
static void MPWidenPreviewMenuWindow(NSWindow *menuWindow) {
    if (!menuWindow.contentView) return;
    PreviewMenuView *pv = MPFindPreviewMenuView(menuWindow.contentView);
    if (!pv) return;

    NSScreen *screen = menuWindow.screen ?: NSScreen.mainScreen;
    NSRect vf = screen.visibleFrame;
    CGFloat margin = 10.0;
    CGFloat maxW = vf.size.width - 2 * margin;

    CGFloat content = [pv naturalContentWidth];
    CGFloat desiredW = MIN(content, maxW);

    NSRect wf = menuWindow.frame;
    if (fabs(wf.size.width - desiredW) > 0.5) {
        wf.size.width = desiredW;
        // Keep the window fully on the anchor screen after the resize.
        if (NSMaxX(wf) > NSMaxX(vf) - margin) {
            wf.origin.x = NSMaxX(vf) - margin - wf.size.width;
        }
        if (wf.origin.x < NSMinX(vf) + margin) wf.origin.x = NSMinX(vf) + margin;
        [menuWindow setFrame:wf display:YES];
    }

    CGFloat winW = NSWidth(menuWindow.frame);

    // NSMenu hosts our item inside its own NSMenuScrollView → NSClipView →
    // table-backed representation. Growing the *window* doesn't stretch that
    // inner chain, so our (now-wide) view stays clipped at the old width. Walk
    // the chain and widen every level up to the window width so our preview
    // view actually gets the full room (its own _scroll then handles overflow).
    for (NSView *v in menuWindow.contentView.subviews) {
        if ([v isKindOfClass:[NSScrollView class]]
            && [NSStringFromClass([v class]) isEqualToString:@"NSMenuScrollView"]) {
            NSScrollView *ms = (NSScrollView *)v;
            NSRect r = ms.frame; r.size.width = winW; ms.frame = r;
            ms.hasHorizontalScroller = NO;
            ms.horizontalScrollElasticity = NSScrollElasticityNone;
            NSClipView *clip = ms.contentView;
            // Widen the clip view and every view on the path from the document
            // view down to (and including) our preview view. NSMenu nests our
            // item under a table-backed representation + row view; any of those
            // left at the old width would re-clip the preview, so we stretch
            // the whole ancestor chain by walking up from the preview view.
            NSRect cr = clip.frame; cr.size.width = winW; clip.frame = cr;
            for (NSView *node = pv; node && node != clip; node = node.superview) {
                NSRect nr = node.frame; nr.size.width = winW; node.frame = nr;
            }
            [clip scrollToPoint:NSZeroPoint];
            [ms reflectScrolledClipView:clip];
            break;
        }
    }

    [pv syncHorizontalScrollerForVisibleWidth:winW];
}

// Vertical-dock counterpart of MPWidenPreviewMenuWindow: NSMenu clamps a
// custom-view item's height as well, so a tall column of window previews gets
// cut off. Grow the popup window up to the screen's usable height (or the
// content height, whichever is smaller), keep it on-screen, stretch the inner
// NSMenu chain to the new height, then enable the vertical scroller for any
// remaining overflow.
static void MPHeightenPreviewMenuWindow(NSWindow *menuWindow) {
    if (!menuWindow.contentView) return;
    PreviewMenuView *pv = MPFindPreviewMenuView(menuWindow.contentView);
    if (!pv) return;

    NSScreen *screen = menuWindow.screen ?: NSScreen.mainScreen;
    NSRect vf = screen.visibleFrame;
    CGFloat margin = 10.0;
    CGFloat maxH = vf.size.height - 2 * margin;

    CGFloat content = [pv naturalContentHeight];
    CGFloat desiredH = MIN(content, maxH);

    NSRect wf = menuWindow.frame;
    if (fabs(wf.size.height - desiredH) > 0.5) {
        // Grow around the current vertical center so the menu stays aligned
        // with its anchor icon, then clamp inside the visible frame.
        CGFloat center = NSMidY(wf);
        wf.size.height = desiredH;
        wf.origin.y = center - desiredH / 2.0;
        if (NSMaxY(wf) > NSMaxY(vf) - margin) {
            wf.origin.y = NSMaxY(vf) - margin - wf.size.height;
        }
        if (NSMinY(wf) < NSMinY(vf) + margin) wf.origin.y = NSMinY(vf) + margin;
        [menuWindow setFrame:wf display:YES];
    }

    // NSMenu draws its up/down scroll-arrow chevrons as NSImageViews layered
    // over the content view (above and below the NSMenuScrollView) once the
    // menu's content exceeds the screen. They reserve a ~24pt strip top and
    // bottom, which otherwise overlaps the first preview's window-control
    // buttons. Our inner _scroll provides the real scrolling, so hide the
    // arrows so we can reclaim those strips below.
    NSView *cv = menuWindow.contentView;
    CGFloat winH = NSHeight(cv.bounds);
    for (NSView *v in cv.subviews) {
        if ([v isKindOfClass:[NSImageView class]]) v.hidden = YES;
    }

    // Make the NSMenuScrollView span the whole content view (y=0, full height)
    // — reclaiming the arrow strips — and stretch its clip + the chain down to
    // our preview view so nothing re-clips us. Our _scroll then scrolls.
    for (NSView *v in cv.subviews) {
        if ([v isKindOfClass:[NSScrollView class]]
            && [NSStringFromClass([v class]) isEqualToString:@"NSMenuScrollView"]) {
            NSScrollView *ms = (NSScrollView *)v;
            ms.frame = NSMakeRect(0, 0, NSWidth(cv.bounds), winH);
            ms.hasVerticalScroller = NO;
            ms.verticalScrollElasticity = NSScrollElasticityNone;
            NSClipView *clip = ms.contentView;
            clip.frame = NSMakeRect(0, 0, NSWidth(clip.frame), winH);
            for (NSView *node = pv; node && node != clip; node = node.superview) {
                NSRect nr = node.frame; nr.size.height = winH; node.frame = nr;
            }
            [clip scrollToPoint:NSZeroPoint];
            [ms reflectScrolledClipView:clip];
            break;
        }
    }

    [pv syncVerticalScrollerForVisibleHeight:winH];
}

#pragma mark - RowView

@implementation RowView {
    PreviewHeader *_header;
    NSImageView *_imageView;
    CGFloat _targetAspect;

    NewTabFooterView   *_newTabFooter;
    NSLayoutConstraint *_imageBottomToSelf;
}

- (instancetype)initWithTargetAspect:(CGFloat)targetAspect {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _targetAspect = (targetAspect > 0.01) ? targetAspect : (16.0 / 9.0);
        self.layer.cornerRadius = 6;

        _header = [[PreviewHeader alloc] init];
        __weak typeof(self) ws = self;
        _header.onClose    = ^{ if (ws.onClose)    ws.onClose(); };
        _header.onMinimize = ^{ if (ws.onMinimize) ws.onMinimize(); };
        _header.onMaximize = ^{ if (ws.onMaximize) ws.onMaximize(); };
        [self addSubview:_header];

        _imageView = [[NSImageView alloc] init];
        _imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
        _imageView.imageAlignment = NSImageAlignCenter;
        _imageView.wantsLayer = YES;
        _imageView.layer.cornerRadius = 4;
        _imageView.layer.masksToBounds = YES;
        _imageView.layer.borderWidth = 0.5;
        _imageView.layer.borderColor = MPResolvedCGColor([NSColor separatorColor], self);
        _imageView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_imageView];

        const CGFloat kThumbW = 320.0;
        CGFloat kThumbH = kThumbW / _targetAspect;

        [NSLayoutConstraint activateConstraints:@[
            [_header.topAnchor     constraintEqualToAnchor:self.topAnchor     constant:6],
            [_header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
            [_header.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],

            [_imageView.topAnchor      constraintEqualToAnchor:_header.bottomAnchor constant:4],
            [_imageView.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor         constant:6],
            [_imageView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor        constant:-6],
            [_imageView.widthAnchor    constraintEqualToConstant:kThumbW],
            [_imageView.heightAnchor   constraintEqualToConstant:kThumbH],
        ]];

        _imageBottomToSelf =
            [_imageView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-6];
        _imageBottomToSelf.active = YES;
    }
    return self;
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _header.titleText = t;
}

- (void)setThumbnail:(NSImage *)img {
    _thumbnail = img;
    _imageView.image = img;
}

- (void)setDim:(BOOL)dim {
    _dim = dim;
    _header.alphaValue = dim ? 0.55 : 1.0;
    _imageView.alphaValue = dim ? 0.55 : 1.0;
}

- (void)setOnNewTab:(void (^)(void))block {
    _onNewTab = [block copy];
    if (block && !_newTabFooter) {
        _newTabFooter = [[NewTabFooterView alloc] init];
        _newTabFooter.translatesAutoresizingMaskIntoConstraints = NO;
        __weak typeof(self) weakSelf = self;
        _newTabFooter.onClick = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (self2.onNewTab) self2.onNewTab();
        };
        [self addSubview:_newTabFooter];

        // Detach image from self.bottom; the footer now owns the bottom edge.
        // 8pt gap visually separates the footer from the thumbnail.
        _imageBottomToSelf.active = NO;
        [NSLayoutConstraint activateConstraints:@[
            [_newTabFooter.topAnchor      constraintEqualToAnchor:_imageView.bottomAnchor constant:8],
            [_newTabFooter.leadingAnchor  constraintEqualToAnchor:_imageView.leadingAnchor],
            [_newTabFooter.trailingAnchor constraintEqualToAnchor:_imageView.trailingAnchor],
            [_newTabFooter.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor constant:-6],
        ]];
    }
}

// Hover tracking + background painting inherited from MPHoverRowView.

- (void)refreshBackground {
    [super refreshBackground];
    // Keep the thumbnail's hairline border in step with the appearance.
    _imageView.layer.borderColor = MPResolvedCGColor([NSColor separatorColor], self);
}

- (void)mouseDown:(NSEvent * __unused)event {
    if (self.onClick) self.onClick();
}

@end

#pragma mark - PreviewMenuView

// NSScrollView subclass that forwards scroll-wheel events to the next
// responder when its content fits inside the clip view (no overflow).
// Without this, our outer "preview-cap" scroll view greedily eats every
// scroll event delivered to the menu window, so any nested scroll view
// (per-window tab list in BrowserTabsRowView) never sees the events.
// Symptom: scrolling a tab list inside a Chrome preview jumps wildly
// because AppKit's NSMenuScrollView and our outer scroll fight over the
// same delta.
@interface MPPassthroughScrollView : NSScrollView
@end
@implementation MPPassthroughScrollView
- (void)scrollWheel:(NSEvent *)event {
    NSClipView *clip = self.contentView;
    NSView *doc = self.documentView;
    BOOL canScrollV = doc && (doc.frame.size.height > clip.bounds.size.height);
    BOOL canScrollH = doc && (doc.frame.size.width  > clip.bounds.size.width);
    if (!canScrollV && !canScrollH) {
        [self.nextResponder scrollWheel:event];
        return;
    }
    [super scrollWheel:event];
}
@end

@implementation PreviewMenuView {
    NSStackView  *_outer;
    NSScrollView *_scroll;       // wraps _outer; vertical scroller appears
                                  // only when content exceeds the maxHeight
                                  // cap passed to configureWith…:
    DockItem     *_dockItem;     // set via configureWithDockItem:, else nil
    CGFloat      _maxWidth;      // width cap for the current configure cycle
    CGFloat      _contentWidth;  // natural (unclamped) width of _outer content
    CGFloat      _contentHeight; // natural (unclamped) height of _outer content
}

// Natural (unclamped) width/height of the preview content — i.e. how big the
// row/column of previews wants to be. Used by the menu-window expansion pass.
- (CGFloat)naturalContentWidth { return _contentWidth; }
- (CGFloat)naturalContentHeight { return _contentHeight; }

// Match our view to the menu window's (now widened) width and enable the
// horizontal scroller for any content that still overflows it. NSMenu leaves
// our view at its natural width inside a narrower window, so without forcing
// the width here the content is clipped by the window edge with no scroller.
- (void)syncHorizontalScrollerForVisibleWidth:(CGFloat)visibleW {
    if (visibleW <= 1.0) visibleW = NSWidth(self.bounds);
    BOOL overflowH = (_contentWidth > visibleW + 1.0);

    NSRect fr = self.frame;
    if (fabs(fr.size.width - visibleW) > 0.5) {
        fr.size.width = visibleW;
        self.frame = fr;
        self.autoresizingMask = NSViewNotSizable;
    }

    _scroll.hasHorizontalScroller = overflowH;
    _scroll.horizontalScrollElasticity = overflowH
        ? NSScrollElasticityAutomatic
        : NSScrollElasticityNone;
    [self layoutSubtreeIfNeeded];
}

// Vertical counterpart: match our view to the menu window's (now taller)
// height and enable the vertical scroller for any content that still overflows.
- (void)syncVerticalScrollerForVisibleHeight:(CGFloat)visibleH {
    if (visibleH <= 1.0) visibleH = NSHeight(self.bounds);
    BOOL overflowV = (_contentHeight > visibleH + 1.0);

    NSRect fr = self.frame;
    if (fabs(fr.size.height - visibleH) > 0.5) {
        fr.size.height = visibleH;
        self.frame = fr;
        self.autoresizingMask = NSViewNotSizable;
    }

    _scroll.hasVerticalScroller = overflowV;
    _scroll.verticalScrollElasticity = overflowV
        ? NSScrollElasticityAutomatic
        : NSScrollElasticityNone;
    [self layoutSubtreeIfNeeded];
}

- (void)configureWithDockItem:(DockItem *)dockItem
                      windows:(NSArray<WindowInfo *> *)windows
                   horizontal:(BOOL)horizontal
                 targetAspect:(CGFloat)targetAspect
                    maxHeight:(CGFloat)maxHeight
                     maxWidth:(CGFloat)maxWidth
                      onClick:(void (^)(CGWindowID windowID))onClick {
    _dockItem = dockItem;
    [self configureWithApp:dockItem.title
                       pid:dockItem.pid
                   windows:windows
                horizontal:horizontal
              targetAspect:targetAspect
                 maxHeight:maxHeight
                  maxWidth:maxWidth
                   onClick:onClick];
    _dockItem = nil;  // don't retain across configure cycles
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _outer = [[MPFlippedStackView alloc] initWithFrame:NSZeroRect];
        _outer.orientation = NSUserInterfaceLayoutOrientationVertical;
        _outer.alignment = NSLayoutAttributeCenterX;
        _outer.spacing = 6;
        _outer.edgeInsets = NSEdgeInsetsMake(6, 10, 6, 10);
        _outer.translatesAutoresizingMaskIntoConstraints = NO;

        _scroll = [[MPPassthroughScrollView alloc] initWithFrame:NSZeroRect];
        _scroll.translatesAutoresizingMaskIntoConstraints = NO;
        _scroll.drawsBackground = NO;
        _scroll.borderType = NSNoBorder;
        _scroll.hasHorizontalScroller = NO;        // toggled per-show
        _scroll.hasVerticalScroller = NO;          // toggled per-show
        _scroll.verticalScrollElasticity = NSScrollElasticityNone;
        _scroll.horizontalScrollElasticity = NSScrollElasticityNone;
        _scroll.automaticallyAdjustsContentInsets = NO;
        _scroll.contentInsets = NSEdgeInsetsZero;
        _scroll.documentView = _outer;
        [self addSubview:_scroll];

        // Pin the scroll view to fill the menu view. The stack's leading/top
        // are pinned to the clip view, but its trailing edge is intentionally
        // NOT pinned: that lets the stack size to its arranged subviews'
        // natural (content) width, so a row of many previews can grow wider
        // than the clip and become horizontally scrollable. applySizeFit…
        // caps the overall width and toggles the horizontal scroller.
        [NSLayoutConstraint activateConstraints:@[
            [_scroll.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
            [_scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_scroll.topAnchor      constraintEqualToAnchor:self.topAnchor],
            [_scroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor],

            [_outer.leadingAnchor  constraintEqualToAnchor:_scroll.contentView.leadingAnchor],
            [_outer.topAnchor      constraintEqualToAnchor:_scroll.contentView.topAnchor],
        ]];
    }
    return self;
}

// Resize self to fit `_outer` content but cap height at `maxHeight` and
// width at `maxWidth`. Called by configureWithApp: after layout — single
// source of truth for the "cap preview size + show scroller when overflow"
// rule. When the content is wider than the cap (e.g. many window previews
// in one horizontal row), the width overflow toggles a horizontal scroller
// so the user can scroll through all previews instead of the menu being
// clamped to a fixed width.
- (void)applySizeFitWithMaxHeight:(CGFloat)maxHeight maxWidth:(CGFloat)maxWidth {
    [self layoutSubtreeIfNeeded];
    CGSize fitting = _outer.fittingSize;
    _contentWidth = fitting.width;
    _contentHeight = fitting.height;

    CGFloat capH = (maxHeight > 0) ? maxHeight : fitting.height;
    CGFloat finalH = MIN(fitting.height, capH);
    BOOL overflowV = fitting.height > capH;

    CGFloat capW = (maxWidth > 0) ? maxWidth : fitting.width;
    CGFloat finalW = MIN(fitting.width, capW);
    BOOL overflowH = fitting.width > capW;

    _scroll.hasVerticalScroller = overflowV;
    _scroll.verticalScrollElasticity = overflowV
        ? NSScrollElasticityAutomatic
        : NSScrollElasticityNone;
    _scroll.hasHorizontalScroller = overflowH;
    _scroll.horizontalScrollElasticity = overflowH
        ? NSScrollElasticityAutomatic
        : NSScrollElasticityNone;

    // When a horizontal scroller is visible it reserves a few points at the
    // bottom; grow the view height so the scroller doesn't overlap content.
    if (overflowH && _scroll.horizontalScroller) {
        CGFloat barH = NSHeight(_scroll.horizontalScroller.frame);
        if (barH <= 0) barH = 15.0;
        finalH = MIN(finalH + barH, capH > 0 ? capH + barH : finalH + barH);
    }

    self.frame = NSMakeRect(0, 0, finalW, finalH);
}

- (void)configureWithApp:(NSString *)appName
                     pid:(pid_t)pid
                 windows:(NSArray<WindowInfo *> *)windows
              horizontal:(BOOL)horizontal
            targetAspect:(CGFloat)targetAspect
               maxHeight:(CGFloat)maxHeight
                maxWidth:(CGFloat)maxWidth
                 onClick:(void (^)(CGWindowID windowID))onClick {
    pid_t pidForCallbacks = pid;
    _maxWidth = maxWidth;
    MPStackViewRemoveAllArrangedSubviews(_outer);

    // Specialty preview gating — every dedicated view (media, system
    // monitor, calendar, docker containers, browser tabs) is opt-in via
    // the launcher's settings panel. Reading the toggle here keeps the
    // rest of the preview-build path agnostic; the user defaults read is
    // O(1) and the menu builds at hover time, so a fresh value lands on
    // every re-show without needing a notification observer.
    BOOL mediaEnabled = MPPreviewTypeIsEnabled(MPPreviewTypeMediaControls);
    MediaInfo *media = mediaEnabled ? MediaInfoForPID(pid) : nil;
    if (media) {
        MediaControlView *mv = [[MediaControlView alloc] init];
        CGWindowID firstWid = windows.firstObject.windowID;
        BOOL isOnlyWindow = (windows.count == 1);
        mv.onArtworkClick = ^{
            if (firstWid && onClick) {
                onClick(firstWid);
            } else {
                NSRunningApplication *app =
                    [NSRunningApplication runningApplicationWithProcessIdentifier:pidForCallbacks];
                [app activateWithOptions:NSApplicationActivateAllWindows];
            }
        };
        mv.onClose = ^{
            if (isOnlyWindow) QuitApp(pidForCallbacks);
            else if (firstWid) CloseWindow(pidForCallbacks, firstWid);
        };
        mv.onMinimize = ^{ if (firstWid) MinimizeWindow(pidForCallbacks, firstWid); };
        mv.onMaximize = ^{ if (firstWid) MaximizeWindow(pidForCallbacks, firstWid); };
        [mv configureWithInfo:media];
        [_outer addArrangedSubview:mv];

        [self applySizeFitWithMaxHeight:maxHeight maxWidth:0];
        return;
    }

    // Activity Monitor → system metrics dashboard instead of thumbnails.
    // Two trigger paths:
    //  (a) app is running → identify it via NSRunningApplication's bundle id;
    //  (b) app is NOT running → identify it via the Dock entry's bundle URL.
    // Path (b) only fires when the caller used configureWithDockItem: which
    // populates _dockItem with the source DockItem.
    BOOL isAMRunning  = [BundleIDForPID(pid) isEqualToString:kActivityMonitorBundleID];
    BOOL isAMFromDock = (!isAMRunning && IsSystemMonitorDockItem(_dockItem));
    if ((isAMRunning || isAMFromDock) && MPPreviewTypeIsEnabled(MPPreviewTypeSystemMonitor)) {
        SystemMonitorView *smv = [[SystemMonitorView alloc] init];
        CGWindowID firstWid = windows.firstObject.windowID;
        NSURL *dockURL = _dockItem.bundleURL;
        smv.onClick = ^{
            OpenAppOrFallback(firstWid, pidForCallbacks, dockURL, onClick);
        };
        [smv startUpdating];
        [_outer addArrangedSubview:smv];
        [self applySizeFitWithMaxHeight:maxHeight maxWidth:0];
        return;
    }

    // Outlook → calendar meetings preview with fallback to thumbnails.
    // Check the enabled toggle first so a disabled feature never touches
    // the store.json path (no file access attempted when OFF).
    if (MPPreviewTypeIsEnabled(MPPreviewTypeOutlook)
        && IsOutlookApp(pid)
        && [OutlookCalendarView hasCalendarData]) {
        OutlookCalendarView *calView = [[OutlookCalendarView alloc] init];
        CGWindowID firstWid = windows.firstObject.windowID;
        NSURL *dockURL = _dockItem.bundleURL;
        BOOL isOnlyWindow = (windows.count <= 1);
        NSString *outlookTitle = windows.firstObject.title ?: @"Microsoft Outlook";

        calView.titleText = outlookTitle;
        calView.onClick = ^{
            OpenAppOrFallback(firstWid, pidForCallbacks, dockURL, onClick);
        };

        MPWindowControlBlocks ctl =
            MakeWindowControlBlocks(self,
                                    pidForCallbacks, firstWid, isOnlyWindow);
        calView.onClose    = ctl.close;
        calView.onMinimize = ctl.minimize;
        calView.onMaximize = ctl.maximize;

        [_outer addArrangedSubview:calView];
        // Cap the meetings list so it never grows past half-screen. We
        // subtract the PreviewMenuView's outer vertical insets (6+6) so the
        // child only needs to account for its own header chrome.
        [calView setListMaxHeight:(maxHeight > 0 ? maxHeight - 12.0 : 0)];
        [self applySizeFitWithMaxHeight:maxHeight maxWidth:0];
        return;
    }

    // Docker → running containers preview with fallback to thumbnails.
    BOOL isDockerRunning = IsDockerApp(pid);
    BOOL isDockerFromDock = (!isDockerRunning && IsDockerDockItem(_dockItem));
    if ((isDockerRunning || isDockerFromDock)
        && [DockerContainerView hasContainerData]
        && MPPreviewTypeIsEnabled(MPPreviewTypeDocker)) {
        DockerContainerView *dockerView = [[DockerContainerView alloc] init];
        CGWindowID firstWid = windows.firstObject.windowID;
        BOOL isOnlyWindow = (windows.count <= 1);
        NSString *dockerTitle = windows.firstObject.title ?: @"Docker Desktop";

        dockerView.titleText = dockerTitle;
        dockerView.onClick = ^{
            // Note: nil dockURL preserves prior behavior — Docker preview
            // skipped the disk-launch fallback (Activity Monitor still uses it).
            OpenAppOrFallback(firstWid, pidForCallbacks, nil, onClick);
        };

        MPWindowControlBlocks ctl =
            MakeWindowControlBlocks(self,
                                    pidForCallbacks, firstWid, isOnlyWindow);
        dockerView.onClose    = ctl.close;
        dockerView.onMinimize = ctl.minimize;
        dockerView.onMaximize = ctl.maximize;

        [_outer addArrangedSubview:dockerView];
        [dockerView setListMaxHeight:(maxHeight > 0 ? maxHeight - 12.0 : 0)];
        [self applySizeFitWithMaxHeight:maxHeight maxWidth:0];
        return;
    }

    NSStackView *inner = [[NSStackView alloc] initWithFrame:NSZeroRect];
    inner.orientation = horizontal
        ? NSUserInterfaceLayoutOrientationHorizontal
        : NSUserInterfaceLayoutOrientationVertical;
    // Top-align rows so tab lists of different heights line up by their
    // header, not their center — mixing thumbnails and tab lists in one
    // preview looked uneven with CenterY.
    inner.alignment = horizontal ? NSLayoutAttributeTop : NSLayoutAttributeLeading;
    inner.spacing = 8;

    // For Chromium browsers, try to fetch tab lists per window. If SB grants
    // access and a window has 2+ tabs, that window is rendered as a tab list
    // instead of a thumbnail. Single-tab windows always fall back to the
    // regular thumbnail. Same fallback if SB fails / tabs empty / not browser.
    NSRunningApplication *runningApp =
        [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bundleID = runningApp.bundleIdentifier;
    BOOL browserTabsEnabled = MPPreviewTypeIsEnabled(MPPreviewTypeBrowserTabs);
    BOOL isChromium = browserTabsEnabled
                   && [BrowserTabsProvider isChromiumBrowser:bundleID];
    NSDictionary<NSNumber *, BrowserWindow *> *windowMap = nil;
    if (isChromium) {
        windowMap = [BrowserTabsProvider windowMapForBundle:bundleID windows:windows];
    }

    // Cache AX refs for close/minimize on the active Space (Chromium
    // off-Space windows stay hidden from kAXWindows until visited).
    WarmAXWindowCacheForPID(pidForCallbacks);

    // Per SPEC §9: an empty-windows app should not reach this code path
    // (HoverController aborts the show). If it does, render nothing rather
    // than the placeholder.
    __weak typeof(self) weakSelf = self;
    BOOL isOnlyWindow = (windows.count == 1);
    for (WindowInfo *w in windows) {
        CGWindowID wid = w.windowID;

        void (^dismissMenu)(void) = ^{
            NSMenu *menu = [weakSelf enclosingMenuItem].menu;
            [menu cancelTrackingWithoutAnimation];
        };

        BrowserWindow *bw = windowMap[@(wid)];
        NSArray<BrowserTab *> *winTabs = bw.tabs;

        if (winTabs.count >= 2) {
            // Browser window with multiple tabs — render tab list. Header
            // text is the active tab's title (more specific than the raw
            // window title, and consistent with how Chrome itself labels
            // each window in its app menu).
            BrowserTab *activeTab = nil;
            for (BrowserTab *t in winTabs) {
                if (t.isActive) { activeTab = t; break; }
            }
            NSString *headerTitle = activeTab.title.length ? activeTab.title : w.title;

            BrowserTabsRowView *row = [[BrowserTabsRowView alloc] init];
            row.titleText = headerTitle;
            [row setTabs:winTabs];
            [row setListMaxHeight:(maxHeight > 0 ? maxHeight - 12.0 : 0)];

            NSString *capturedBundle = bundleID;
            row.onClose = ^{
                dismissMenu();
                if (isOnlyWindow) QuitApp(pidForCallbacks);
                else              CloseWindow(pidForCallbacks, wid);
            };
            row.onMinimize = ^{
                dismissMenu();
                MinimizeWindow(pidForCallbacks, wid);
            };
            row.onMaximize = ^{
                dismissMenu();
                MaximizeWindow(pidForCallbacks, wid);
            };
            row.onTabClick = ^(BrowserTab *tab) {
                dismissMenu();
                [BrowserTabsProvider switchToTab:tab.tabIndex
                                        inWindow:wid
                                          bundle:capturedBundle
                                             pid:pidForCallbacks];
            };
            BrowserTabsRowView * __weak weakRow = row;
            NSInteger capturedSBID = bw.sbWindowID;
            row.onTabClose = ^(BrowserTab *tab) {
                [BrowserTabsProvider closeTab:tab.tabIndex
                                     inWindow:wid
                                       bundle:capturedBundle];
                // Refresh by SB window's stable id — avoids CG re-matching
                // which would mis-route this row to another window when the
                // CG title hasn't propagated the new active tab yet.
                //
                // NOTE: NSTimer is added to NSRunLoopCommonModes so it
                // actually fires while NSMenu is in modal tracking
                // (dispatch_after on main queue would not).
                NSTimer *timer = [NSTimer timerWithTimeInterval:0.08
                                                        repeats:NO
                                                          block:^(NSTimer *__unused t) {
                    BrowserTabsRowView *strongRow = weakRow;
                    if (!strongRow) return;
                    BrowserWindow *bwFresh =
                        [BrowserTabsProvider windowForSBID:capturedSBID
                                                    bundle:capturedBundle];
                    NSUInteger remaining = bwFresh.tabs.count;
                    if (remaining == 0) {
                        // Window had only one tab left and we closed it →
                        // window is gone. Just dismiss the preview.
                        dismissMenu();
                        return;
                    }
                    // Update header to the (now-current) active tab.
                    BrowserTab *newActive = nil;
                    for (BrowserTab *t in bwFresh.tabs) {
                        if (t.isActive) { newActive = t; break; }
                    }
                    if (newActive.title.length) strongRow.titleText = newActive.title;
                    [strongRow setTabs:bwFresh.tabs];
                }];
                [[NSRunLoop mainRunLoop] addTimer:timer
                                          forMode:NSRunLoopCommonModes];
            };
            row.onNewTab = ^{
                dismissMenu();
                [BrowserTabsProvider newTabInWindow:wid
                                             bundle:capturedBundle
                                                pid:pidForCallbacks];
            };
            [inner addArrangedSubview:row];
            continue;
        }

        // Default — thumbnail row.
        RowView *row = [[RowView alloc] initWithTargetAspect:targetAspect];
        row.titleText = w.title;
        row.thumbnail = CaptureWindowThumbnail(wid, targetAspect);
        row.dim = w.minimized;

        row.onClick = ^{
            dismissMenu();
            if (onClick) onClick(wid);
        };
        row.onClose = ^{
            dismissMenu();
            if (isOnlyWindow) {
                QuitApp(pidForCallbacks);
            } else {
                CloseWindow(pidForCallbacks, wid);
            }
        };
        row.onMinimize = ^{
            dismissMenu();
            MinimizeWindow(pidForCallbacks, wid);
        };
        row.onMaximize = ^{
            dismissMenu();
            MaximizeWindow(pidForCallbacks, wid);
        };
        if (isChromium) {
            NSString *capturedBundle = bundleID;
            row.onNewTab = ^{
                dismissMenu();
                [BrowserTabsProvider newTabInWindow:wid
                                             bundle:capturedBundle
                                                pid:pidForCallbacks];
            };
        }
        [inner addArrangedSubview:row];
    }
    [_outer addArrangedSubview:inner];

    // Equalize heights across all BrowserTabsRowView siblings in this row
    // so each one's "+" footer ends up at the same Y baseline. Without
    // this, a 2-tab list shows its "+" right under the tab list (glued
    // to it), while a 9-tab list shows "+" much lower — they no longer
    // read as a row of equal-height columns. We only equalize among the
    // tab-row views: regular thumbnail RowViews keep their intrinsic
    // (image-driven) height.
    if (horizontal) {
        NSMutableArray<BrowserTabsRowView *> *tabRows = [NSMutableArray array];
        for (NSView *v in inner.arrangedSubviews) {
            if ([v isKindOfClass:[BrowserTabsRowView class]]) {
                [tabRows addObject:(BrowserTabsRowView *)v];
            }
        }
        for (NSUInteger i = 1; i < tabRows.count; i++) {
            [tabRows[i].heightAnchor
                constraintEqualToAnchor:tabRows[0].heightAnchor].active = YES;
        }
    }

    // Only the thumbnail / tab-row path can produce a very wide horizontal
    // row of previews, so this is where the width cap + horizontal scroller
    // kick in. Vertical (single-column) layouts pass through without a cap.
    [self applySizeFitWithMaxHeight:maxHeight maxWidth:(horizontal ? _maxWidth : 0)];
}

@end

#pragma mark - HoverController

// Edge fallback width — used by the hot-zone pre-filter only when the dock
// is autohidden and its items aren't on screen yet. Once items become
// visible (revealing or always-visible), the pre-filter switches to the
// items' bounding rect for a much tighter zone.
static const CGFloat kDockEdgeFallbackPx = 8.0;
// Padding around the items' bounding box — gives a small forgiving zone for
// the pre-filter without spilling into the rest of the screen.
static const CGFloat kDockHotZonePadPx   = 8.0;
// Settle retry config — Dock auto-hide reveal animation is typically <300ms.
// Cap raised to account for the stability gate (one extra retry once
// IsDockSettled passes, to confirm the icon's frame matches across two reads).
static const int     kMaxSettleRetries = 20;     // ~660ms cap
static const int64_t kSettleRetryNs    = 33 * NSEC_PER_MSEC;
// Right-click suppress — let macOS show its context menu unobstructed.
static const NSTimeInterval kSuppressAfterRightClick = 1.0;
// Grace period before dismissing a visible menu when the cursor leaves the
// anchor zone. Cursors travel diagonally from a Dock icon to the preview
// menu and briefly transit through the gap between iconRect and menuRect —
// instant dismiss would kill the menu mid-swipe. 200ms is comfortable for
// human movement but still feels instant when really leaving.
static const NSTimeInterval kDismissGrace = 0.20;

// HoverController acts as the NSMenuDelegate so it can hand AppKit a
// confinementRect for each popUp call. The rect (in screen coords) is the
// box AppKit must keep the menu inside, which is exactly what we need to
// force placement above the icon in always-visible-Dock mode where the
// default popUpMenuPositioningItem clamping fights us.
@interface HoverController () <NSMenuDelegate, MPLauncherSearchPanelDelegate,
                              MPSnippetComposerPanelDelegate>
@end

@implementation HoverController {
    DockMonitor *_monitor;
    // Set by showMenuForItem / showLauncher right before -popUp…, read by
    // confinementRectForMenu:onScreen:. Cleared after popUp returns.
    NSRect _pendingConfinementRect;

    // CGEventTap state
    CFMachPortRef      _eventTap;
    CFRunLoopSourceRef _runLoopSource;
    // Key tap — only while launcher menu is modal (can suppress menu type-ahead).
    CFMachPortRef      _launcherKeyTap;
    CFRunLoopSourceRef _launcherKeyTapSource;
    // When a launcher click was consumed on mouse-down (e.g. it hit the open
    // category dropdown overlay), swallow the matching mouse-up too — otherwise
    // the modal NSMenu activates whatever row sits underneath the overlay on
    // the release event.
    BOOL               _swallowNextLauncherMouseUp;

    // Cached screen geometry. Tap callback runs on main (source attached to
    // main runloop) so no locking is required. Refreshed on DOCK_TICK.
    NSRect             _cachedScreenFrames[8];
    int                _cachedScreenCount;
    CGFloat            _cachedPrimaryH;
    DockOrientation    _cachedOrientation;

    // Menu state — set during popUp tracking only.
    NSMenu   *_currentMenu;
    DockItem *_currentMenuItem;
    NSRect    _activeIconRect;
    NSRect    _activeMenuRect;

    // Single in-flight pending show (also covers post-dismiss switch).
    dispatch_block_t   _pendingShow;
    DockItem          *_pendingShowItem;
    // Delayed dismiss timer — armed when cursor leaves anchor without
    // landing on a different valid icon. Cancelled if cursor returns.
    // Uses NSTimer (added to NSRunLoopCommonModes) because dispatch_after
    // on the main queue runs in NSDefaultRunLoopMode, which is paused
    // while NSMenu is in modal tracking — the block would never fire.
    NSTimer           *_pendingDismissTimer;

    // Launcher mode — set while the launcher panel is up. Suppresses
    // cursor-leave dismiss (user types into the search field; cursor
    // moving away from the panel should not kill it).
    BOOL              _launcherMode;

    // Floating search field — a non-activating NSPanel floated over the empty
    // strip at the top of the launcher view (the menu can't host a working
    // text field). Set only while the launcher is up.
    MPLauncherSearchPanel *_searchPanel;
    LauncherView          *_launcherView;   // weak-ish: valid during launcher tracking

    // Floating "new snippet" composer — another non-activating NSPanel floated
    // over the launcher (the modal NSMenu can't host a working text form). Set
    // only while the launcher is up; shown on demand from the Snippets pane's
    // "+ Add new" and fed keys/clicks by the launcher key tap, taking priority
    // over the search panel while it's visible.
    MPSnippetComposerPanel *_snippetComposer;

    // Timestamp of the most recent launcher dismiss. A second Dock-icon
    // click during the auto-dismiss window first closes the menu (NSMenu's
    // outside-click handler) and *then* delivers the reopen event to us.
    // We swallow that reopen if it lands inside this window so the click
    // behaves as a toggle-close.
    CFAbsoluteTime    _launcherClosedAt;

    // Right-click suppress window.
    NSDate            *_suppressUntil;

    // Opportunistic dock refresh throttle.
    CFAbsoluteTime     _lastDockRefresh;

    // Workspace observer tokens for running-app changes.
    id                 _wsObsLaunch;
    id                 _wsObsTerminate;
    // Fires on active Space change — primes Chromium AppleScript bridges.
    id                 _wsObsSpaceChange;

    // Throttled logging — only emit transitions.
    DockItem *_lastLoggedHit;
    BOOL      _lastLoggedMiss;
}

- (instancetype)initWithDockMonitor:(DockMonitor *)monitor {
    if ((self = [super init])) {
        _monitor = monitor;
        [self refreshScreenCache];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    NSNotificationCenter *wsnc = [[NSWorkspace sharedWorkspace] notificationCenter];
    if (_wsObsLaunch)      [wsnc removeObserver:_wsObsLaunch];
    if (_wsObsTerminate)   [wsnc removeObserver:_wsObsTerminate];
    if (_wsObsSpaceChange) [wsnc removeObserver:_wsObsSpaceChange];
    // Disarm anything still scheduled — a live timer/block firing after
    // teardown would message a dead object.
    [_pendingDismissTimer invalidate];
    _pendingDismissTimer = nil;
    if (_pendingShow) {
        dispatch_block_cancel(_pendingShow);
        _pendingShow = nil;
    }
    if (_eventTap) {
        CGEventTapEnable(_eventTap, false);
        if (_runLoopSource) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), _runLoopSource, kCFRunLoopCommonModes);
            CFRelease(_runLoopSource);
        }
        CFRelease(_eventTap);
    }
    [self removeLauncherKeyTap];
}

#pragma mark - Cache

- (void)refreshScreenCache {
    _cachedOrientation = GetDockOrientation();
    _cachedPrimaryH    = PrimaryScreenHeight();
    int i = 0;
    for (NSScreen *s in NSScreen.screens) {
        if (i >= 8) break;
        _cachedScreenFrames[i++] = s.frame;
    }
    _cachedScreenCount = i;
}

// Returns the cached frame of the screen containing the given Cocoa point,
// or NULL if none (cursor off all screens — shouldn't normally happen).
- (NSRect *)cachedScreenForCocoaPoint:(NSPoint)p {
    for (int i = 0; i < _cachedScreenCount; i++) {
        if (NSPointInRect(p, _cachedScreenFrames[i])) {
            return &_cachedScreenFrames[i];
        }
    }
    return NULL;
}

#pragma mark - Start

- (void)start {
    // Event-driven dock refresh instead of a 2-second timer.
    // 1. Screen layout changes (resolution, display connect/disconnect).
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(_screenDidChange:)
               name:NSApplicationDidChangeScreenParametersNotification object:nil];
    // 2. Running-app changes (launch/quit) — dock items change.
    __weak typeof(self) weakSelf = self;
    NSNotificationCenter *wsnc = [[NSWorkspace sharedWorkspace] notificationCenter];
    _wsObsLaunch = [wsnc addObserverForName:NSWorkspaceDidLaunchApplicationNotification
                                     object:nil queue:nil
                                 usingBlock:^(NSNotification *__unused n) {
        [weakSelf _deferredDockRefresh];
    }];
    _wsObsTerminate = [wsnc addObserverForName:NSWorkspaceDidTerminateApplicationNotification
                                        object:nil queue:nil
                                    usingBlock:^(NSNotification *n) {
        NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
        if (app.processIdentifier > 0) {
            InvalidateAXWindowCacheForPID(app.processIdentifier);
        }
        [weakSelf _deferredDockRefresh];
    }];

    // 3. Active-Space change previously warmed the Chromium AppleScript
    // bridge here. That fired an Apple Event ("count windows") on every
    // Space switch, which could surface an Automation TCC prompt outside
    // the Settings toggle flow — exactly the lazy permission request we
    // now forbid. Tab reading still primes lazily on hover (when the
    // Browser Tabs preview is enabled and already authorized), so no
    // space-change warm is needed.
    _wsObsSpaceChange = nil;

    [self installEventTap];
}

- (void)_screenDidChange:(NSNotification *__unused)note {
    [self refreshScreenCache];
    [_monitor refresh];
    _lastDockRefresh = CFAbsoluteTimeGetCurrent();
}

// Coalesce rapid launch/quit bursts into a single refresh 0.3s later.
- (void)_deferredDockRefresh {
    static dispatch_block_t pending;
    if (pending) dispatch_block_cancel(pending);
    __weak typeof(self) ws = self;
    pending = dispatch_block_create(0, ^{
        __strong typeof(ws) self2 = ws;
        if (!self2) return;
        [self2->_monitor refresh];
        self2->_lastDockRefresh = CFAbsoluteTimeGetCurrent();
        pending = nil;
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(300 * NSEC_PER_MSEC)),
                   dispatch_get_main_queue(), pending);
}

#pragma mark - Launcher key tap (modal NSMenu)

static CGEventRef MPLauncherKeyTapCallback(CGEventTapProxy proxy __unused,
                                           CGEventType type,
                                           CGEventRef event,
                                           void *refcon) {
    HoverController *self = (__bridge HoverController *)refcon;
    if (!self) return event;

    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (self->_launcherKeyTap) CGEventTapEnable(self->_launcherKeyTap, true);
        return event;
    }
    if (!self->_launcherMode) return event;

    // Left-clicks: route into the floating search panel when they land on it
    // (the modal NSMenu tracking loop otherwise swallows them, so click-to-
    // focus / clear-button / click-outside-to-unfocus never reach the panel).
    // The modal NSMenu activates a row on mouse-UP. If we consumed the matching
    // mouse-down (dropdown click), swallow the up too so the menu doesn't
    // activate the app sitting under the overlay.
    // Cursor moves drive hover in the open category list — NSTrackingArea
    // delivery is unreliable inside the modal NSMenu loop (hover only woke up
    // after a scroll). Never consume; just forward the position.
    if (type == kCGEventMouseMoved) {
        if (self->_launcherView) {
            CGPoint p = CGEventGetLocation(event);
            NSPoint cocoa = NSMakePoint(p.x, self->_cachedPrimaryH - p.y);
            void (^work)(void) = ^{
                [self->_launcherView handleLauncherMouseMovedAtScreenPoint:cocoa];
            };
            if ([NSThread isMainThread]) work();
            else dispatch_async(dispatch_get_main_queue(), work);
        }
        return event;
    }

    if (type == kCGEventLeftMouseUp) {
        if (self->_swallowNextLauncherMouseUp) {
            self->_swallowNextLauncherMouseUp = NO;
            return NULL;
        }
        return event;
    }

    // Left-button drag — used only to extend the search field's selection.
    // The drag never reaches the panel natively while the menu tracks, so we
    // forward the screen point and let the panel update its selection.
    if (type == kCGEventLeftMouseDragged) {
        if (self->_snippetComposer.isVisible || self->_searchPanel.isVisible) {
            CGPoint p = CGEventGetLocation(event);
            NSPoint cocoa = NSMakePoint(p.x, self->_cachedPrimaryH - p.y);
            void (^work)(void) = ^{
                if (self->_snippetComposer.isVisible) {
                    [self->_snippetComposer handleDragAtScreenPoint:cocoa];
                } else {
                    [self->_searchPanel handleDragAtScreenPoint:cocoa];
                }
            };
            if ([NSThread isMainThread]) work();
            else dispatch_async(dispatch_get_main_queue(), work);
        }
        return event;
    }

    if (type == kCGEventLeftMouseDown) {
        CGPoint p = CGEventGetLocation(event);  // top-left origin, screen px
        NSPoint cocoa = NSMakePoint(p.x, self->_cachedPrimaryH - p.y);
        __block BOOL consume = NO;
        void (^work)(void) = ^{
            // Composer: while it's up, a click on its own frame is routed to it.
            // A click anywhere outside the form cancels it immediately and is
            // allowed to fall through to the launcher below (so e.g. switching
            // sidebar items takes a single click and the form never lingers on
            // top of other launcher elements).
            if (self->_snippetComposer.isVisible) {
                if (NSPointInRect(cocoa, self->_snippetComposer.frame)) {
                    if ([self->_snippetComposer handleClickAtScreenPoint:cocoa]) {
                        consume = YES;
                    }
                    return;
                }
                [self _closeSnippetComposer];
                // Fall through: do NOT return, so the click also reaches the
                // launcher (sidebar, toolbar, etc.) on the same press.
            }
            BOOL panelVisible = self->_searchPanel.isVisible;
            BOOL inPanel = panelVisible
                && NSPointInRect(cocoa, self->_searchPanel.frame);
            if (inPanel) {
                [self->_searchPanel handleClickAtScreenPoint:cocoa];
                consume = YES;
                return;
            }
            if (panelVisible) [self->_searchPanel resignFieldFocus];
            // Route the click into the launcher so the open category dropdown
            // can claim it (its own local monitor never fires inside the modal
            // NSMenu loop). If the launcher consumes it, suppress the click so
            // it doesn't also fall through to the app grid underneath.
            if ([self->_launcherView handleLauncherClickAtScreenPoint:cocoa]) {
                consume = YES;
                return;
            }
            // A click outside the menu's own rect dismisses the menu. The menu
            // window then plays a close animation, so popUpMenu / menuDidClose
            // fire late and the child search panel visibly lingers. Detect the
            // dismissing click here and hide the panel up-front so it vanishes
            // together with the menu.
            NSWindow *mw = self->_searchPanel.parentWindow;
            BOOL inMenu = mw && NSPointInRect(cocoa, mw.frame);
            if (panelVisible && !inMenu) {
                [self->_searchPanel dismiss];
            }
        };
        if ([NSThread isMainThread]) work();
        else dispatch_sync(dispatch_get_main_queue(), work);
        if (consume) self->_swallowNextLauncherMouseUp = YES;
        return consume ? NULL : event;
    }

    if (type != kCGEventKeyDown) return event;

    if (MPHandleInputSourceHotKeyCGEvent(event)) {
        return NULL;
    }

    NSEvent *ev = [NSEvent eventWithCGEvent:event];
    if (!ev) return event;

    // Esc dismisses the menu (with its close animation) — hide the child panel
    // up-front so it doesn't linger behind the vanishing menu. EXCEPT while the
    // composer is up: there Esc only closes the composer (handled below), the
    // launcher stays open.
    if (CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode) == 53
        && !self->_snippetComposer.isVisible) {
        if (self->_searchPanel.isVisible) {
            void (^hide)(void) = ^{ [self->_searchPanel dismiss]; };
            if ([NSThread isMainThread]) hide();
            else dispatch_async(dispatch_get_main_queue(), hide);
        }
    }

    __block BOOL consumed = NO;
    void (^work)(void) = ^{
        // The composer takes priority over search/launcher key handling while
        // it's up — it owns the whole keyboard until saved or cancelled.
        if (self->_snippetComposer.isVisible) {
            consumed = [self->_snippetComposer handleGlobalKeyDown:ev];
        } else if (self->_searchPanel.isVisible) {
            consumed = [self->_searchPanel handleGlobalKeyDown:ev];
        } else if (self->_launcherView) {
            consumed = [self->_launcherView handleMenuKeyEvent:ev];
        }
    };
    if ([NSThread isMainThread]) {
        work();
    } else {
        dispatch_sync(dispatch_get_main_queue(), work);
    }

    if (consumed) {
        return NULL;
    }
    return event;
}

- (void)installLauncherKeyTap {
    if (_launcherKeyTap) return;

    CGEventMask mask = CGEventMaskBit(kCGEventKeyDown)
                     | CGEventMaskBit(kCGEventLeftMouseDown)
                     | CGEventMaskBit(kCGEventLeftMouseUp)
                     | CGEventMaskBit(kCGEventLeftMouseDragged)
                     | CGEventMaskBit(kCGEventMouseMoved);
    _launcherKeyTap = CGEventTapCreate(kCGSessionEventTap,
                                     kCGHeadInsertEventTap,
                                     kCGEventTapOptionDefault,
                                     mask,
                                     MPLauncherKeyTapCallback,
                                     (__bridge void *)self);
    if (!_launcherKeyTap) {
        return;
    }
    _launcherKeyTapSource = CFMachPortCreateRunLoopSource(NULL, _launcherKeyTap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), _launcherKeyTapSource, kCFRunLoopCommonModes);
    CGEventTapEnable(_launcherKeyTap, true);
}

- (void)removeLauncherKeyTap {
    if (!_launcherKeyTap) return;
    CGEventTapEnable(_launcherKeyTap, false);
    if (_launcherKeyTapSource) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), _launcherKeyTapSource, kCFRunLoopCommonModes);
        CFRelease(_launcherKeyTapSource);
        _launcherKeyTapSource = NULL;
    }
    CFRelease(_launcherKeyTap);
    _launcherKeyTap = NULL;
}

#pragma mark - CGEventTap

static CGEventRef MPHoverTapCallback(CGEventTapProxy proxy __unused,
                                      CGEventType type,
                                      CGEventRef event,
                                      void *refcon) {
    HoverController *self = (__bridge HoverController *)refcon;
    if (!self) return event;

    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        CGEventTapEnable(self->_eventTap, true);
        return event;
    }

    switch (type) {
        case kCGEventMouseMoved: {
            if (self->_launcherMode) return event;
            if (!self->_currentMenu) {
                CGPoint loc = CGEventGetLocation(event);
                if (![self isInDockHotZone:loc]) return event;
            }
            [self updateHover];
            break;
        }
        case kCGEventLeftMouseDown:
            [self handleLeftMouseDown];
            break;
        case kCGEventRightMouseDown:
            [self handleRightMouseDown];
            break;
        default: break;
    }
    return event;
}

- (void)installEventTap {
    CGEventMask mask = CGEventMaskBit(kCGEventMouseMoved)
                     | CGEventMaskBit(kCGEventLeftMouseDown)
                     | CGEventMaskBit(kCGEventRightMouseDown);

    _eventTap = CGEventTapCreate(kCGSessionEventTap,
                                 kCGHeadInsertEventTap,
                                 kCGEventTapOptionListenOnly,
                                 mask,
                                 MPHoverTapCallback,
                                 (__bridge void *)self);
    if (!_eventTap) {
        return;
    }
    _runLoopSource = CFMachPortCreateRunLoopSource(NULL, _eventTap, 0);
    // kCFRunLoopCommonModes — tap fires inside NSMenu modal tracking too.
    CFRunLoopAddSource(CFRunLoopGetMain(), _runLoopSource, kCFRunLoopCommonModes);
    CGEventTapEnable(_eventTap, true);
}

- (BOOL)isInDockHotZone:(CGPoint)axLoc {
    // Convert to Cocoa, find the screen the cursor sits on — multi-monitor safe.
    NSPoint cocoa = NSMakePoint(axLoc.x, _cachedPrimaryH - axLoc.y);
    NSRect *screen = [self cachedScreenForCocoaPoint:cocoa];
    if (!screen) return NO;

    // Primary check — actual dock items' bounding rect, padded slightly.
    // Covers always-visible dock and any partially-revealed autohide state
    // where at least some icons have crossed onto the screen.
    CGRect dockAX = [_monitor itemsBoundingAXFrame];
    if (!CGRectIsNull(dockAX) && dockAX.size.width > 0 && dockAX.size.height > 0) {
        NSRect dockCocoa = NSMakeRect(dockAX.origin.x,
                                       _cachedPrimaryH - dockAX.origin.y - dockAX.size.height,
                                       dockAX.size.width,
                                       dockAX.size.height);
        NSRect expanded = NSInsetRect(dockCocoa,
                                      -kDockHotZonePadPx, -kDockHotZonePadPx);
        if (NSPointInRect(cocoa, expanded)) return YES;
    }

    // Fallback — autohide hidden state, items reported off-screen. A tight
    // edge strip (much narrower than the old proximity zone) is enough to
    // catch the cursor approaching the reveal sensor; once macOS starts
    // revealing the dock, the items' bounding box takes over above.
    switch (_cachedOrientation) {
        case DockOrientationBottom:
            return cocoa.y < screen->origin.y + kDockEdgeFallbackPx;
        case DockOrientationTop:
            return cocoa.y > screen->origin.y + screen->size.height - kDockEdgeFallbackPx;
        case DockOrientationLeft:
            return cocoa.x < screen->origin.x + kDockEdgeFallbackPx;
        case DockOrientationRight:
            return cocoa.x > screen->origin.x + screen->size.width - kDockEdgeFallbackPx;
        default:
            return NO;
    }
}

#pragma mark - Hover state machine

- (void)updateHover {
    if (_suppressUntil && _suppressUntil.timeIntervalSinceNow > 0) return;

    NSPoint mouseCocoa = [NSEvent mouseLocation];
    CGPoint ax = CocoaToAX(mouseCocoa);

    DockItem *hit = [_monitor itemAtAXPoint:ax];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    BOOL nearDock = [self isInDockHotZone:ax];
    if (!hit && nearDock && (now - _lastDockRefresh) > 0.2) {
        [_monitor refresh];
        [self refreshScreenCache];
        _lastDockRefresh = now;
        hit = [_monitor itemAtAXPoint:ax];
    }

    BOOL isApp = hit && [hit.subrole isEqualToString:@"AXApplicationDockItem"];
    // System Monitor dashboard is a self-contained preview that doesn't need
    // the source app (Activity Monitor) to be running — allow hover even
    // when hit.running is NO. Same for Docker containers. Both paths are
    // gated on their respective settings: a not-running placeholder is
    // worthless when the user hasn't opted into the dashboard.
    BOOL isSystemMonitor = isApp && IsSystemMonitorDockItem(hit)
                            && MPPreviewTypeIsEnabled(MPPreviewTypeSystemMonitor);
    BOOL isDockerContainers = isApp && IsDockerDockItem(hit)
                            && [DockerContainerView hasContainerData]
                            && MPPreviewTypeIsEnabled(MPPreviewTypeDocker);
    BOOL valid = isApp && ((hit.running && hit.pid > 0) || isSystemMonitor || isDockerContainers);

    [self logHoverTransition:hit nearDock:nearDock];

    // CASE A — menu currently up.
    if (_currentMenu) {
        // Launcher panel is dismissed only by Esc, outside-click, or
        // explicit activation — never by cursor leaving its rect. Skip
        // the whole CASE A state machine while it's up.
        if (_launcherMode) return;

        BOOL inAnchor = NSPointInRect(mouseCocoa, _activeMenuRect) ||
                        NSPointInRect(mouseCocoa, _activeIconRect);
        if (inAnchor) {
            // Cursor returned (or never left) — cancel any pending dismiss.
            if (_pendingDismissTimer) {
                [_pendingDismissTimer invalidate];
                _pendingDismissTimer = nil;
            }
            return;
        }

        // Cursor landed on a *different* valid icon — switch instantly.
        if (valid && ![hit.title isEqualToString:_currentMenuItem.title]) {
            if (_pendingDismissTimer) {
                [_pendingDismissTimer invalidate];
                _pendingDismissTimer = nil;
            }
            [_currentMenu cancelTrackingWithoutAnimation];
            [self schedulePendingShow:hit];
            return;
        }

        // Cursor in dead zone — arm a delayed dismiss so a diagonal swipe
        // from icon to menu can land without losing the preview mid-flight.
        if (!_pendingDismissTimer) {
            __weak typeof(self) weakSelf = self;
            NSTimer *t = [NSTimer timerWithTimeInterval:kDismissGrace
                                                repeats:NO
                                                  block:^(NSTimer *__unused timer) {
                __strong typeof(weakSelf) self2 = weakSelf;
                if (!self2) return;
                self2->_pendingDismissTimer = nil;
                if (!self2->_currentMenu) return;
                NSPoint p = [NSEvent mouseLocation];
                if (NSPointInRect(p, self2->_activeMenuRect) ||
                    NSPointInRect(p, self2->_activeIconRect)) {
                    // Cursor re-entered between scheduling and firing.
                    return;
                }
                [self2->_currentMenu cancelTrackingWithoutAnimation];
            }];
            // CommonModes so it fires under NSMenu modal tracking
            // (NSEventTrackingRunLoopMode is part of common modes by default).
            [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
            _pendingDismissTimer = t;
        }
        return;
    }

    // CASE B — no menu.
    if (!valid) {
        if (_pendingShow) {
            dispatch_block_cancel(_pendingShow);
            _pendingShow = nil;
            _pendingShowItem = nil;
        }
        return;
    }
    [self schedulePendingShow:hit];
}

- (void)logHoverTransition:(DockItem *)hit nearDock:(BOOL)nearDock {
    if (hit) {
        if (hit != _lastLoggedHit) {
            _lastLoggedHit = hit;
        }
        _lastLoggedMiss = NO;
    } else if (nearDock) {
        if (!_lastLoggedMiss) {
            _lastLoggedMiss = YES;
        }
        _lastLoggedHit = nil;
    } else {
        _lastLoggedHit = nil;
        _lastLoggedMiss = NO;
    }
}

#pragma mark - Pending show

// Coalesce-friendly scheduler. Idempotent on same target (no churn when the
// cursor lingers). Always re-validates the cursor at fire time so rapid swipes
// don't open menus for icons the user has already passed.
//
// Idempotency check uses `_pendingShowItem` alone (not `_pendingShow`)
// because the empty-app gate path inside the block clears `_pendingShow`
// but intentionally keeps `_pendingShowItem` to block re-fire on a
// windowless app. Cursor moving to a different icon (or off-dock) clears
// `_pendingShowItem` in updateHover.
- (void)schedulePendingShow:(DockItem *)item {
    if (_pendingShowItem
        && [_pendingShowItem.title isEqualToString:item.title]) {
        return;
    }
    if (_pendingShow) {
        dispatch_block_cancel(_pendingShow);
        _pendingShow = nil;
    }

    _pendingShowItem = item;
    NSString *targetTitle = item.title;
    __weak typeof(self) weakSelf = self;
    __block int settleRetries = 0;
    // Stability gate — track the icon's AX frame across retries so we only
    // proceed when two consecutive reads return the same position. Settle
    // alone (IsDockSettled) catches "icon close to its final spot", but the
    // icon can pass through that threshold mid-animation; pairing settle
    // with frame equality between retries guarantees motion has stopped.
    __block CGRect lastFrame = CGRectNull;
    __block BOOL   sawSettled = NO;

    _pendingShow = dispatch_block_create(0, ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;

        // 1. Re-validate cursor still on target icon.
        NSPoint mouse = [NSEvent mouseLocation];
        CGPoint axNow = CocoaToAX(mouse);
        DockItem *cur = [self2->_monitor itemAtAXPoint:axNow];
        if (!cur || ![cur.title isEqualToString:targetTitle]) {
            self2->_pendingShow = nil;
            self2->_pendingShowItem = nil;
            return;
        }

        // 2. Settle + stability gate.
        //   • settled=YES & first encounter → record frame, retry once to
        //     confirm motion stopped (frame equal across reads).
        //   • settled=YES & frame equal to previous → proceed.
        //   • settled=NO → keep waiting.
        DockOrientation o = GetDockOrientation();
        BOOL settled = IsDockSettled(cur, o);
        BOOL stable = sawSettled && CGRectEqualToRect(cur.frame, lastFrame);
        BOOL ready  = settled && stable;
        lastFrame   = cur.frame;
        if (settled) sawSettled = YES;

        if (!ready && settleRetries < kMaxSettleRetries) {
            settleRetries++;
            [self2->_monitor refresh];
            self2->_lastDockRefresh = CFAbsoluteTimeGetCurrent();
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kSettleRetryNs),
                           dispatch_get_main_queue(), self2->_pendingShow);
            return;
        }

        // 3. Don't open a menu while the previous one is still tearing down
        // (e.g., after a cancelTracking from CASE A). Re-arm a tiny retry.
        if (self2->_currentMenu) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kSettleRetryNs),
                           dispatch_get_main_queue(), self2->_pendingShow);
            return;
        }

        // 4. Empty-app gate. If the app has no real windows AND no media,
        // we don't trigger our menu — the system tooltip handles it. We
        // CLEAR `_pendingShow` (block done) but KEEP `_pendingShowItem`
        // set, so the idempotency check at the top of schedulePendingShow
        // rejects further attempts on this same icon. Without this, every
        // mouse-moved over a windowless app re-schedules and re-fires the
        // block tens of times per second.
        NSArray<WindowInfo *> *windows = WindowsForPID(cur.pid);
        // Same gating logic as configureWithApp:: skip the MR helper
        // round-trip entirely when the media widget is disabled, so the
        // empty-app gate doesn't keep an otherwise-windowless app's
        // preview alive just because something is playing in it.
        MediaInfo *media = MPPreviewTypeIsEnabled(MPPreviewTypeMediaControls)
                         ? MediaInfoForPID(cur.pid)
                         : nil;
        BOOL isSystemMonitor = IsSystemMonitorDockItem(cur)
                            && MPPreviewTypeIsEnabled(MPPreviewTypeSystemMonitor);
        BOOL isDockerWithData = IsDockerDockItem(cur)
                            && [DockerContainerView hasContainerData]
                            && MPPreviewTypeIsEnabled(MPPreviewTypeDocker);
        if (windows.count == 0 && media == nil && !isSystemMonitor && !isDockerWithData) {
            self2->_pendingShow = nil;
            // _pendingShowItem stays — cleared in updateHover when cursor
            // moves off a valid icon.
            return;
        }

        self2->_pendingShow = nil;
        self2->_pendingShowItem = nil;
        [self2 showMenuForItem:cur withWindows:windows media:media];
    });

    // Instant — next runloop tick. Multiple rapid moves coalesce because
    // the next schedulePendingShow cancels the previous block.
    dispatch_async(dispatch_get_main_queue(), _pendingShow);
}

#pragma mark - Mouse-down handlers

- (void)handleRightMouseDown {
    _suppressUntil = [NSDate dateWithTimeIntervalSinceNow:kSuppressAfterRightClick];
    if (_pendingShow) {
        dispatch_block_cancel(_pendingShow);
        _pendingShow = nil;
        _pendingShowItem = nil;
    }
    if (_pendingDismissTimer) {
        [_pendingDismissTimer invalidate];
        _pendingDismissTimer = nil;
    }
    if (_currentMenu) [_currentMenu cancelTrackingWithoutAnimation];
}

- (void)handleLeftMouseDown {
    _suppressUntil = nil;
    // Instant-dismiss policy handles clicks outside the menu via MOUSE_MOVED.
}

#pragma mark - Menu show

- (void)showMenuForItem:(DockItem *)item
            withWindows:(NSArray<WindowInfo *> *)windows
                  media:(MediaInfo *)media {
    if (_currentMenu) {
        return;
    }

    DockOrientation orient = GetDockOrientation();
    BOOL horizontal = (orient == DockOrientationBottom || orient == DockOrientationTop);

    // Anchor screen — the display the icon lives on. Drives thumbnail aspect
    // and menu position.
    CGFloat iconCenterAXX = item.frame.origin.x + item.frame.size.width / 2.0;
    CGFloat iconCenterAXY = item.frame.origin.y + item.frame.size.height / 2.0;
    NSScreen *anchorScreen = ScreenContainingAXPoint(CGPointMake(iconCenterAXX, iconCenterAXY));
    CGFloat anchorAspect = anchorScreen.frame.size.width / anchorScreen.frame.size.height;

    // Size caps differ by dock orientation, matching the layout axis:
    //   • Horizontal dock → previews in a ROW. Width grows up to the screen
    //     (then horizontal scroll); height is capped at half-screen so a long
    //     per-window list (Chrome tabs, Docker) scrolls vertically inside.
    //   • Vertical dock → previews in a COLUMN. Height grows up to the screen
    //     (then vertical scroll); width is the column's natural width.
    CGFloat usableH = anchorScreen.visibleFrame.size.height;
    CGFloat usableW = anchorScreen.visibleFrame.size.width;
    CGFloat maxPreviewH = horizontal ? (usableH * 0.5) : (usableH - 20.0);
    CGFloat maxPreviewW = horizontal ? (usableW - 20.0) : 0.0;

    PreviewMenuView *view = [[PreviewMenuView alloc] init];
    [view configureWithDockItem:item
                        windows:windows
                     horizontal:horizontal
                   targetAspect:anchorAspect
                      maxHeight:maxPreviewH
                       maxWidth:maxPreviewW
                        onClick:^(CGWindowID wid) {
        NSRunningApplication *ra =
            [NSRunningApplication runningApplicationWithProcessIdentifier:item.pid];
        NSString *bid = ra.bundleIdentifier;
        if ([BrowserTabsProvider isChromiumBrowser:bid]) {
            [BrowserTabsProvider focusWindow:wid sbWindowID:0 bundle:bid pid:item.pid];
        } else {
            RaiseWindow(item.pid, wid);
        }
    }];

    NSMenu *menu = [[NSMenu alloc] init];
    menu.autoenablesItems = NO;
    NSMenuItem *menuItem = [[NSMenuItem alloc] init];
    menuItem.view = view;
    [menu addItem:menuItem];

    // Compute menu position in global Cocoa coords. Conversion uses primary
    // screen height — works for icons on any screen because AX coords are
    // global. anchorScreen drives visibleFrame-based clamping so the menu
    // never lands inside an always-visible Dock strip.
    MPMenuAnchor anchor = MPComputeMenuAnchor(item.frame, orient,
                                              view.frame.size, _cachedPrimaryH,
                                              anchorScreen);

    // Parallel-axis clamp for horizontal docks — a wide preview row (many
    // window previews) centered over an edge icon would otherwise run off
    // the side of the screen. Keep it inside the anchor screen's frame.
    if (horizontal && anchorScreen) {
        NSRect sf = anchorScreen.frame;
        NSSize vs = view.frame.size;
        if (anchor.loc.x < sf.origin.x + 10) anchor.loc.x = sf.origin.x + 10;
        if (anchor.loc.x + vs.width > sf.origin.x + sf.size.width - 10) {
            anchor.loc.x = sf.origin.x + sf.size.width - vs.width - 10;
        }
        anchor.menuRect.origin.x = anchor.loc.x;
    }

    _currentMenu = menu;
    _currentMenuItem = item;
    _activeIconRect = anchor.iconCocoaRect;
    _activeMenuRect = anchor.menuRect;


    // Hand AppKit a tight confinementRect via NSMenuDelegate so it stops
    // applying its own visibleFrame clamp (which placed previews mid-screen
    // when the Dock was always visible). MPApplyNoPaddingHack disables the
    // 4pt chrome strips that otherwise spawn scroll chevrons.
    _pendingConfinementRect = MPBuildConfinementRect(anchor.menuRect, orient);
    menu.delegate = self;
    MPApplyNoPaddingHack(menu);

    [menu popUpMenuPositioningItem:nil atLocation:anchor.loc inView:nil];

    menu.delegate = nil;
    _pendingConfinementRect = NSZeroRect;
    _currentMenu = nil;
    _currentMenuItem = nil;
    _activeIconRect = NSZeroRect;
    _activeMenuRect = NSZeroRect;
    if (_pendingDismissTimer) {
        [_pendingDismissTimer invalidate];
        _pendingDismissTimer = nil;
    }
}

#pragma mark - NSMenuDelegate

- (NSRect)confinementRectForMenu:(NSMenu * __unused)menu
                        onScreen:(NSScreen * __unused)screen {
    // Returning NSZeroRect signals "use screen defaults" (which is what we
    // want for any popUp not driven by us). When _pendingConfinementRect
    // is non-empty (set by show… right before popUp), AppKit must keep
    // the menu inside that rect.
    if (NSEqualRects(_pendingConfinementRect, NSZeroRect)) {
        return NSZeroRect;
    }
    return _pendingConfinementRect;
}

- (void)menuDidClose:(NSMenu * __unused)menu {
    // popUpMenu… only returns after the menu's close animation finishes, so
    // dismissing the floating search panel there makes it linger behind the
    // vanishing menu. menuDidClose: fires as the menu starts closing — hide the
    // panel here so the two disappear together.
    [_searchPanel dismiss];
}

- (void)menuWillOpen:(NSMenu * __unused)menu {
    // AppKit hasn't placed the popup window yet at this delegate event —
    // defer the scroll-clip fix until the NSPopupMenuWindow exists. The
    // timer must be registered on NSEventTrackingRunLoopMode (the mode the
    // run loop spins in while a menu tracks); plain dispatch_async lands in
    // NSDefaultRunLoopMode and won't fire while a menu is up.
    // Block-based timer: a target-based one would retain self until it fires.
    __weak typeof(self) weakSelf = self;
    NSTimer *t = [NSTimer timerWithTimeInterval:0.0 repeats:NO
                                          block:^(NSTimer *timer) {
        [weakSelf _applyMenuScrollFix:timer];
    }];
    [[NSRunLoop mainRunLoop] addTimer:t forMode:NSEventTrackingRunLoopMode];
    [[NSRunLoop mainRunLoop] addTimer:t forMode:NSDefaultRunLoopMode];
}

- (void)_applyMenuScrollFix:(NSTimer * __unused)timer {
    NSWindow *menuWindow = nil;
    for (NSWindow *w in [NSApp windows]) {
        if (!w.isVisible) continue;
        NSString *cls = NSStringFromClass([w class]);
        if (![cls containsString:@"PopupMenuWindow"]
            && ![cls containsString:@"MenuWindow"]) continue;
        MPDisableMenuScrollClip(w);
        if (_launcherMode) MPRoundMenuCorners(w);
        else if (w.contentView) {
            // NSMenu clamps a custom-view item's window to a fraction of the
            // screen, well below both our content and the screen. Expand the
            // window up to the screen's usable size along the dock's layout
            // axis (horizontal dock → grow width; vertical dock → grow height)
            // so the previews can use the full screen, then enable the matching
            // scroller for whatever still overflows. Re-applied on a short
            // delay because AppKit re-clamps the window a beat after it opens.
            BOOL horizontalDock = (_cachedOrientation == DockOrientationBottom
                                   || _cachedOrientation == DockOrientationTop);
            NSWindow *cw = w;
            __weak typeof(self) weakSelf = self;
            void (^expand)(void) = ^{
                if (horizontalDock) MPWidenPreviewMenuWindow(cw);
                else                MPHeightenPreviewMenuWindow(cw);
                // The window is resized/repositioned by the expansion, so the
                // cursor-leave hover zone (computed at popUp from the original
                // small frame) is now stale and shrinks the live preview's
                // reachable area. Re-sync it to the real on-screen frame.
                __strong typeof(weakSelf) self2 = weakSelf;
                if (self2) self2->_activeMenuRect = cw.frame;
            };
            expand();
            for (NSNumber *d in @[ @0.016, @0.05, @0.2 ]) {
                NSTimer *t = [NSTimer timerWithTimeInterval:d.doubleValue repeats:NO
                    block:^(NSTimer *__unused tt){
                        if (cw.isVisible) expand();
                    }];
                [[NSRunLoop mainRunLoop] addTimer:t forMode:NSEventTrackingRunLoopMode];
                [[NSRunLoop mainRunLoop] addTimer:t forMode:NSDefaultRunLoopMode];
            }
        }
        menuWindow = w;
    }

    // AppKit re-themes the popup's frame view shortly after it opens (shadow /
    // background redraw), which clears the layer corner radius we just set.
    // Re-apply it a couple of times on the tracking run-loop mode so the
    // rounded corners actually stick once the window has settled.
    if (_launcherMode && menuWindow) {
        __weak HoverController *weakSelf = self;
        NSWindow *mw = menuWindow;
        for (NSNumber *delay in @[ @0.016, @0.05, @0.15 ]) {
            NSTimer *t = [NSTimer timerWithTimeInterval:delay.doubleValue
                                                repeats:NO
                                                  block:^(NSTimer * __unused tt) {
                if (weakSelf && mw.isVisible) MPRoundMenuCorners(mw);
            }];
            [[NSRunLoop mainRunLoop] addTimer:t forMode:NSEventTrackingRunLoopMode];
            [[NSRunLoop mainRunLoop] addTimer:t forMode:NSDefaultRunLoopMode];
        }
    }

    // Launcher: float the search panel over the empty strip at the top of the
    // RIGHT pane only — i.e. starting after the sidebar, lined up with the
    // app-grid column (where the user expects it), not spanning the sidebar.
    // The horizontal inset must match LauncherView's layout:
    //   sidebar leading = 10, sidebar width = kSidebarWidth, gap = 10.
    if (_launcherMode && _searchPanel && menuWindow) {
        NSRect mf = menuWindow.frame;
        const CGFloat leftInset  = 10 + kSidebarWidth + 10;  // right pane leading
        const CGFloat rightInset = 10;                        // right pane trailing
        // The field has an 8pt margin inside the panel (room for the focus
        // ring). Grow the panel by that margin on each side so the field's
        // text box still lines up exactly with the app-grid column.
        const CGFloat fieldMargin = 8;
        NSRect sf = NSMakeRect(NSMinX(mf) + leftInset  - fieldMargin,
                               NSMaxY(mf) - kSearchStripHeight,
                               NSWidth(mf) - leftInset - rightInset + 2 * fieldMargin,
                               kSearchStripHeight);
        [_searchPanel attachToMenuWindow:menuWindow];
        [_searchPanel presentAtFrame:sf];
    }
}

#pragma mark - Launcher

- (void)showLauncher {
    if (_currentMenu) {
        return;
    }
    // Toggle: a Dock-icon click while launcher is up first closes the menu
    // (NSMenu auto-dismisses on outside click), then fires reopen here.
    // Swallow that reopen if it lands inside the dismiss window.
    CFAbsoluteTime sinceClose = CFAbsoluteTimeGetCurrent() - _launcherClosedAt;
    if (_launcherClosedAt > 0 && sinceClose < 0.30) {
        return;
    }

    // Find our own Dock icon. With NSApplicationActivationPolicyRegular set,
    // DockMonitor's AX enumeration includes us. Match by pid.
    [_monitor refresh];
    pid_t myPID = getpid();
    DockItem *ownIcon = nil;
    for (DockItem *it in _monitor.items) {
        if (it.pid == myPID) { ownIcon = it; break; }
    }
    if (!ownIcon) {
        return;
    }

    DockOrientation orient = GetDockOrientation();

    // Launcher height = max preview height = half the anchor screen's
    // usable area (mirrors maxPreviewH in showMenuForItem). Compute the
    // anchor screen up front so we can size the view before it lays out.
    NSScreen *anchorScreen = ScreenContainingAXPoint(
        CGPointMake(ownIcon.frame.origin.x + ownIcon.frame.size.width / 2.0,
                    ownIcon.frame.origin.y + ownIcon.frame.size.height / 2.0));
    CGFloat launcherH = anchorScreen.visibleFrame.size.height * 0.5;

    // Simple snippets refresh model: re-read snippets.json on every launcher
    // open so file edits are visible immediately (no watcher complexity, no
    // app restart).
    [[MPSnippetStore sharedStore] reloadFromDisk];

    LauncherView *view = [[LauncherView alloc] initWithHeight:launcherH];
    NSMenu *menu = [[NSMenu alloc] init];
    menu.autoenablesItems = NO;
    NSMenuItem *menuItem = [[NSMenuItem alloc] init];
    menuItem.view = view;
    [menu addItem:menuItem];

    // Wire callbacks — both close the menu cleanly.
    __weak typeof(menu) weakMenu = menu;
    view.onActivate = ^(NSURL *appURL) {
        [weakMenu cancelTrackingWithoutAnimation];
        if (appURL) {
            NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
            cfg.activates = YES;
            [[NSWorkspace sharedWorkspace] openApplicationAtURL:appURL
                                                  configuration:cfg
                                              completionHandler:nil];
        }
    };
    view.onDismiss = ^{
        [weakMenu cancelTrackingWithoutAnimation];
    };
    __weak typeof(self) weakSelf = self;
    view.onRequestNewSnippet = ^{
        [weakSelf _presentSnippetComposer];
    };

    // Position — same primary-height-based conversion as showMenuForItem,
    // bottom orientation places the panel above the icon. anchorScreen
    // drives both visibleFrame-based perpendicular clamping (inside
    // MPComputeMenuAnchor) and the parallel clamp below.
    CGFloat primaryH = _cachedPrimaryH > 0 ? _cachedPrimaryH : PrimaryScreenHeight();
    NSSize vs = view.frame.size;
    MPMenuAnchor anchor = MPComputeMenuAnchor(ownIcon.frame, orient, vs, primaryH,
                                              anchorScreen);

    // Parallel-axis clamp — for Bottom/Top dock the launcher is wide enough
    // (720pt) to run off the side of the screen when its anchor icon sits
    // near an edge. Perpendicular clamping happens inside MPComputeMenuAnchor.
    NSRect sf = anchorScreen.frame;
    if (anchor.loc.x < sf.origin.x + 10) anchor.loc.x = sf.origin.x + 10;
    if (anchor.loc.x + vs.width > sf.origin.x + sf.size.width - 10) {
        anchor.loc.x = sf.origin.x + sf.size.width - vs.width - 10;
    }
    anchor.menuRect.origin.x = anchor.loc.x;

    _currentMenu = menu;
    _currentMenuItem = nil;  // no associated dock app
    _activeIconRect = anchor.iconCocoaRect;
    _activeMenuRect = anchor.menuRect;
    _launcherMode = YES;
    _launcherView = view;

    // Floating search panel — created here, positioned + shown from
    // menuWillOpen: once the NSPopupMenuWindow exists (so we can align to its
    // real frame). Wired to the view for query + keyboard forwarding.
    if (!_searchPanel) {
        _searchPanel = [[MPLauncherSearchPanel alloc] initWithDelegate:self];
    }
    if (!_snippetComposer) {
        _snippetComposer = [[MPSnippetComposerPanel alloc] initWithDelegate:self];
    }

    _pendingConfinementRect = MPBuildConfinementRect(anchor.menuRect, orient);
    menu.delegate = self;
    MPApplyNoPaddingHack(menu);

    [self installLauncherKeyTap];
    MPInstallMenuCornerSwizzle();
    gMPLauncherMenuActive = YES;
    [menu popUpMenuPositioningItem:nil atLocation:anchor.loc inView:nil];
    gMPLauncherMenuActive = NO;

    [self removeLauncherKeyTap];
    [_searchPanel dismiss];
    [_snippetComposer dismiss];

    menu.delegate = nil;
    _pendingConfinementRect = NSZeroRect;

    _launcherMode = NO;
    _launcherView = nil;
    _currentMenu = nil;
    _currentMenuItem = nil;
    _activeIconRect = NSZeroRect;
    _activeMenuRect = NSZeroRect;
    _launcherClosedAt = CFAbsoluteTimeGetCurrent();
}

#pragma mark - MPLauncherSearchPanelDelegate

- (void)searchPanel:(MPLauncherSearchPanel * __unused)panel
     queryDidChange:(NSString *)query {
    [_launcherView applySearchQuery:query];
}

- (BOOL)searchPanelMoveDown:(MPLauncherSearchPanel * __unused)panel {
    return [_launcherView moveSelectionDown];
}

- (BOOL)searchPanelMoveUp:(MPLauncherSearchPanel * __unused)panel {
    return [_launcherView moveSelectionUp];
}

- (void)searchPanelActivate:(MPLauncherSearchPanel * __unused)panel {
    [_launcherView activateSelection];
}

- (void)searchPanelDismiss:(MPLauncherSearchPanel * __unused)panel {
    [_currentMenu cancelTrackingWithoutAnimation];
}

#pragma mark - Snippet composer

// Locate the live NSPopupMenuWindow so the composer can attach as its child
// and center over it (same discovery the search panel relies on).
- (NSWindow *)_currentMenuWindow {
    for (NSWindow *w in [NSApp windows]) {
        if (!w.isVisible) continue;
        NSString *cls = NSStringFromClass([w class]);
        if ([cls containsString:@"PopupMenuWindow"] || [cls containsString:@"MenuWindow"]) {
            return w;
        }
    }
    return nil;
}

- (void)_presentSnippetComposer {
    if (!_launcherMode || !_snippetComposer || !_launcherView) return;
    NSWindow *menuWindow = [self _currentMenuWindow];
    if (!menuWindow) return;

    // Hide the search field's caret/focus while the composer is up so the two
    // text surfaces don't both look active.
    [_searchPanel resignFieldFocus];

    // Reserve an inline band at the top of the snippet list so existing
    // snippets slide down, then float the form over that freed band — it reads
    // as inline while staying a real window (works in the modal NSMenu loop).
    CGFloat h = _snippetComposer.preferredHeight;
    [_launcherView setSnippetComposerOpen:YES reservedHeight:h];
    NSRect frame = [_launcherView snippetComposerScreenFrameForHeight:h];
    if (NSIsEmptyRect(frame)) {
        [_launcherView setSnippetComposerOpen:NO reservedHeight:0];
        return;
    }

    [_snippetComposer attachToMenuWindow:menuWindow];
    [_snippetComposer presentAtScreenFrame:frame];
}

// Tear down the inline band + hide the form. Used by save / cancel.
- (void)_closeSnippetComposer {
    [_launcherView setSnippetComposerOpen:NO reservedHeight:0];
    [_snippetComposer dismiss];
}

- (void)snippetComposer:(MPSnippetComposerPanel * __unused)panel
       didSaveWithTitle:(NSString *)title
                   body:(NSString *)body
               category:(NSString *)category {
    [[MPSnippetStore sharedStore] addSnippetWithTitle:title body:body category:category];
    [self _closeSnippetComposer];
}

- (void)snippetComposerDidCancel:(MPSnippetComposerPanel * __unused)panel {
    [self _closeSnippetComposer];
}

@end
