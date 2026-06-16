#import "Dock.h"

#pragma mark - Orientation / PID

DockOrientation GetDockOrientation(void) {
    int32_t orient = 0, pinning = 0;
    CoreDockGetOrientationAndPinning(&orient, &pinning);
    return (DockOrientation)orient;
}

pid_t FindDockPID(void) {
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        if ([app.bundleIdentifier isEqualToString:@"com.apple.dock"]) {
            return app.processIdentifier;
        }
    }
    return -1;
}

#pragma mark - DockItem

@implementation DockItem
- (NSString *)description {
    return [NSString stringWithFormat:@"<DockItem %@ %@ pid=%d %@>",
            self.title, self.subrole, self.pid, NSStringFromRect(self.frame)];
}
@end

#pragma mark - DockMonitor

@implementation DockMonitor {
    AXUIElementRef _dockApp;
}

- (instancetype)initWithDockPID:(pid_t)pid {
    if ((self = [super init])) {
        _dockPID = pid;
        _dockApp = AXUIElementCreateApplication(pid);
        _items = @[];
        [self refresh];
    }
    return self;
}

- (void)dealloc {
    if (_dockApp) CFRelease(_dockApp);
}

- (void)refresh {
    if (!_dockApp) return;
    AXUIElementRef dockList = CopyFirstChildWithRole(_dockApp, kAXListRole);
    if (!dockList) { _items = @[]; return; }

    CFArrayRef rawItems = NULL;
    if (AXUIElementCopyAttributeValue(dockList, kAXChildrenAttribute, (CFTypeRef *)&rawItems) != kAXErrorSuccess || !rawItems) {
        CFRelease(dockList);
        _items = @[];
        return;
    }

    // Build a bundleID → PID map once per refresh.
    NSMutableDictionary<NSString *, NSNumber *> *bidToPID = [NSMutableDictionary dictionary];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bid = app.bundleIdentifier;
        if (bid && !bidToPID[bid]) bidToPID[bid] = @(app.processIdentifier);
    }

    NSMutableArray<DockItem *> *out = [NSMutableArray array];
    for (CFIndex i = 0; i < CFArrayGetCount(rawItems); i++) {
        AXUIElementRef raw = (AXUIElementRef)CFArrayGetValueAtIndex(rawItems, i);
        DockItem *item = [[DockItem alloc] init];
        item.title = AXCopyString(raw, kAXTitleAttribute) ?: @"";
        item.subrole = AXCopyString(raw, kAXSubroleAttribute) ?: @"";
        CGPoint pos = CGPointZero;
        CGSize size = CGSizeZero;
        AXCopyPoint(raw, &pos);
        AXCopySize(raw, &size);
        item.frame = CGRectMake(pos.x, pos.y, size.width, size.height);

        BOOL isRunning = NO;
        AXCopyBool(raw, CFSTR("AXIsApplicationRunning"), &isRunning);
        item.running = isRunning;

        NSURL *url = AXCopyURL(raw, kAXURLAttribute);
        item.bundleURL = url;
        item.pid = -1;
        if (url) {
            NSBundle *bundle = [NSBundle bundleWithURL:url];
            NSString *bid = bundle.bundleIdentifier;
            if (bid) {
                NSNumber *pidNum = bidToPID[bid];
                if (pidNum) item.pid = (pid_t)pidNum.intValue;
            }
        }
        [out addObject:item];
    }
    CFRelease(rawItems);
    CFRelease(dockList);
    _items = [out copy];
}

- (DockItem *)itemAtAXPoint:(CGPoint)point {
    for (DockItem *item in _items) {
        if (CGRectContainsPoint(item.frame, point)) return item;
    }
    return nil;
}

- (CGRect)itemsBoundingAXFrame {
    CGRect r = CGRectNull;
    for (DockItem *item in _items) {
        if (item.frame.size.width <= 0 || item.frame.size.height <= 0) continue;
        r = CGRectIsNull(r) ? item.frame : CGRectUnion(r, item.frame);
    }
    return r;
}

@end

#pragma mark - Settled detection

BOOL IsDockSettled(DockItem *item, DockOrientation orient) {
    if (!item) return YES;
    // Figure out which screen the icon belongs to via its AX center.
    CGFloat cx = item.frame.origin.x + item.frame.size.width / 2.0;
    CGFloat cy = item.frame.origin.y + item.frame.size.height / 2.0;
    NSScreen *screen = ScreenContainingAXPoint(CGPointMake(cx, cy));
    if (!screen) return YES;

    // Screen frame expressed in AX coords (top-left origin global).
    CGFloat primaryH       = PrimaryScreenHeight();
    CGFloat screenAXTop    = primaryH - (screen.frame.origin.y + screen.frame.size.height);
    CGFloat screenAXBottom = primaryH - screen.frame.origin.y;
    CGFloat screenAXLeft   = screen.frame.origin.x;
    CGFloat screenAXRight  = screen.frame.origin.x + screen.frame.size.width;

    // Tight tolerance — settle is a hard precondition for showing the
    // preview. The settle check alone isn't sufficient (icons can pass
    // through a tolerant threshold mid-animation); HoverController pairs
    // this with a stability gate that requires two consecutive frame
    // reads to match before showing.
    const CGFloat tol = 1.0;
    switch (orient) {
        case DockOrientationBottom: {
            CGFloat iconBottomAX = item.frame.origin.y + item.frame.size.height;
            return iconBottomAX <= screenAXBottom + tol;
        }
        case DockOrientationTop:
            return item.frame.origin.y >= screenAXTop - tol &&
                   item.frame.origin.y <  screenAXTop + 30;
        case DockOrientationLeft:
            return item.frame.origin.x >= screenAXLeft - tol &&
                   item.frame.origin.x <  screenAXLeft + 30;
        case DockOrientationRight: {
            CGFloat iconRightAX = item.frame.origin.x + item.frame.size.width;
            return iconRightAX <= screenAXRight + tol;
        }
        default:
            return YES;
    }
}
