// LauncherView+AppAnalyzer.m — the App Analyzer tool pane: enumerating user
// apps, probing on-disk leftovers, async size computation (largest-first),
// and — as a bonus — removal to Trash.
#import "LauncherView_Internal.h"
#import "AppCatalog.h"
#import "Foundation.h"
@import QuartzCore;

@implementation LauncherView (AppAnalyzer)

// User (non-system) applications the analyzer measures. We exclude the
// read-only system roots so we never offer to delete Apple-bundled apps.
- (NSArray<AppInfo *> *)_analyzableApps {
    if (_appAnalyzerApps) return _appAnalyzerApps;
    NSMutableArray<AppInfo *> *out = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    MPVisitLeafApps([AppCatalog sharedCatalog].apps ?: @[], ^(AppInfo *item) {
        if (!item.url || item.isFolder) return;
        NSString *path = item.url.path;
        // Skip macOS system apps — those under /System and the protected
        // core utilities in /Applications/Utilities owned by Apple.
        if ([path hasPrefix:@"/System/"]) return;
        // Hide apps we just trashed before the catalog rescan finishes.
        if (![fm fileExistsAtPath:path]) return;
        [out addObject:item];
    });
    [out sortUsingComparator:^NSComparisonResult(AppInfo *a, AppInfo *b) {
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];
    _appAnalyzerApps = out;
    return _appAnalyzerApps;
}

// Candidate leftover locations for an app, given its bundle id and name.
// Mirrors the common ~/Library directories app installers write into.
// Existence and size are filled in by the async size pass.
- (NSArray<MPUninstallLocation *> *)_candidateLocationsForApp:(AppInfo *)app {
    NSMutableArray<MPUninstallLocation *> *out = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    // The .app bundle itself — always present, locked (can't be unchecked).
    if (app.url) {
        MPUninstallLocation *bundle = [MPUninstallLocation new];
        bundle.url = app.url;
        bundle.displayPath = [self _abbreviatePath:app.url.path];
        bundle.locked = YES;
        bundle.selected = YES;
        [out addObject:bundle];
    }

    NSString *home = NSHomeDirectory();
    NSString *bid = app.bundleID;
    NSString *name = app.displayName;

    // (relative dir under ~, match component). We probe both the bundle id
    // and the display name as the trailing component.
    NSArray<NSArray<NSString *> *> *probes = @[
        @[@"Library/Application Support", name ?: @""],
        @[@"Library/Application Support", bid ?: @""],
        @[@"Library/Caches",              bid ?: @""],
        @[@"Library/Caches",              name ?: @""],
        @[@"Library/Preferences",         bid ? [bid stringByAppendingString:@".plist"] : @""],
        @[@"Library/Logs",                name ?: @""],
        @[@"Library/Logs",                bid ?: @""],
        @[@"Library/Saved Application State", bid ? [bid stringByAppendingString:@".savedState"] : @""],
        @[@"Library/Containers",          bid ?: @""],
        @[@"Library/HTTPStorages",        bid ?: @""],
        @[@"Library/WebKit",              bid ?: @""],
        @[@"Library/Group Containers",    bid ?: @""],
        @[@"Library/LaunchAgents",        bid ? [bid stringByAppendingString:@".plist"] : @""],
        @[@"Library/Application Support/CrashReporter", name ?: @""],
    ];

    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSArray<NSString *> *probe in probes) {
        NSString *leaf = probe[1];
        if (leaf.length == 0) continue;
        [self _appendAnalyzerPathIfExists:[[home stringByAppendingPathComponent:probe[0]]
                                              stringByAppendingPathComponent:leaf]
                                      seen:seen out:out fm:fm];
    }

    // Preferences/ByHost — files named "<bundleId>.plist.<hostid>".
    if (bid.length > 0) {
        NSString *byHost = [home stringByAppendingPathComponent:@"Library/Preferences/ByHost"];
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:byHost error:NULL];
        for (NSString *entry in entries) {
            if (![entry hasPrefix:bid]) continue;
            [self _appendAnalyzerPathIfExists:[byHost stringByAppendingPathComponent:entry]
                                          seen:seen out:out fm:fm];
        }
    }
    return out;
}

- (void)_appendAnalyzerPathIfExists:(NSString *)full
                                seen:(NSMutableSet<NSString *> *)seen
                                 out:(NSMutableArray<MPUninstallLocation *> *)out
                                  fm:(NSFileManager *)fm {
    if (full.length == 0 || [seen containsObject:full]) return;
    if (![fm fileExistsAtPath:full]) return;
    [seen addObject:full];
    MPUninstallLocation *loc = [MPUninstallLocation new];
    loc.url = [NSURL fileURLWithPath:full];
    loc.displayPath = [self _abbreviatePath:full];
    loc.selected = YES;
    [out addObject:loc];
}

- (NSString *)_abbreviatePath:(NSString *)path {
    NSString *home = NSHomeDirectory();
    if ([path hasPrefix:home]) {
        return [@"~" stringByAppendingString:[path substringFromIndex:home.length]];
    }
    return path;
}

// Recursive on-disk size of a file or directory. Runs off the main thread.
- (unsigned long long)_sizeAtURL:(NSURL *)url {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSNumber *isDir = nil;
    if (![url getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:NULL]) return 0;

    if (!isDir.boolValue) {
        NSNumber *sz = nil;
        [url getResourceValue:&sz forKey:NSURLTotalFileAllocatedSizeKey error:NULL];
        if (!sz) [url getResourceValue:&sz forKey:NSURLFileSizeKey error:NULL];
        return sz.unsignedLongLongValue;
    }

    unsigned long long total = 0;
    NSDirectoryEnumerator<NSURL *> *en =
        [fm enumeratorAtURL:url
 includingPropertiesForKeys:@[NSURLTotalFileAllocatedSizeKey, NSURLFileSizeKey]
                    options:0 errorHandler:nil];
    for (NSURL *child in en) {
        NSNumber *sz = nil;
        [child getResourceValue:&sz forKey:NSURLTotalFileAllocatedSizeKey error:NULL];
        if (!sz) [child getResourceValue:&sz forKey:NSURLFileSizeKey error:NULL];
        total += sz.unsignedLongLongValue;
    }
    return total;
}

- (void)_rebuildAppAnalyzerRows {
    MPStackViewRemoveAllArrangedSubviews(_appAnalyzerStack);
    [_appAnalyzerRows removeAllObjects];
    MPUninstallCache *cache = [MPUninstallCache shared];

    NSArray<AppInfo *> *apps = MPFilterAppInfosBySearchQuery([self _analyzableApps], _searchQuery);
    if (apps.count == 0) {
        MPAddLauncherPaneEmptyHint(_appAnalyzerStack, @"internaldrive",
            @"No user-installed applications found.\n\n"
            "Plint only lists apps outside the read-only system locations, "
            "so Apple-bundled apps never appear here.",
            YES);
        return;
    }

    // Sort largest-first using cached sizes. Apps not yet sized sort to the
    // bottom (size 0) and float up once the async pass fills them in.
    apps = [apps sortedArrayUsingComparator:^NSComparisonResult(AppInfo *a, AppInfo *b) {
        unsigned long long sa = cache.sizesByAppPath[a.url.path].unsignedLongLongValue;
        unsigned long long sb = cache.sizesByAppPath[b.url.path].unsignedLongLongValue;
        if (sa != sb) return (sa > sb) ? NSOrderedAscending : NSOrderedDescending;
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];

    __weak typeof(self) weakSelf = self;
    for (AppInfo *app in apps) {
        MPUninstallRow *row = [[MPUninstallRow alloc] initWithApp:app];
        AppInfo *captured = app;
        __weak MPUninstallRow *weakRow = row;
        row.onToggleExpand = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            MPUninstallRow *strongRow = weakRow;
            if (!self2 || !strongRow) return;
            [self2 _toggleAppAnalyzerRow:strongRow forApp:captured];
        };
        row.onUninstall = ^(NSArray<MPUninstallLocation *> *sel) {
            __strong typeof(weakSelf) self2 = weakSelf;
            if (!self2) return;
            [self2 _confirmUninstallApp:captured locations:sel];
        };
        [_appAnalyzerStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_appAnalyzerStack.widthAnchor].active = YES;
        [_appAnalyzerRows addObject:row];

        // If sizes are already cached, populate the row immediately so the
        // displayed size is correct without waiting on a fresh pass.
        NSArray<MPUninstallLocation *> *cachedLocs = cache.locsByAppPath[app.url.path];
        if (cachedLocs) {
            [row setLocations:cachedLocs
                    totalBytes:cache.sizesByAppPath[app.url.path].unsignedLongLongValue];
        }
    }

    // Kick a one-time background pass to size every app, then re-sort. We
    // guard with a flag so repeated rebuilds (search keystrokes) don't spawn
    // overlapping passes.
    [self _ensureAppAnalyzerSizesComputed];
}

// Size every uninstallable app off the main thread, caching results. When
// the pass finishes, rebuild the list so it sorts largest-first.
- (void)_ensureAppAnalyzerSizesComputed {
    if (_appAnalyzerSizing) return;
    NSArray<AppInfo *> *apps = [self _analyzableApps];
    MPUninstallCache *cache = [MPUninstallCache shared];
    AppCatalog *cat = [AppCatalog sharedCatalog];
    [cache noteCatalogLeafCount:cat.leafAppCount];
    if ([cache hasCompleteSizesForApps:apps]) return;

    _appAnalyzerSizing = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        for (AppInfo *app in apps) {
            NSArray<MPUninstallLocation *> *locs = [self2 _candidateLocationsForApp:app];
            unsigned long long total = 0;
            for (MPUninstallLocation *loc in locs) {
                loc.sizeBytes = [self2 _sizeAtURL:loc.url];
                total += loc.sizeBytes;
            }
            NSString *key = app.url.path;
            // Publish each result as it lands so the visible row updates
            // incrementally instead of waiting for the whole pass.
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self3 = weakSelf;
                if (!self3) return;
                MPUninstallCache *c = [MPUninstallCache shared];
                c.sizesByAppPath[key] = @(total);
                c.locsByAppPath[key] = locs;
                c.catalogLeafCount = [AppCatalog sharedCatalog].leafAppCount;
                for (NSView *v in self3->_appAnalyzerRows) {
                    if ([v isKindOfClass:[MPUninstallRow class]]) {
                        MPUninstallRow *r = (MPUninstallRow *)v;
                        if ([r.app.url.path isEqualToString:key]) {
                            [r setLocations:locs totalBytes:total];
                            break;
                        }
                    }
                }
            });
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self3 = weakSelf;
            if (!self3) return;
            self3->_appAnalyzerSizing = NO;
            // Whole pass done → rebuild once to apply the largest-first sort.
            if (self3->_sidebarSelection.kind == MPSidebarKindAppAnalyzer && !self3->_settingsMode) {
                [self3 _rebuildAppAnalyzerRows];
            }
        });
    });
}

// Single-open accordion: expanding one row collapses the others.
- (void)_toggleAppAnalyzerRow:(MPUninstallRow *)row forApp:(AppInfo *__unused)app {
    BOOL willExpand = !row.expanded;
    for (NSView *v in _appAnalyzerRows) {
        if ([v isKindOfClass:[MPUninstallRow class]]) {
            MPUninstallRow *r = (MPUninstallRow *)v;
            if (r == row) r.expanded = willExpand;
            else if (r.expanded) r.expanded = NO;
        }
    }
}

- (BOOL)_isAppRunning:(AppInfo *)app {
    if (app.bundleID.length == 0) return NO;
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:app.bundleID].count > 0;
}

- (void)_confirmUninstallApp:(AppInfo *)app
                   locations:(NSArray<MPUninstallLocation *> *)locations {
    if (locations.count == 0) return;

    unsigned long long total = 0;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (MPUninstallLocation *loc in locations) {
        total += loc.sizeBytes;
        [paths addObject:loc.displayPath ?: loc.url.path];
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:@"Move %@ to the Trash?", app.displayName];
    NSMutableString *info = [NSMutableString stringWithFormat:
        @"%lu item%@ totalling %@ will be moved to the Trash. You can restore "
         "them from the Trash until you empty it.\n\n%@",
        (unsigned long)locations.count, locations.count == 1 ? @"" : @"s",
        MPHumanSize(total), [paths componentsJoinedByString:@"\n"]];
    if ([self _isAppRunning:app]) {
        [info appendString:
            @"\n\nThis app is currently running. Quit it first so all files "
             "can be removed cleanly."];
    }
    alert.informativeText = info;
    [alert addButtonWithTitle:@"Move to Trash"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    [self _performUninstallApp:app locations:locations];
}

// Move the selected paths to the Trash via NSWorkspace. Runs on the main
// thread (required by recycleURLs). On success, refresh the catalog so the
// app disappears from every pane.
- (void)_performUninstallApp:(AppInfo *)app
                   locations:(NSArray<MPUninstallLocation *> *)locations {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (MPUninstallLocation *loc in locations) {
        if (!loc.url) continue;
        if (![fm fileExistsAtPath:loc.url.path]) continue;
        [urls addObject:loc.url];
    }
    if (urls.count == 0) {
        [self _showUninstallAlertWithTitle:@"Nothing to remove"
                                      text:@"The selected items are no longer on disk."];
        return;
    }


    // Leftovers before the bundle so a running app is less likely to recreate
    // files we're about to delete (bundle is still in the list).
    NSArray<NSURL *> *sorted = [urls sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
        BOOL aIsApp = [[a pathExtension] caseInsensitiveCompare:@"app"] == NSOrderedSame;
        BOOL bIsApp = [[b pathExtension] caseInsensitiveCompare:@"app"] == NSOrderedSame;
        if (aIsApp == bIsApp) return NSOrderedSame;
        return aIsApp ? NSOrderedDescending : NSOrderedAscending;  // .app last
    }];

    __weak typeof(self) weakSelf = self;
    [[NSWorkspace sharedWorkspace] recycleURLs:sorted
                             completionHandler:^(NSDictionary<NSURL *, NSURL *> *newURLs,
                                                 NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (!self2) return;
            if (error) {
                NSString *msg = error.localizedDescription ?: @"Unknown error.";
                if (newURLs.count > 0) {
                    msg = [NSString stringWithFormat:
                        @"%lu of %lu items were moved to the Trash, but some could "
                         "not be removed:\n\n%@",
                        (unsigned long)newURLs.count, (unsigned long)sorted.count, msg];
                }
                [self2 _showUninstallAlertWithTitle:@"Uninstall incomplete" text:msg];
            }
            // Refresh even on partial success — removed items should vanish.
            [[AppCatalog sharedCatalog] rescan];
            if (self2->_sidebarSelection.kind == MPSidebarKindAppAnalyzer &&
                !self2->_settingsMode) {
                [self2 _rebuildAppAnalyzerRows];
            }
            if (!error) {
                [self2 _showUninstallAlertWithTitle:@"Moved to Trash"
                    text:[NSString stringWithFormat:
                        @"%@ and its selected data (%lu item%@) were moved to the Trash.",
                        app.displayName, (unsigned long)newURLs.count,
                        newURLs.count == 1 ? @"" : @"s"]];
            }
        });
    }];
}

- (void)_showUninstallAlertWithTitle:(NSString *)title text:(NSString *)text {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = title;
    alert.informativeText = text;
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

@end
