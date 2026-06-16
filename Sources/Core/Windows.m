#import "Windows.h"
#import "SpaceSwitch.h"
#import <dlfcn.h>

@implementation WindowInfo
@end

#pragma mark - AX ref cache
//
// kAXWindows only lists windows on the active Space. We cache refs from
// warm + AXObserver (create/destroy/focus) so close/minimize work after the
// user has visited a Space. Chromium cross-Space focus uses BrowserTabs.
//
// Key: @"pid:wid" → retained AXUIElementRef.

static NSMutableDictionary<NSString *, NSValue *> *_axCache;
static dispatch_queue_t _axCacheQueue;
static dispatch_once_t  _axCacheOnce;

static void EnsureAXCache(void) {
    dispatch_once(&_axCacheOnce, ^{
        _axCache = [NSMutableDictionary dictionary];
        _axCacheQueue = dispatch_queue_create("mp.axcache", DISPATCH_QUEUE_SERIAL);
    });
}

static NSString *AXCacheKey(pid_t pid, CGWindowID wid) {
    return [NSString stringWithFormat:@"%d:%u", pid, wid];
}

// Take ownership of a retain on `ref` and cache it. If a previous ref
// existed under the same key, release it. Pass NULL to evict.
static void CacheAXRef(pid_t pid, CGWindowID wid, AXUIElementRef ref) {
    EnsureAXCache();
    NSString *key = AXCacheKey(pid, wid);
    dispatch_sync(_axCacheQueue, ^{
        NSValue *old = _axCache[key];
        if (old) {
            AXUIElementRef oldRef = (AXUIElementRef)[old pointerValue];
            if (oldRef) CFRelease(oldRef);
            [_axCache removeObjectForKey:key];
        }
        if (ref) {
            CFRetain(ref);
            _axCache[key] = [NSValue valueWithPointer:ref];
        }
    });
}

// Returns a CFRetained copy of the cached ref (caller releases) or NULL.
static AXUIElementRef CopyCachedAXRef(pid_t pid, CGWindowID wid) {
    EnsureAXCache();
    NSString *key = AXCacheKey(pid, wid);
    __block AXUIElementRef result = NULL;
    dispatch_sync(_axCacheQueue, ^{
        NSValue *v = _axCache[key];
        if (!v) return;
        AXUIElementRef ref = (AXUIElementRef)[v pointerValue];
        if (!ref) return;
        // Sanity-check the ref is still alive — _AXUIElementGetWindow on a
        // stale ref returns kAXErrorInvalidUIElement. Cheap call (no IPC).
        CGWindowID gotWid = 0;
        AXError err = _AXUIElementGetWindow(ref, &gotWid);
        if (err == kAXErrorSuccess && gotWid == wid) {
            CFRetain(ref);
            result = ref;
        } else {
            // Stale — drop it. CacheAXRef(NULL) is safe under the same queue
            // but we're already inside it, so do the eviction inline.
            CFRelease(ref);
            [_axCache removeObjectForKey:key];
        }
    });
    return result;
}

#pragma mark - AX tree wake-up + observer
//
// Wake-up + observer pair. Once installed for a pid, the cache stays in
// sync with reality without any further work: new windows fire
// kAXWindowCreatedNotification, closed windows fire
// kAXUIElementDestroyedNotification, and we react.
//
// Tracked observers (one per pid). Kept alive for the lifetime of the app.
static NSMutableDictionary<NSNumber *, NSValue *> *_axObservers; // pid -> AXObserverRef

static void MPAXObserverCallback(AXObserverRef observer,
                                 AXUIElementRef element,
                                 CFStringRef notification,
                                 void *refcon);

// Install (once) an AXObserver for `pid` that listens for window
// lifecycle events. Caches a ref the moment each window is created and
// evicts on destruction. Idempotent.
static void EnsureAXObserverForPID(pid_t pid) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ _axObservers = [NSMutableDictionary dictionary]; });

    @synchronized (_axObservers) {
        if (_axObservers[@(pid)]) return;

        AXObserverRef observer = NULL;
        AXError err = AXObserverCreate(pid, MPAXObserverCallback, &observer);
        if (err != kAXErrorSuccess || !observer) {
            return;
        }

        AXUIElementRef appRef = AXUIElementCreateApplication(pid);
        if (!appRef) { CFRelease(observer); return; }

        // Stash the pid in the refcon so the C callback can route events
        // without needing a global app->pid map.
        void *refcon = (void *)(intptr_t)pid;
        // We subscribe to multiple lifecycle events. Each one is a legit
        // moment the system hands us a usable AXUIElementRef for a window,
        // even one that normally sits off-Space (Chromium's lazy AX hides
        // off-Space windows from kAXWindows enumeration, but it does
        // deliver them through focus / main / created events).
        AXObserverAddNotification(observer, appRef,
                                  kAXWindowCreatedNotification, refcon);
        AXObserverAddNotification(observer, appRef,
                                  kAXUIElementDestroyedNotification, refcon);
        AXObserverAddNotification(observer, appRef,
                                  kAXFocusedWindowChangedNotification, refcon);
        AXObserverAddNotification(observer, appRef,
                                  kAXMainWindowChangedNotification, refcon);
        CFRelease(appRef);

        CFRunLoopAddSource(CFRunLoopGetMain(),
                           AXObserverGetRunLoopSource(observer),
                           kCFRunLoopDefaultMode);

        _axObservers[@(pid)] = [NSValue valueWithPointer:observer];
    }
}

static void RemoveAXObserverForPID(pid_t pid) {
    if (!_axObservers) return;
    @synchronized (_axObservers) {
        NSValue *v = _axObservers[@(pid)];
        if (!v) return;
        AXObserverRef observer = (AXObserverRef)[v pointerValue];
        CFRunLoopRemoveSource(CFRunLoopGetMain(),
                              AXObserverGetRunLoopSource(observer),
                              kCFRunLoopDefaultMode);
        CFRelease(observer);
        [_axObservers removeObjectForKey:@(pid)];
    }
}

static void MPAXObserverCallback(AXObserverRef __unused observer,
                                 AXUIElementRef element,
                                 CFStringRef notification,
                                 void *refcon) {
    pid_t pid = (pid_t)(intptr_t)refcon;
    CGWindowID wid = 0;
    if (_AXUIElementGetWindow(element, &wid) != kAXErrorSuccess || wid == 0) {
        // Some destroyed-element callbacks fire on non-window elements
        // (the app itself, popovers, etc). Ignore.
        return;
    }
    if (CFStringCompare(notification, kAXUIElementDestroyedNotification, 0) == kCFCompareEqualTo) {
        CacheAXRef(pid, wid, NULL);
        return;
    }
    // For created / focused / main events the element is a live window ref
    // that we want to keep. CacheAXRef replaces any prior ref under the
    // same key and retains internally.
    CacheAXRef(pid, wid, element);
}

void WarmAXWindowCacheForPID(pid_t pid) {
    EnsureAXObserverForPID(pid);

    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) return;
    AXUIElementSetMessagingTimeout(appRef, 0.5f);

    CFArrayRef wins = NULL;
    AXError err = AXUIElementCopyAttributeValue(
        appRef, kAXWindowsAttribute, (CFTypeRef *)&wins);
    CFRelease(appRef);
    if (err != kAXErrorSuccess || !wins) return;

    NSUInteger cached = 0, skipped = 0;
    for (CFIndex i = 0; i < CFArrayGetCount(wins); i++) {
        AXUIElementRef w = (AXUIElementRef)CFArrayGetValueAtIndex(wins, i);
        CGWindowID wid = 0;
        if (_AXUIElementGetWindow(w, &wid) == kAXErrorSuccess && wid != 0) {
            CacheAXRef(pid, wid, w);
            cached++;
        } else {
            skipped++;
        }
    }
    CFRelease(wins);
    if (cached || skipped) {
    }
}

void InvalidateAXWindowCacheForPID(pid_t pid) {
    RemoveAXObserverForPID(pid);
    EnsureAXCache();
    NSString *prefix = [NSString stringWithFormat:@"%d:", pid];
    dispatch_sync(_axCacheQueue, ^{
        NSArray *keys = [_axCache.allKeys copy];
        NSUInteger removed = 0;
        for (NSString *k in keys) {
            if ([k hasPrefix:prefix]) {
                AXUIElementRef ref = (AXUIElementRef)[_axCache[k] pointerValue];
                if (ref) CFRelease(ref);
                [_axCache removeObjectForKey:k];
                removed++;
            }
        }
        if (removed) {
        }
    });
}

// Find AX window by CGWindowID. Caller must CFRelease result.
//
// Lookup order:
//   1. Cache — populated proactively by warm + AXObserver.
//   2. Regular `kAXWindowsAttribute` enum — fallback for the rare case
//      where the observer hasn't fired yet (race during the very first
//      preview of an app we've never warmed).
static AXUIElementRef CopyAXWindowByID(pid_t pid, CGWindowID windowID) {
    AXUIElementRef cached = CopyCachedAXRef(pid, windowID);
    if (cached) {
        return cached;
    }

    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) return NULL;
    AXUIElementSetMessagingTimeout(appRef, 0.5f);
    CFArrayRef windows = NULL;
    AXError err = AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, (CFTypeRef *)&windows);
    AXUIElementRef target = NULL;
    if (err == kAXErrorSuccess && windows) {
        for (CFIndex i = 0; i < CFArrayGetCount(windows); i++) {
            AXUIElementRef w = (AXUIElementRef)CFArrayGetValueAtIndex(windows, i);
            CGWindowID wid = 0;
            if (_AXUIElementGetWindow(w, &wid) == kAXErrorSuccess && wid == windowID) {
                target = (AXUIElementRef)CFRetain(w);
                break;
            }
        }
        CFRelease(windows);
    }
    CFRelease(appRef);

    if (target) {
        CacheAXRef(pid, windowID, target);
    } else {
    }
    return target;
}

#pragma mark - AX cross-reference

// Collect CGWindowIDs → minimized state from AX. Empty when lazy AX.
static NSDictionary<NSNumber *, NSNumber *> *AXWindowMetaForPID(pid_t pid) {
    AXUIElementRef appRef = AXUIElementCreateApplication(pid);
    if (!appRef) return @{};
    AXUIElementSetMessagingTimeout(appRef, 0.5f);

    NSMutableDictionary<NSNumber *, NSNumber *> *out = [NSMutableDictionary dictionary];
    CFArrayRef windows = NULL;
    if (AXUIElementCopyAttributeValue(appRef, kAXWindowsAttribute, (CFTypeRef *)&windows) == kAXErrorSuccess && windows) {
        for (CFIndex i = 0; i < CFArrayGetCount(windows); i++) {
            AXUIElementRef win = (AXUIElementRef)CFArrayGetValueAtIndex(windows, i);
            CGWindowID wid = 0;
            if (_AXUIElementGetWindow(win, &wid) == kAXErrorSuccess && wid != 0) {
                BOOL minimized = NO;
                AXCopyBool(win, kAXMinimizedAttribute, &minimized);
                out[@(wid)] = @(minimized);
            }
        }
        CFRelease(windows);
    }
    CFRelease(appRef);
    return out;
}

#pragma mark - Window enumeration

// Short-lived cache: WindowsForPID is called from the hover hot-path and
// from browser tab resolution. A 300ms TTL avoids redundant CGWindowList +
// AX round-trips for the same pid within a single show cycle.
static pid_t         _wCachePid;
static NSArray      *_wCacheResult;
static CFAbsoluteTime _wCacheTime;
static const CFAbsoluteTime kWindowCacheTTL = 0.3;

NSArray<WindowInfo *> *WindowsForPID(pid_t pid) {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (pid == _wCachePid && _wCacheResult && (now - _wCacheTime) < kWindowCacheTTL) {
        return _wCacheResult;
    }
    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionAll | kCGWindowListExcludeDesktopElements,
        kCGNullWindowID);
    if (!list) return @[];

    NSDictionary<NSNumber *, NSNumber *> *axMeta = AXWindowMetaForPID(pid);

    NSMutableArray<WindowInfo *> *result = [NSMutableArray array];
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        NSDictionary *w = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
        NSNumber *ownerPID = w[(__bridge NSString *)kCGWindowOwnerPID];
        if (ownerPID.intValue != pid) continue;
        NSNumber *layer = w[(__bridge NSString *)kCGWindowLayer];
        if (layer && layer.intValue != 0) continue;

        NSDictionary *boundsDict = w[(__bridge NSString *)kCGWindowBounds];
        CGRect rect = CGRectZero;
        if (boundsDict) CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)boundsDict, &rect);
        if (rect.size.width < 80 || rect.size.height < 50) continue;

        NSNumber *alpha = w[(__bridge NSString *)kCGWindowAlpha];
        if (alpha && alpha.floatValue < 0.1) continue;

        CGWindowID wid = [w[(__bridge NSString *)kCGWindowNumber] unsignedIntValue];
        NSString *title = w[(__bridge NSString *)kCGWindowName] ?: @"";
        NSString *trimmed = [title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *ownerName = w[(__bridge NSString *)kCGWindowOwnerName] ?: @"";

        NSNumber *axMinimized = axMeta[@(wid)];
        BOOL hasAXMatch    = (axMinimized != nil);
        BOOL hasRealTitle  = trimmed.length > 0;

        if (!hasAXMatch && !hasRealTitle) continue;

        // Phantom filter: Electron/Teams "background window" — title equals app
        // owner name AND default-sized (800x600) AND positioned at origin.
        BOOL isPhantom = (ownerName.length > 0 &&
                          [trimmed isEqualToString:ownerName] &&
                          rect.origin.x == 0 && rect.origin.y == 0 &&
                          rect.size.width == 800 && rect.size.height == 600);
        if (isPhantom && !hasAXMatch) continue;

        WindowInfo *info = [[WindowInfo alloc] init];
        info.title    = trimmed;
        info.windowID = wid;
        info.onScreen = [w[(__bridge NSString *)kCGWindowIsOnscreen] boolValue];
        info.frame    = rect;
        info.minimized = axMinimized.boolValue;
        [result addObject:info];
    }
    CFRelease(list);
    _wCachePid = pid;
    _wCacheResult = result;
    _wCacheTime = now;
    return result;
}

#pragma mark - Thumbnail capture

// Crop a captured CGImage to the target aspect and wrap it in an NSImage at
// the standard thumbnail point-size. Shared by both capture backends so they
// produce identical-looking thumbnails. Image space is top-left:
//   • Tall narrow window  (img aspect < target) → keep top, drop bottom
//   • Wide low window     (img aspect > target) → keep left, drop right
static NSImage *MPThumbnailFromCGImage(CGImageRef cgImage, CGFloat targetAspect) {
    if (!cgImage) return nil;
    size_t pxW = CGImageGetWidth(cgImage);
    size_t pxH = CGImageGetHeight(cgImage);

    if (targetAspect <= 0.01) targetAspect = 16.0 / 9.0; // sanity fallback
    CGFloat imageAspect = (pxH > 0) ? (CGFloat)pxW / (CGFloat)pxH : targetAspect;

    CGImageRef cropped = NULL;
    if (fabs(imageAspect - targetAspect) > 0.01 && pxW > 0 && pxH > 0) {
        CGRect cropRect;
        if (imageAspect > targetAspect) {
            CGFloat newW = (CGFloat)pxH * targetAspect;
            cropRect = CGRectMake(0, 0, newW, (CGFloat)pxH);
        } else {
            CGFloat newH = (CGFloat)pxW / targetAspect;
            cropRect = CGRectMake(0, 0, (CGFloat)pxW, newH);
        }
        cropped = CGImageCreateWithImageInRect(cgImage, cropRect);
    }
    CGImageRef finalImage = cropped ? cropped : cgImage;

    const CGFloat kThumbWidthPt = 320.0;
    NSSize logicalSize = NSMakeSize(kThumbWidthPt, kThumbWidthPt / targetAspect);

    NSImage *img = [[NSImage alloc] initWithCGImage:finalImage size:logicalSize];
    if (cropped) CGImageRelease(cropped);
    return img;
}

// Primary capture: SkyLight's hardware-accelerated CGSHWCaptureWindowList.
// Works cross-Space with Accessibility alone and does NOT require Screen
// Recording. Returns nil when SkyLight is unavailable or yields nothing.
static NSImage *MPCaptureViaSkyLight(CGWindowID wid, CGFloat targetAspect) {
    LoadSkyLight();
    if (!gCGSHWCaptureWindowList || !gCGSMainConnectionID) {
        return nil;
    }

    uint32_t windowList[1] = { (uint32_t)wid };
    CFArrayRef images = gCGSHWCaptureWindowList(
        gCGSMainConnectionID(),
        windowList, 1,
        kCGSWindowCaptureIgnoreGlobalClipShape | kCGSWindowCaptureNominalResolution);

    if (!images) return nil;
    if (CFArrayGetCount(images) == 0) {
        CFRelease(images);
        return nil;
    }
    CGImageRef cgImage = (CGImageRef)CFArrayGetValueAtIndex(images, 0);
    NSImage *img = MPThumbnailFromCGImage(cgImage, targetAspect);
    CFRelease(images);
    return img;
}

// Fallback capture: the public CGWindowListCreateImage. This path REQUIRES
// Screen Recording (TCC) — used when SkyLight returns nothing (e.g. private
// API drift on a future macOS, or a window SkyLight refuses to snapshot).
//
// CGWindowListCreateImage is marked obsoleted in the macOS 15 SDK (Apple
// steers new code to ScreenCaptureKit), but the symbol is still present and
// functional in CoreGraphics. We resolve it via dlsym to keep this simple
// synchronous fallback without tripping the compile-time availability guard.
typedef CGImageRef (*MPCGWindowListCreateImageFn)(CGRect, CGWindowListOption,
                                                  CGWindowID, CGWindowImageOption);

static NSImage *MPCaptureViaScreenRecording(CGWindowID wid, CGFloat targetAspect) {
    static MPCGWindowListCreateImageFn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (MPCGWindowListCreateImageFn)
            dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    });
    if (!fn) return nil;

    CGImageRef cgImage = fn(
        CGRectNull,
        kCGWindowListOptionIncludingWindow,
        wid,
        kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
    if (!cgImage) return nil;
    // A 1x1 (or degenerate) image means the capture was blocked/empty.
    if (CGImageGetWidth(cgImage) <= 1 || CGImageGetHeight(cgImage) <= 1) {
        CGImageRelease(cgImage);
        return nil;
    }
    NSImage *img = MPThumbnailFromCGImage(cgImage, targetAspect);
    CGImageRelease(cgImage);
    return img;
}

NSImage *CaptureWindowThumbnail(CGWindowID wid, CGFloat targetAspect) {
    NSImage *img = MPCaptureViaSkyLight(wid, targetAspect);
    if (img) return img;
    // SkyLight produced nothing — fall back to the Screen Recording path.
    return MPCaptureViaScreenRecording(wid, targetAspect);
}

#pragma mark - Window activation

// Send raw 248-byte SkyLight event record that makes the window key.
// Magic offsets from Hammerspoon issue #370. Used by DockDoor, AltTab.
static void MakeKeyWindow(ProcessSerialNumber *psn, CGWindowID windowID) {
    if (!gSLPSPostEventRecordTo) return;
    uint8_t bytes[0xF8] = {0};
    bytes[0x04] = 0xF8;
    bytes[0x3A] = 0x10;
    uint32_t wid = (uint32_t)windowID;
    memcpy(&bytes[0x3C], &wid, sizeof(wid));
    memset(&bytes[0x20], 0xFF, 0x10);
    bytes[0x08] = 0x01;
    gSLPSPostEventRecordTo(psn, bytes);
    bytes[0x08] = 0x02;
    gSLPSPostEventRecordTo(psn, bytes);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// Detects whether the target window lives on a Space different from the
// currently-active one. Returns the target Space ID (or 0 if same / unknown).
//
// IMPORTANT: We do NOT attempt CGSManagedDisplaySetCurrentSpace from here.
// That call _does_ flip the windowserver to the target Space and present
// the window, but on macOS 14 through 26 it leaves Mission Control's
// internal state desynced — gesture and keyboard Space switching, plus
// MC-overview navigation, stop working until logout. The Apple Dock's own
// right-click "window menu" uses a private MC-aware API path we cannot
// reach from userland without a Dock scripting-addition injection (yabai's
// approach, requires partial SIP disable).
//
// Best we can do without breaking MC: SLPS + MakeKey + AX. Chromium
uint64_t SpaceForWindow(CGWindowID windowID) {
    LoadSkyLight();
    if (!gCGSMainConnectionID || !gCGSCopySpacesForWindows) return 0;
    CGSConnectionID cid = gCGSMainConnectionID();
    NSArray *wids  = @[ @(windowID) ];
    CFArrayRef arr = gCGSCopySpacesForWindows(cid, 7, (__bridge CFArrayRef)wids);
    if (!arr) return 0;
    NSArray *spaces = (__bridge_transfer NSArray *)arr;
    if (spaces.count == 0) return 0;
    return [spaces.firstObject unsignedLongLongValue];
}

uint64_t CurrentActiveSpace(void) {
    LoadSkyLight();
    if (!gCGSMainConnectionID || !gCGSGetActiveSpace) return 0;
    return gCGSGetActiveSpace(gCGSMainConnectionID());
}

static void ActivateViaAppleScript(NSString *bundleID) {
    if (!bundleID.length) return;
    NSString *script = [NSString stringWithFormat:
        @"tell application id \"%@\" to activate\ndelay 0.3", bundleID];
    NSAppleScript *as = [[NSAppleScript alloc] initWithSource:script];
    [as executeAndReturnError:nil];
}

void RaiseWindow(pid_t pid, CGWindowID windowID) {
    LoadSkyLight();

    uint64_t winSpace = SpaceForWindow(windowID);
    uint64_t active   = CurrentActiveSpace();
    BOOL crossSpace   = (winSpace && active && winSpace != active);

    [NSApp deactivate];

    if (crossSpace) {
        NSRunningApplication *ra =
            [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        NSString *bundleID = ra.bundleIdentifier;
        ActivateViaAppleScript(bundleID);
    }

    ProcessSerialNumber psn = {0, 0};
    OSStatus psnErr = GetProcessForPID(pid, &psn);
    BOOL gotPSN = (psnErr == noErr);

    if (gSLPSSetFrontProcess && gotPSN) {
        gSLPSSetFrontProcess(&psn, (uint32_t)windowID, kSLPSUserGeneratedMode);
        MakeKeyWindow(&psn, windowID);
    }

    AXUIElementRef axWin = CopyAXWindowByID(pid, windowID);
    if (axWin) {
        BOOL minimized = NO;
        AXCopyBool(axWin, kAXMinimizedAttribute, &minimized);
        if (minimized) {
            AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute, kCFBooleanFalse);
        }
        AXUIElementPerformAction(axWin, kAXRaiseAction);
        AXUIElementSetAttributeValue(axWin, kAXMainWindowAttribute, kCFBooleanTrue);
        CFRelease(axWin);
    }

    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    [app activateWithOptions:NSApplicationActivateAllWindows];
}
#pragma clang diagnostic pop

#pragma mark - Close / Minimize / Maximize

void CloseWindow(pid_t pid, CGWindowID windowID) {
    AXUIElementRef w = CopyAXWindowByID(pid, windowID);
    if (!w) {
        return;
    }
    AXUIElementRef closeBtn = NULL;
    AXError gErr = AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute, (CFTypeRef *)&closeBtn);
    if (gErr == kAXErrorSuccess && closeBtn) {
        AXUIElementPerformAction(closeBtn, kAXPressAction);
        CFRelease(closeBtn);
    }
    CFRelease(w);
}

void MinimizeWindow(pid_t pid, CGWindowID windowID) {
    AXUIElementRef w = CopyAXWindowByID(pid, windowID);
    if (!w) {
        return;
    }
    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanTrue);
    CFRelease(w);
}

void QuitApp(pid_t pid) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!app) {
        return;
    }
    [app terminate];
}

void MaximizeWindow(pid_t pid, CGWindowID windowID) {
    AXUIElementRef w = CopyAXWindowByID(pid, windowID);
    if (!w) {
        return;
    }

    // Current window position to find which screen it lives on.
    CGPoint axPos = CGPointZero;
    CGSize axSize = CGSizeZero;
    AXCopyPoint(w, &axPos);
    AXCopySize(w, &axSize);

    NSScreen *primary = NSScreen.screens.firstObject;
    CGFloat primaryH = primary.frame.size.height;
    NSPoint cocoaCenter = NSMakePoint(axPos.x + axSize.width / 2.0,
                                      primaryH - axPos.y - axSize.height / 2.0);

    NSScreen *targetScreen = primary;
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(cocoaCenter, s.frame)) { targetScreen = s; break; }
    }

    // visibleFrame excludes menu bar (top) and Dock — exactly what we want.
    NSRect vf = targetScreen.visibleFrame;
    CGPoint newAXPos = CGPointMake(vf.origin.x, primaryH - vf.origin.y - vf.size.height);
    CGSize newAXSize = vf.size;

    AXValueRef posVal  = AXValueCreate(kAXValueCGPointType, &newAXPos);
    AXValueRef sizeVal = AXValueCreate(kAXValueCGSizeType,  &newAXSize);
    // Set size first then position — some apps clamp position based on size.
    AXUIElementSetAttributeValue(w, kAXSizeAttribute, sizeVal);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, posVal);
    CFRelease(posVal);
    CFRelease(sizeVal);
    CFRelease(w);
}
