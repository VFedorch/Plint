// LauncherFeatures.m — see LauncherFeatures.h.
#import "LauncherFeatures.h"
#import "ClipboardMonitor.h"
#import "SnippetStore.h"

const NSInteger MPLauncherFeatureCount = 4;

#pragma mark - Storage

static NSString *DefaultsKeyForFeature(MPLauncherFeatureType type) {
    switch (type) {
        case MPLauncherFeatureClipboard:   return @"MPLauncher.Feature.Clipboard";
        case MPLauncherFeatureTerminal:    return @"MPLauncher.Feature.Terminal";
        case MPLauncherFeatureAppAnalyzer: return @"MPLauncher.Feature.AppAnalyzer";
        case MPLauncherFeatureSnippets:    return @"MPLauncher.Feature.Snippets";
    }
    return nil;
}

BOOL MPLauncherFeatureIsEnabled(MPLauncherFeatureType type) {
    NSString *key = DefaultsKeyForFeature(type);
    if (!key) return NO;
    return [[NSUserDefaults standardUserDefaults] boolForKey:key];
}

void MPLauncherFeatureSetEnabled(MPLauncherFeatureType type, BOOL enabled) {
    NSString *key = DefaultsKeyForFeature(type);
    if (!key) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d boolForKey:key] == enabled && [d objectForKey:key] != nil) return;
    [d setBool:enabled forKey:key];
}

#pragma mark - Display metadata

NSString *MPLauncherFeatureDisplayName(MPLauncherFeatureType type) {
    switch (type) {
        case MPLauncherFeatureClipboard:   return @"Clipboard History";
        case MPLauncherFeatureTerminal:    return @"Terminal History";
        case MPLauncherFeatureAppAnalyzer: return @"App Analyzer";
        case MPLauncherFeatureSnippets:    return @"Snippets";
    }
    return @"";
}

NSString *MPLauncherFeatureDescription(MPLauncherFeatureType type) {
    switch (type) {
        case MPLauncherFeatureClipboard:
            return @"Keep an in-memory history of what you copy (text and "
                    "images) for this session, accessible from the sidebar. "
                    "No additional permissions required.";
        case MPLauncherFeatureTerminal:
            return @"List your recent shell commands (zsh, bash, fish) with "
                    "copy-on-click, read locally from your history files. "
                    "No additional permissions required.";
        case MPLauncherFeatureAppAnalyzer:
            return @"See how much disk space each app takes up, sorted "
                    "largest-first, including leftover support files. Removing "
                    "an app and its files is available as a bonus. Requires "
                    "access to other apps' data to measure their size.";
        case MPLauncherFeatureSnippets:
            return @"Save reusable text templates — terminal commands, email "
                    "replies, boilerplate — grouped by category, with "
                    "copy-on-click. No additional permissions required.";
    }
    return @"";
}

NSString *MPLauncherFeatureSymbolName(MPLauncherFeatureType type) {
    switch (type) {
        case MPLauncherFeatureClipboard:   return @"doc.on.clipboard";
        case MPLauncherFeatureTerminal:    return @"terminal";
        case MPLauncherFeatureAppAnalyzer: return @"internaldrive";
        case MPLauncherFeatureSnippets:    return @"text.badge.star";
    }
    return @"app";
}

BOOL MPLauncherFeatureNeedsPermission(MPLauncherFeatureType type) {
    return type == MPLauncherFeatureAppAnalyzer;
}

#pragma mark - Permission request (App Analyzer)

// Probe one other-app sandbox container to surface the single
// kTCCServiceSystemPolicyAppData ("access data from other apps") consent.
// One Allow covers the whole class, so a single read is enough to drive the
// prompt; the grant then persists across launches. We pick the largest
// existing container so the read is meaningful and deterministic.
static BOOL ProbeAppDataAccess(void) {
    NSString *containers = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Containers"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:containers error:NULL];
    if (entries.count == 0) {
        // No third-party containers at all — nothing protected to read, so
        // the analyzer won't trigger the prompt later either.
        return YES;
    }

    // Reading the contents of any container's Data directory is what trips
    // TCC. Attempt it for entries until one actually returns data (granted)
    // or we exhaust the list (denied / still pending).
    for (NSString *entry in entries) {
        if ([entry hasPrefix:@"."]) continue;
        NSString *dataDir = [[containers stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:@"Data"];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:dataDir isDirectory:&isDir] || !isDir) continue;
        NSError *err = nil;
        NSArray<NSString *> *kids = [fm contentsOfDirectoryAtPath:dataDir error:&err];
        // A non-nil result (even empty) means TCC let us in.
        if (kids != nil && err == nil) return YES;
    }
    return NO;
}

void MPLauncherFeatureRequestPermission(MPLauncherFeatureType type,
                                        MPLauncherFeaturePermissionCompletion completion) {
    if (type != MPLauncherFeatureAppAnalyzer) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, nil); });
        }
        return;
    }

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL granted = ProbeAppDataAccess();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!completion) return;
            if (granted) {
                completion(YES, nil);
            } else {
                completion(NO,
                    @"App Analyzer needs access to other apps' data to measure "
                    @"how much space they use. Allow access when prompted, or "
                    @"enable it later in System Settings \u2192 Privacy & "
                    @"Security \u2192 App Management / Files and Folders.");
            }
        });
    });
}

#pragma mark - Lifecycle

void MPLauncherFeatureStart(MPLauncherFeatureType type) {
    switch (type) {
        case MPLauncherFeatureClipboard:
            [[MPClipboardMonitor sharedMonitor] start];
            return;
        case MPLauncherFeatureSnippets:
            // Snippets are user-managed via snippets.json; no auto-seeding.
            return;
        case MPLauncherFeatureTerminal:
        case MPLauncherFeatureAppAnalyzer:
            // Read on demand when their pane opens — no background work.
            return;
    }
}

void MPLauncherFeatureStop(MPLauncherFeatureType type) {
    switch (type) {
        case MPLauncherFeatureClipboard:
            [[MPClipboardMonitor sharedMonitor] stop];
            return;
        case MPLauncherFeatureTerminal:
        case MPLauncherFeatureAppAnalyzer:
        case MPLauncherFeatureSnippets:
            return;
    }
}
