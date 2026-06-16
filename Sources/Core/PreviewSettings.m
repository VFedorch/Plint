#import "PreviewSettings.h"
#import "Foundation.h"
#import "BrowserTabs.h"
#import "OutlookCalendarView.h"
#import <sys/fcntl.h>

const NSInteger MPPreviewTypeCount = 5;

#pragma mark - Storage

// One stable defaults key per preview type — appended to a common prefix
// so it's easy to wipe via `defaults delete com.vfedorch.plint MPPreview.…`.
static NSString *DefaultsKeyForType(MPPreviewType type) {
    switch (type) {
        case MPPreviewTypeBrowserTabs:   return @"MPPreview.BrowserTabs";
        case MPPreviewTypeMediaControls: return @"MPPreview.MediaControls";
        case MPPreviewTypeSystemMonitor: return @"MPPreview.SystemMonitor";
        case MPPreviewTypeOutlook:       return @"MPPreview.Outlook";
        case MPPreviewTypeDocker:        return @"MPPreview.Docker";
    }
    return nil;
}

BOOL MPPreviewTypeIsEnabled(MPPreviewType type) {
    NSString *key = DefaultsKeyForType(type);
    if (!key) return NO;
    return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

void MPPreviewTypeSetEnabled(MPPreviewType type, BOOL enabled) {
    NSString *key = DefaultsKeyForType(type);
    if (!key) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d boolForKey:key] == enabled && [d objectForKey:key] != nil) return;
    [d setBool:enabled forKey:key];
}

#pragma mark - Display metadata

NSString *MPPreviewTypeDisplayName(MPPreviewType type) {
    switch (type) {
        case MPPreviewTypeBrowserTabs:   return @"Browser Tabs";
        case MPPreviewTypeMediaControls: return @"Media Controls";
        case MPPreviewTypeSystemMonitor: return @"System Monitor";
        case MPPreviewTypeOutlook:       return @"Outlook Calendar";
        case MPPreviewTypeDocker:        return @"Docker Containers";
    }
    return @"";
}

NSString *MPPreviewTypeDescription(MPPreviewType type) {
    switch (type) {
        case MPPreviewTypeBrowserTabs:
            return @"Show open tabs and a “new tab” shortcut when hovering "
                    "over Chrome, Edge, Brave, Arc and other Chromium-based "
                    "browsers. Requires Automation access for each browser.";
        case MPPreviewTypeMediaControls:
            return @"Show now-playing artwork with play, skip and seek "
                    "controls when hovering over Spotify, Music or iTunes. "
                    "Requires Automation access for each player.";
        case MPPreviewTypeSystemMonitor:
            return @"Replace the Activity Monitor thumbnail with a live "
                    "dashboard of CPU, memory, disk, network and battery "
                    "metrics. No additional permissions required.";
        case MPPreviewTypeOutlook:
            return @"Replace the Outlook thumbnail with today's meetings "
                    "list, parsed locally from Outlook's calendar widget "
                    "data. Requires file access to Outlook's container.";
        case MPPreviewTypeDocker:
            return @"Replace the Docker Desktop thumbnail with a list of "
                    "running containers (name, image, ports and uptime). "
                    "No additional permissions required.";
    }
    return @"";
}

NSString *MPPreviewTypeSymbolName(MPPreviewType type) {
    switch (type) {
        case MPPreviewTypeBrowserTabs:   return @"safari";
        case MPPreviewTypeMediaControls: return @"play.circle";
        case MPPreviewTypeSystemMonitor: return @"chart.bar.xaxis";
        case MPPreviewTypeOutlook:       return @"calendar";
        case MPPreviewTypeDocker:        return @"shippingbox";
    }
    return @"app";
}

BOOL MPPreviewTypeNeedsPermission(MPPreviewType type) {
    return type == MPPreviewTypeBrowserTabs
        || type == MPPreviewTypeMediaControls
        || type == MPPreviewTypeOutlook;
}

#pragma mark - Permission probing

// Drive a one-shot AppleScript at `bundle` to surface the system's
// Automation prompt. Same pattern as `warmAppleScriptBridgeForBundle`,
// but synchronous and result-aware — the caller dispatches it onto a
// background queue itself.
//
// errAEEventNotPermitted (-1743) → user denied.
// All other errors are treated as soft failures (target not running,
// AppleScript syntax error, etc.) and bubble up as "granted" because
// they don't represent an explicit denial; a subsequent retry once
// the target is running would prompt again.
static BOOL ProbeAutomationPermissionForBundle(NSString *bundle) {
    if (!bundle.length) return YES;
    NSString *src = [NSString stringWithFormat:
        @"tell application id \"%@\" to count windows", bundle];
    NSAppleScript *script = [[NSAppleScript alloc] initWithSource:src];
    NSDictionary *err = nil;
    [script executeAndReturnError:&err];
    if (!err) return YES;
    NSNumber *code = err[NSAppleScriptErrorNumber];
    if (code.intValue == -1743) return NO;
    return YES;
}

// Filter `bundles` to those that are currently running. Apps that are
// not running can't trigger the Automation prompt anyway — the system
// only shows it when an Apple Event is en route to a live target.
static NSArray<NSString *> *RunningBundlesAmong(NSArray<NSString *> *bundles) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *bid in bundles) {
        if (!bid.length) continue;
        if ([NSRunningApplication runningApplicationsWithBundleIdentifier:bid].count > 0) {
            [out addObject:bid];
        }
    }
    return out;
}

// Run the AppleScript probe for every bundle on a background queue and
// dispatch the aggregate result to the main queue.
static void RequestAutomationForBundles(NSArray<NSString *> *bundles,
                                        MPPreviewPermissionCompletion completion) {
    if (bundles.count == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(YES, nil);
            });
        }
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *denied = [NSMutableArray array];
        for (NSString *bid in bundles) {
            if (!ProbeAutomationPermissionForBundle(bid)) [denied addObject:bid];
        }
        BOOL granted = (denied.count == 0);
        NSString *err = nil;
        if (!granted) {
            err = [NSString stringWithFormat:
                @"Automation access was denied for %@. Enable it in System "
                @"Settings → Privacy & Security → Automation, then turn this "
                @"setting on again.", [denied componentsJoinedByString:@", "]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(granted, err);
        });
    });
}

#pragma mark - Bookmark restore at launch

static BOOL ResolveOutlookBookmark(void);

void MPPreviewSettingsRestoreBookmarks(void) {
    // Currently only Outlook uses a security-scoped bookmark. Resolve
    // it eagerly so the file watcher and hasCalendarData can open the
    // file without a TCC prompt on subsequent launches.
    if (MPPreviewTypeIsEnabled(MPPreviewTypeOutlook)) {
        ResolveOutlookBookmark();
    }
}

#pragma mark - Outlook file-access bookmark

// NSUserDefaults key for the security-scoped bookmark data that
// grants persistent read access to Outlook's store.json container.
static NSString *const kOutlookBookmarkKey = @"MPPreview.OutlookBookmark";

// Retained while we hold security-scoped access, so the matching
// stopAccessingSecurityScopedResource can be issued on disable.
static NSURL *_outlookAccessedURL = nil;

// The Group Container directory we need access to.
static NSString *OutlookContainerPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:
        @"Library/Group Containers/UBF8T346G9.Office"];
}

// Try to resolve a previously stored security-scoped bookmark and
// start accessing the resource. Returns YES if the bookmark was valid
// and the resource is now accessible (stale bookmarks return NO).
static BOOL ResolveOutlookBookmark(void) {
    NSData *bmData = [[NSUserDefaults standardUserDefaults] dataForKey:kOutlookBookmarkKey];
    if (!bmData.length) return NO;
    BOOL stale = NO;
    NSError *err = nil;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bmData
                                           options:NSURLBookmarkResolutionWithSecurityScope
                                     relativeToURL:nil
                               bookmarkDataIsStale:&stale
                                             error:&err];
    if (!url || stale || err) {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:kOutlookBookmarkKey];
        return NO;
    }
    [url startAccessingSecurityScopedResource];
    _outlookAccessedURL = url;
    return YES;
}

// Store a new security-scoped bookmark for the Outlook container URL.
// Called after a successful probe (the first `open()` that triggered
// the TCC prompt and was accepted). The bookmark data persists through
// app restarts so the prompt never shows again.
static void SaveOutlookBookmark(NSURL *containerURL) {
    NSError *err = nil;
    NSData *bmData = [containerURL bookmarkDataWithOptions:
                          NSURLBookmarkCreationWithSecurityScope
                      includingResourceValuesForKeys:nil
                                       relativeToURL:nil
                                               error:&err];
    if (bmData.length) {
        [[NSUserDefaults standardUserDefaults] setObject:bmData forKey:kOutlookBookmarkKey];
    }
}

// Probe: open the store.json (or the container dir) to trigger a
// potential TCC file-access prompt. If successful, persist a
// security-scoped bookmark so subsequent launches skip the prompt.
static void RequestOutlookFileAccess(MPPreviewPermissionCompletion completion) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *containerPath = OutlookContainerPath();
        NSString *storePath = [containerPath stringByAppendingPathComponent:
            @"Library/Application Support/Calendar Widget/store.json"];

        // First, try resolving an existing bookmark — fast path that
        // avoids the prompt entirely on subsequent launches.
        if (ResolveOutlookBookmark()) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(YES, nil);
            });
            return;
        }

        // No valid bookmark — do a real file read to trigger TCC.
        // open(O_EVTONLY) won't work for TCC; we need an actual data read.
        NSData *data = [NSData dataWithContentsOfFile:storePath];
        BOOL granted = (data != nil) ||
            [[NSFileManager defaultManager] isReadableFileAtPath:storePath];

        if (!granted) {
            // Check if the directory itself exists but we got denied.
            BOOL dirExists = [[NSFileManager defaultManager]
                fileExistsAtPath:containerPath];
            if (dirExists) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (completion) completion(NO,
                        @"Plint needs access to Outlook's calendar widget data. "
                        @"Please allow file access when prompted, or enable it "
                        @"in System Settings → Privacy & Security → Files and "
                        @"Folders.");
                });
                return;
            }
            // Container doesn't exist — Outlook isn't installed or hasn't
            // created the widget data yet. Not an error per se.
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(YES, nil);
            });
            return;
        }

        // Access granted — save bookmark for future launches.
        NSURL *containerURL = [NSURL fileURLWithPath:containerPath isDirectory:YES];
        SaveOutlookBookmark(containerURL);

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) completion(YES, nil);
        });
    });
}

void MPPreviewRequestPermission(MPPreviewType type,
                                MPPreviewPermissionCompletion completion) {
    switch (type) {
        case MPPreviewTypeBrowserTabs: {
            NSMutableArray<NSString *> *targets = [NSMutableArray array];
            for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) {
                NSString *bid = a.bundleIdentifier;
                if ([BrowserTabsProvider isChromiumBrowser:bid]) [targets addObject:bid];
            }
            RequestAutomationForBundles(targets, completion);
            return;
        }
        case MPPreviewTypeMediaControls: {
            // Only Spotify / Music / iTunes expose a rich AppleScript
            // surface (see IsSBControllableMediaPlayer in MediaRemote.m).
            // Podcasts is out — it falls back to the MR helper, which
            // uses no per-app TCC bucket.
            static NSArray<NSString *> *kSBPlayers;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                kSBPlayers = @[ @"com.spotify.client",
                                @"com.apple.Music",
                                @"com.apple.iTunes" ];
            });
            RequestAutomationForBundles(RunningBundlesAmong(kSBPlayers), completion);
            return;
        }
        case MPPreviewTypeOutlook: {
            RequestOutlookFileAccess(completion);
            return;
        }
        case MPPreviewTypeSystemMonitor:
        case MPPreviewTypeDocker:
        default:
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(YES, nil);
                });
            }
            return;
    }
}

void MPPreviewRevokeOnDisable(MPPreviewType type) {
    switch (type) {
        case MPPreviewTypeOutlook: {
            // Stop watching store.json and drop the cache.
            [OutlookCalendarView stopMonitoring];
            // Release security-scoped access and forget the bookmark so a
            // later launch won't silently restore file access. macOS keeps
            // the underlying TCC grant; we simply stop using it.
            if (_outlookAccessedURL) {
                [_outlookAccessedURL stopAccessingSecurityScopedResource];
                _outlookAccessedURL = nil;
            }
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:kOutlookBookmarkKey];
            return;
        }
        case MPPreviewTypeBrowserTabs:
        case MPPreviewTypeMediaControls:
        case MPPreviewTypeSystemMonitor:
        case MPPreviewTypeDocker:
        default:
            // Automation grants are per-app TCC buckets Plint can't revoke;
            // the media helper is lazy and idles when unused. Nothing to
            // release here.
            return;
    }
}
