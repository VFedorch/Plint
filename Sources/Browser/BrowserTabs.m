#import "BrowserTabs.h"
#import "Foundation.h"
#import "SpaceSwitch.h"
#import <ScriptingBridge/ScriptingBridge.h>

@implementation BrowserTab
@end

@implementation BrowserWindow
@end

#pragma mark - Matching helpers

static BOOL BoundsMatchCGRect(id boundsRaw, CGRect cgFrame, CGFloat tol) {
    if ([boundsRaw isKindOfClass:NSValue.class]) {
        NSRect r = [(NSValue *)boundsRaw rectValue];
        return (fabs(r.origin.x    - cgFrame.origin.x)     < tol &&
                fabs(r.origin.y    - cgFrame.origin.y)     < tol &&
                fabs(r.size.width  - cgFrame.size.width)   < tol &&
                fabs(r.size.height - cgFrame.size.height)  < tol);
    }
    if ([boundsRaw isKindOfClass:NSArray.class]) {
        NSArray *arr = (NSArray *)boundsRaw;
        if (arr.count != 4) return NO;
        CGFloat x1 = [arr[0] doubleValue], y1 = [arr[1] doubleValue];
        CGFloat x2 = [arr[2] doubleValue], y2 = [arr[3] doubleValue];
        return (fabs(x1 - cgFrame.origin.x) < tol &&
                fabs(y1 - cgFrame.origin.y) < tol &&
                fabs(x2 - x1 - cgFrame.size.width) < tol &&
                fabs(y2 - y1 - cgFrame.size.height) < tol);
    }
    return NO;
}

static BOOL TitlesMatch(NSString *a, NSString *b) {
    if (a.length == 0 || b.length == 0) return NO;
    if ([a isEqualToString:b]) return YES;
    NSString *aTrim = [[a componentsSeparatedByString:@"…"] firstObject];
    NSString *bTrim = [[b componentsSeparatedByString:@"…"] firstObject];
    if (aTrim.length < 8 || bTrim.length < 8) return NO;
    NSString *shorter = (aTrim.length <= bTrim.length) ? aTrim : bTrim;
    NSString *longer  = (aTrim.length <= bTrim.length) ? bTrim : aTrim;
    return [longer hasPrefix:shorter];
}

static NSString *ActiveTabTitleFromSBWindow(id asWin) {
    @try {
        id activeIdxObj = [asWin valueForKey:@"activeTabIndex"];
        if (![activeIdxObj respondsToSelector:@selector(integerValue)]) return nil;
        NSInteger idx = [activeIdxObj integerValue];
        if (idx < 1) return nil;
        NSArray *tabs = [asWin valueForKey:@"tabs"];
        if (![tabs isKindOfClass:NSArray.class] || idx > (NSInteger)tabs.count) return nil;
        NSString *t = [tabs[idx - 1] valueForKey:@"title"];
        return t.length ? t : nil;
    } @catch (NSException *e) { (void)e; }
    return nil;
}

static CGRect FrameForWindowID(CGWindowID wid) {
    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionIncludingWindow, wid);
    CGRect frame = CGRectZero;
    if (list && CFArrayGetCount(list) > 0) {
        NSDictionary *w = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, 0);
        NSDictionary *boundsDict = w[(__bridge NSString *)kCGWindowBounds];
        if (boundsDict)
            CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)boundsDict, &frame);
    }
    if (list) CFRelease(list);
    return frame;
}

static NSString *TitleForWindowID(CGWindowID wid) {
    CFArrayRef list = CGWindowListCopyWindowInfo(
        kCGWindowListOptionIncludingWindow, wid);
    NSString *title = nil;
    if (list && CFArrayGetCount(list) > 0) {
        NSDictionary *w = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, 0);
        title = w[(__bridge NSString *)kCGWindowName];
    }
    if (list) CFRelease(list);
    return title;
}

static id FindSBWindowForCGWindow(SBApplication *app, CGWindowID wid) {
    NSArray *windows = [app valueForKey:@"windows"];
    if (![windows isKindOfClass:NSArray.class]) return nil;
    CGRect frame = FrameForWindowID(wid);
    NSString *cgTitle = TitleForWindowID(wid);

    id boundsHit = nil;
    int boundsHits = 0;
    for (id win in windows) {
        if (BoundsMatchCGRect([win valueForKey:@"bounds"], frame, 5.0)) {
            boundsHit = win;
            boundsHits++;
        }
    }
    if (boundsHits == 1) return boundsHit;

    for (id win in windows) {
        if (TitlesMatch(ActiveTabTitleFromSBWindow(win), cgTitle)) return win;
    }
    return boundsHit;
}

#pragma mark - Chromium focus (cross-Space)

// System Events `tell process` name — must match the running app.
static NSString *ChromiumProcessName(NSString *bundle) {
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if ([app.bundleIdentifier isEqualToString:bundle] && app.localizedName.length)
            return app.localizedName;
    }
    static NSDictionary<NSString *, NSString *> *fallback;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fallback = @{
            @"com.google.Chrome": @"Google Chrome",
            @"com.google.Chrome.canary": @"Google Chrome",
            @"com.google.Chrome.beta": @"Google Chrome",
            @"com.microsoft.edgemac": @"Microsoft Edge",
            @"com.microsoft.edgemac.Beta": @"Microsoft Edge",
            @"com.brave.Browser": @"Brave Browser",
            @"company.thebrowser.Browser": @"Arc",
            @"com.vivaldi.Vivaldi": @"Vivaldi",
            @"org.chromium.Chromium": @"Chromium",
            @"app.zen-browser.zen": @"Zen",
        };
    });
    return fallback[bundle];
}

// 1-based index of window id in SB `windows[]`, plus total count.
static BOOL SBWindowListIndex(SBApplication *app, NSInteger sbWindowID,
                              NSInteger *outPos, NSInteger *outCount) {
    *outPos = 0;
    *outCount = 0;
    @try {
        NSArray *winArr = [app valueForKey:@"windows"];
        if (![winArr isKindOfClass:NSArray.class]) return NO;
        *outCount = (NSInteger)winArr.count;
        for (NSUInteger i = 0; i < winArr.count; i++) {
            id idObj = [winArr[i] valueForKey:@"id"];
            if ([idObj respondsToSelector:@selector(integerValue)] &&
                [idObj integerValue] == sbWindowID) {
                *outPos = (NSInteger)(i + 1);
                return YES;
            }
        }
    } @catch (NSException *e) { (void)e; }
    return NO;
}

static void YieldForegroundForActivation(void) {
    if (NSThread.isMainThread) {
        [NSApp deactivate];
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{ [NSApp deactivate]; });
    }
}

static id SBWindowWithID(SBApplication *app, NSInteger sbWindowID) {
    @try {
        NSArray *winArr = [app valueForKey:@"windows"];
        if (![winArr isKindOfClass:NSArray.class]) return nil;
        for (id w in winArr) {
            id idObj = [w valueForKey:@"id"];
            if ([idObj respondsToSelector:@selector(integerValue)] &&
                [idObj integerValue] == sbWindowID)
                return w;
        }
    } @catch (NSException *e) { (void)e; }
    return nil;
}

// After cross-Space menu click we are on the right Space; bring the SB window
// forward without a second swipe (activate before menu pulled the wrong window).
static void PostChromiumWindowFocus(NSString *bundle, NSInteger sbWindowID) {
    NSString *script = [NSString stringWithFormat:
        @"tell application id \"%@\"\n"
        @"  try\n"
        @"    set index of window id %ld to 1\n"
        @"  end try\n"
        @"  activate\n"
        @"end tell",
        bundle, (long)sbWindowID];
    NSAppleScript *as = [[NSAppleScript alloc] initWithSource:script];
    NSDictionary *errInfo = nil;
    [as executeAndReturnError:&errInfo];
}

static CFAbsoluteTime gSuppressSpaceWarmUntil = 0;

// Window menu: last `windowsCount` items mirror SB `windows[]` order.
// Returns diagnostic string via `outMenuTail` (§-separated names).
// When menuOnly is YES (after ISS swipe), skip tell-app activate/set index —
// those pull Chrome's global front window on another Space.
static BOOL ClickChromiumWindowMenu(NSString *bundle, NSString *processName,
                                    NSInteger sbWindowID,
                                    NSInteger windowPos, NSInteger windowsCount,
                                    NSString *targetTitle,
                                    BOOL menuOnly,
                                    NSString **outMenuTail, NSString **outClickedName) {
    if (outMenuTail) *outMenuTail = nil;
    if (outClickedName) *outClickedName = nil;

    NSString *escapedProcess = [processName stringByReplacingOccurrencesOfString:@"\""
                                                                      withString:@"\\\""];
    NSString *escapedTitle = @"";
    if (targetTitle.length) {
        NSUInteger titleLen = targetTitle.length;
        if (titleLen > 80) titleLen = 80;
        escapedTitle = [[targetTitle substringToIndex:titleLen]
            stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
        escapedTitle = [escapedTitle stringByReplacingOccurrencesOfString:@"\""
                                                               withString:@"\\\""];
    }

    NSString *preface = menuOnly ? @"" : [NSString stringWithFormat:
        @"tell application id \"%@\"\n"
        @"  try\n"
        @"    set index of window id %ld to 1\n"
        @"  end try\n"
        @"  activate\n"
        @"end tell\n",
        bundle, (long)sbWindowID];

    NSString *script = [NSString stringWithFormat:
        @"%@"
        @"tell application \"System Events\" to tell process \"%@\"\n"
        @"  set winMenu to menu \"Window\" of menu bar 1\n"
        @"  set itemCount to count of menu items of winMenu\n"
        @"  set tailStart to itemCount - %ld + 1\n"
        @"  set targetIdx to 0\n"
        @"  set titleNeedle to \"%@\"\n"
        @"  if (length of titleNeedle) > 0 then\n"
        @"    repeat with i from tailStart to itemCount\n"
        @"      set mn to name of menu item i of winMenu\n"
        @"      if mn contains titleNeedle or titleNeedle contains mn then\n"
        @"        set targetIdx to i\n"
        @"        exit repeat\n"
        @"      end if\n"
        @"    end repeat\n"
        @"  end if\n"
        @"  if targetIdx is 0 then set targetIdx to itemCount - %ld + %ld\n"
        @"  if targetIdx < 1 or targetIdx > itemCount then\n"
        @"    return \"OOB:\" & targetIdx & \"/\" & itemCount\n"
        @"  end if\n"
        @"  set tailList to {}\n"
        @"  repeat with i from tailStart to itemCount\n"
        @"    set end of tailList to name of menu item i of winMenu\n"
        @"  end repeat\n"
        @"  set oldDelims to AppleScript's text item delimiters\n"
        @"  set AppleScript's text item delimiters to \"%c\"\n"
        @"  set tailText to tailList as text\n"
        @"  set AppleScript's text item delimiters to oldDelims\n"
        @"  set clickedName to name of menu item targetIdx of winMenu\n"
        @"  click menu item targetIdx of winMenu\n"
        @"  return \"OK|\" & clickedName & \"|idx=\" & targetIdx & \"|tail=\" & tailText\n"
        @"end tell",
        preface,
        escapedProcess,
        (long)windowsCount,
        escapedTitle,
        (long)windowsCount, (long)windowPos,
        0xA7];  // §

    NSAppleScript *as = [[NSAppleScript alloc] initWithSource:script];
    NSDictionary *errInfo = nil;
    NSAppleEventDescriptor *res = [as executeAndReturnError:&errInfo];
    if (errInfo) {
        return NO;
    }
    NSString *outcome = res.stringValue ?: @"";
    if ([outcome hasPrefix:@"OOB:"]) {
        return NO;
    }
    if (![outcome hasPrefix:@"OK|"]) {
        return NO;
    }

    NSString *clickedName = nil;
    NSString *menuTail = nil;
    NSRange tailRange = [outcome rangeOfString:@"|tail="];
    if (tailRange.location != NSNotFound) {
        NSString *beforeTail = [outcome substringToIndex:tailRange.location];
        menuTail = [outcome substringFromIndex:tailRange.location + tailRange.length];
        NSArray *head = [beforeTail componentsSeparatedByString:@"|"];
        if (head.count >= 2) clickedName = head[1];
    }
    if (outMenuTail && menuTail) *outMenuTail = menuTail;
    if (outClickedName && clickedName) *outClickedName = clickedName;

    return YES;
}

#pragma mark - Provider

@implementation BrowserTabsProvider

+ (BOOL)isChromiumBrowser:(NSString *)bundleID {
    static NSSet<NSString *> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        known = [NSSet setWithArray:@[
            @"com.google.Chrome",
            @"com.google.Chrome.canary",
            @"com.google.Chrome.beta",
            @"com.microsoft.edgemac",
            @"com.microsoft.edgemac.Beta",
            @"com.brave.Browser",
            @"company.thebrowser.Browser",
            @"com.vivaldi.Vivaldi",
            @"org.chromium.Chromium",
            @"app.zen-browser.zen",
        ]];
    });
    return bundleID.length > 0 && [known containsObject:bundleID];
}

+ (BOOL)focusWindow:(CGWindowID)windowID
           sbWindowID:(NSInteger)sbWindowID
             bundle:(NSString *)bundle
                pid:(pid_t)pid {
    if (!bundle.length || ![self isChromiumBrowser:bundle]) return NO;

    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return NO;

    if (sbWindowID <= 0) {
        @try {
            id asWin = FindSBWindowForCGWindow(app, windowID);
            id idObj = [asWin valueForKey:@"id"];
            if ([idObj respondsToSelector:@selector(integerValue)])
                sbWindowID = [idObj integerValue];
        } @catch (NSException *e) { (void)e; }
    }
    if (sbWindowID <= 0) {
        if (pid && windowID) RaiseWindow(pid, windowID);
        return NO;
    }

    NSInteger windowPos = 0, windowsCount = 0;
    if (!SBWindowListIndex(app, sbWindowID, &windowPos, &windowsCount)) {
        if (pid && windowID) RaiseWindow(pid, windowID);
        return NO;
    }

    NSString *processName = ChromiumProcessName(bundle);
    if (!processName.length) {
        if (pid && windowID) RaiseWindow(pid, windowID);
        return NO;
    }

    uint64_t spaceBefore = CurrentActiveSpace();
    uint64_t winSpace = SpaceForWindow(windowID);

    BOOL crossSpace = (winSpace != 0 && spaceBefore != 0 && winSpace != spaceBefore);
    YieldForegroundForActivation();
    if (crossSpace) {
        // Chrome Window menu switches Space+window in one step (no pre-swipe:
        // Ctrl+Arrow is ignored from our process; ISS steps flicker and miss
        // when plist slot order ≠ MC strip order, e.g. 4,7,6,5).
        [BrowserTabsProvider suppressSpaceChangeWarmFor:0.9];
    }

    NSString *targetTitle = nil;
    id asWin = SBWindowWithID(app, sbWindowID);
    if (asWin) targetTitle = ActiveTabTitleFromSBWindow(asWin);

    NSString *menuTail = nil;
    NSString *clickedName = nil;
    if (ClickChromiumWindowMenu(bundle, processName, sbWindowID, windowPos, windowsCount,
                                targetTitle, crossSpace, &menuTail, &clickedName)) {
        if (crossSpace) {
            [BrowserTabsProvider suppressSpaceChangeWarmFor:0.5];
            PostChromiumWindowFocus(bundle, sbWindowID);
            usleep(80000);
        }
        usleep(80000);
        uint64_t spaceAfter = CurrentActiveSpace();
        if (crossSpace && winSpace && spaceAfter != winSpace) {
            NSString *asScript = [NSString stringWithFormat:
                @"tell application id \"%@\" to activate\ndelay 0.3", bundle];
            NSAppleScript *as = [[NSAppleScript alloc] initWithSource:asScript];
            [as executeAndReturnError:nil];
            spaceAfter = CurrentActiveSpace();
        }
        return YES;
    }

    if (crossSpace) {
        (void)SwitchToSpaceID(winSpace);
        if (pid > 0) (void)ActivateAppOnSpaceID(winSpace, pid);
        usleep(100000);
        if (ClickChromiumWindowMenu(bundle, processName, sbWindowID, windowPos, windowsCount,
                                    targetTitle, YES, &menuTail, &clickedName)) {
            PostChromiumWindowFocus(bundle, sbWindowID);
            usleep(80000);
            return YES;
        }
    }

    if (pid && windowID) {
        RaiseWindow(pid, windowID);
        usleep(80000);
    }
    return NO;
}

+ (NSDictionary<NSNumber *, BrowserWindow *> *)
        windowMapForBundle:(NSString *)bundle
                   windows:(NSArray<WindowInfo *> *)windows {
    if (!bundle.length || windows.count == 0) return @{};

    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return @{};

    NSMutableDictionary<NSNumber *, BrowserWindow *> *result =
        [NSMutableDictionary dictionary];

    @try {
        NSArray *asWindows = [app valueForKey:@"windows"];
        if (![asWindows isKindOfClass:NSArray.class]) return @{};

        NSMutableArray<NSNumber *> *claimedCG = [NSMutableArray array];
        NSMutableArray *sbTitles = [NSMutableArray array];
        for (id w in asWindows) {
            NSString *t = ActiveTabTitleFromSBWindow(w);
            [sbTitles addObject:t ?: [NSNull null]];
        }

        for (NSUInteger i = 0; i < asWindows.count; i++) {
            id asWin = asWindows[i];
            NSString *sbTitle = (sbTitles[i] == [NSNull null]) ? nil : sbTitles[i];

            CGWindowID bestWid = 0;
            int bestScore = 0;
            for (WindowInfo *wi in windows) {
                if ([claimedCG containsObject:@(wi.windowID)]) continue;
                int score = 0;
                if (BoundsMatchCGRect([asWin valueForKey:@"bounds"], wi.frame, 5.0)) score += 10;
                if (TitlesMatch(sbTitle, wi.title)) score += 20;
                if (score > bestScore) {
                    bestScore = score;
                    bestWid = wi.windowID;
                }
            }
            if (bestScore == 0) {
                for (WindowInfo *wi in windows) {
                    if (![claimedCG containsObject:@(wi.windowID)]) {
                        bestWid = wi.windowID;
                        break;
                    }
                }
            }
            if (!bestWid) continue;
            [claimedCG addObject:@(bestWid)];

            id activeTabIdxObj = [asWin valueForKey:@"activeTabIndex"];
            NSInteger activeIdx =
                [activeTabIdxObj respondsToSelector:@selector(integerValue)]
                ? [activeTabIdxObj integerValue] : 0;

            NSArray *asTabs = [asWin valueForKey:@"tabs"];
            if (![asTabs isKindOfClass:NSArray.class]) continue;

            NSMutableArray<BrowserTab *> *tabs = [NSMutableArray array];
            NSInteger idx = 1;
            for (id asTab in asTabs) {
                BrowserTab *t = [[BrowserTab alloc] init];
                t.tabIndex = idx;
                NSString *title = [asTab valueForKey:@"title"];
                t.title = title.length ? title : @"(untitled)";
                t.isActive = (idx == activeIdx);
                [tabs addObject:t];
                idx++;
            }
            if (tabs.count == 0) continue;

            NSInteger sbID = 0;
            id sbIDObj = [asWin valueForKey:@"id"];
            if ([sbIDObj respondsToSelector:@selector(integerValue)])
                sbID = [sbIDObj integerValue];

            BrowserWindow *bw = [[BrowserWindow alloc] init];
            bw.tabs = tabs;
            bw.sbWindowID = sbID;
            result[@(bestWid)] = bw;
        }
    } @catch (NSException *e) {
    }

    return result;
}

+ (BOOL)switchToTab:(NSInteger)tabIndex
           inWindow:(CGWindowID)windowID
             bundle:(NSString *)bundle
                pid:(pid_t)pid {
    if (!bundle.length) return NO;
    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return NO;

    NSInteger sbID = 0;
    @try {
        id asWin = FindSBWindowForCGWindow(app, windowID);
        if (!asWin) return NO;
        id sbIDObj = [asWin valueForKey:@"id"];
        if ([sbIDObj respondsToSelector:@selector(integerValue)])
            sbID = [sbIDObj integerValue];
        [asWin setValue:@(tabIndex) forKey:@"activeTabIndex"];
    } @catch (NSException *e) {
        return NO;
    }

    return [self focusWindow:windowID sbWindowID:sbID bundle:bundle pid:pid];
}

+ (BrowserWindow *)windowForSBID:(NSInteger)sbWindowID
                          bundle:(NSString *)bundle {
    if (!bundle.length || sbWindowID == 0) return nil;
    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return nil;

    @try {
        NSArray *asWindows = [app valueForKey:@"windows"];
        if (![asWindows isKindOfClass:NSArray.class]) return nil;

        for (id asWin in asWindows) {
            id idObj = [asWin valueForKey:@"id"];
            if (![idObj respondsToSelector:@selector(integerValue)]) continue;
            if ([idObj integerValue] != sbWindowID) continue;

            id activeTabIdxObj = [asWin valueForKey:@"activeTabIndex"];
            NSInteger activeIdx =
                [activeTabIdxObj respondsToSelector:@selector(integerValue)]
                ? [activeTabIdxObj integerValue] : 0;

            NSArray *asTabs = [asWin valueForKey:@"tabs"];
            if (![asTabs isKindOfClass:NSArray.class]) return nil;

            NSMutableArray<BrowserTab *> *tabs = [NSMutableArray array];
            NSInteger idx = 1;
            for (id asTab in asTabs) {
                BrowserTab *t = [[BrowserTab alloc] init];
                t.tabIndex = idx;
                NSString *title = [asTab valueForKey:@"title"];
                t.title = title.length ? title : @"(untitled)";
                t.isActive = (idx == activeIdx);
                [tabs addObject:t];
                idx++;
            }

            BrowserWindow *bw = [[BrowserWindow alloc] init];
            bw.tabs = tabs;
            bw.sbWindowID = sbWindowID;
            return bw;
        }
    } @catch (NSException *e) {
    }
    return nil;
}

+ (BOOL)closeTab:(NSInteger)tabIndex
        inWindow:(CGWindowID)windowID
          bundle:(NSString *)bundle {
    if (!bundle.length) return NO;
    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return NO;

    @try {
        id asWin = FindSBWindowForCGWindow(app, windowID);
        if (!asWin) return NO;
        NSArray *tabs = [asWin valueForKey:@"tabs"];
        if (![tabs isKindOfClass:NSArray.class]) return NO;
        if (tabIndex < 1 || tabIndex > (NSInteger)tabs.count) return NO;
        id targetTab = tabs[tabIndex - 1];

        #pragma clang diagnostic push
        #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        if ([targetTab respondsToSelector:@selector(close)]) {
            [targetTab performSelector:@selector(close)];
            return YES;
        }
        #pragma clang diagnostic pop
    } @catch (NSException *e) {
    }
    return NO;
}

+ (void)newTabInWindow:(CGWindowID)windowID
                bundle:(NSString *)bundle
                   pid:(pid_t)pid {
    if (!bundle.length) return;
    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return;

    NSInteger sbID = 0;
    @try {
        id asWin = FindSBWindowForCGWindow(app, windowID);
        if (!asWin) return;
        id sbIDObj = [asWin valueForKey:@"id"];
        if ([sbIDObj respondsToSelector:@selector(integerValue)])
            sbID = [sbIDObj integerValue];
        if (sbID <= 0) return;

        NSString *script = [NSString stringWithFormat:
            @"tell application id \"%@\" to make new tab at end of tabs of "
            @"window id %ld with properties {URL:\"chrome://newtab\"}",
            bundle, (long)sbID];
        NSAppleScript *as = [[NSAppleScript alloc] initWithSource:script];
        [as executeAndReturnError:nil];
    } @catch (NSException *e) {
        return;
    }

    [self focusWindow:windowID sbWindowID:sbID bundle:bundle pid:pid];
}

+ (void)suppressSpaceChangeWarmFor:(NSTimeInterval)seconds {
    gSuppressSpaceWarmUntil = CFAbsoluteTimeGetCurrent() + seconds;
}

+ (BOOL)isSpaceChangeWarmSuppressed {
    return CFAbsoluteTimeGetCurrent() < gSuppressSpaceWarmUntil;
}

+ (void)warmAppleScriptBridgeForBundle:(NSString *)bundle {
    if (!bundle.length) return;
    static NSMutableSet<NSString *> *primed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ primed = [NSMutableSet set]; });
    @synchronized (primed) {
        if ([primed containsObject:bundle]) return;
        [primed addObject:bundle];
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *script = [NSString stringWithFormat:
            @"tell application id \"%@\" to count windows\n"
            @"tell application \"System Events\" to return 1",
            bundle];
        NSAppleScript *as = [[NSAppleScript alloc] initWithSource:script];
        NSDictionary *err = nil;
        [as executeAndReturnError:&err];
    });
}

@end
