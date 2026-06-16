// Preview.h — UI components + hover orchestration.
//   • RowView (single thumbnail row inside a menu)
//   • PreviewMenuView (custom NSView used as NSMenuItem.view)
//   • HoverController (CGEventTap-driven hover state machine + NSMenu lifecycle)
#pragma once

#import "Foundation.h"
#import "Dock.h"
#import "Windows.h"
#import "MPHoverRowView.h"

#pragma mark - RowView

@interface RowView : MPHoverRowView
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, strong) NSImage *thumbnail;
@property (nonatomic) BOOL dim;
@property (nonatomic, copy) void (^onClick)(void);
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onMinimize)(void);
@property (nonatomic, copy) void (^onMaximize)(void);
// Optional — when set, a separated "+" footer strip appears at the bottom
// of this row. Used for Chromium browser windows; the new tab opens in
// THIS specific window and the user is taken to it directly.
@property (nonatomic, copy) void (^onNewTab)(void);

// `targetAspect` is the display aspect ratio (width/height) of the screen
// where the preview is shown — drives thumbnail height constraint.
- (instancetype)initWithTargetAspect:(CGFloat)targetAspect;
@end

#pragma mark - PreviewMenuView

@interface PreviewMenuView : NSView
// `pid` is captured so the view can invoke window actions directly
// (close/minimize/maximize). `onClick` is forwarded for the raise behavior.
// `targetAspect` is the display aspect ratio of the anchor screen — used for
// thumbnail crop + RowView layout.
- (void)configureWithApp:(NSString *)appName
                     pid:(pid_t)pid
                 windows:(NSArray<WindowInfo *> *)windows
              horizontal:(BOOL)horizontal
            targetAspect:(CGFloat)targetAspect
               maxHeight:(CGFloat)maxHeight
                maxWidth:(CGFloat)maxWidth
                 onClick:(void (^)(CGWindowID windowID))onClick;

// Same as above but also carries the source DockItem. Required for apps that
// can render a preview without a running process (e.g. Activity Monitor →
// System Monitor dashboard), since the bundle identifier is only available
// from the Dock entry when pid <= 0.
- (void)configureWithDockItem:(DockItem *)dockItem
                      windows:(NSArray<WindowInfo *> *)windows
                   horizontal:(BOOL)horizontal
                 targetAspect:(CGFloat)targetAspect
                    maxHeight:(CGFloat)maxHeight
                     maxWidth:(CGFloat)maxWidth
                      onClick:(void (^)(CGWindowID windowID))onClick;
@end

#pragma mark - HoverController

@interface HoverController : NSObject
- (instancetype)initWithDockMonitor:(DockMonitor *)monitor;
- (void)start;   // installs CGEventTap + periodic dock refresh

// Open the launcher panel anchored to Plint's own Dock icon.
// Called from MPAppDelegate.applicationShouldHandleReopen: (Dock-icon click).
// No-op if no own icon found in the Dock or if a menu is already up.
- (void)showLauncher;
@end
