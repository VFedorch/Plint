// Dock.h — everything about the Dock as a system entity:
//   • DockOrientation enum + getter
//   • DockItem (single icon)
//   • DockMonitor (enumerates + caches items)
//   • IsDockSettled (animation detection)
//   • FindDockPID
#pragma once

#import "Foundation.h"

typedef NS_ENUM(NSInteger, DockOrientation) {
    DockOrientationUnknown = 0,
    DockOrientationTop     = 1,
    DockOrientationBottom  = 2,
    DockOrientationLeft    = 3,
    DockOrientationRight   = 4,
};

DockOrientation GetDockOrientation(void);
pid_t           FindDockPID(void);

#pragma mark - DockItem

@interface DockItem : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *subrole;
@property (nonatomic) CGRect frame;            // AX coords (top-left origin)
@property (nonatomic, copy) NSURL *bundleURL;  // file URL of the .app, or nil
@property (nonatomic) pid_t pid;               // -1 if not running
@property (nonatomic) BOOL running;            // kAXIsApplicationRunning
@end

#pragma mark - DockMonitor

@interface DockMonitor : NSObject
@property (nonatomic, readonly) pid_t dockPID;
@property (nonatomic, readonly, copy) NSArray<DockItem *> *items;

- (instancetype)initWithDockPID:(pid_t)pid;
- (void)refresh;
- (DockItem *)itemAtAXPoint:(CGPoint)point;

// Bounding rect (AX coords, top-left origin) of all currently-cached dock
// items. Returns CGRectNull when the cache is empty. Used by the hover
// hot-zone pre-filter to keep AX work scoped to the actual dock area
// instead of a wide screen-edge strip.
- (CGRect)itemsBoundingAXFrame;
@end

#pragma mark - Animation detection

// True when the dock item is at its fully-revealed resting position on its
// own screen. Used to defer menu show during autohide reveal animation.
// The screen is derived from the icon's AX position — multi-monitor safe.
BOOL IsDockSettled(DockItem *item, DockOrientation orient);
