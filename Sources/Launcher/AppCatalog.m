#import "AppCatalog.h"
#import "Foundation.h"

NSNotificationName const AppCatalogDidUpdateNotification = @"AppCatalogDidUpdate";

@implementation AppInfo

- (NSImage *)icon {
    if (_icon) return _icon;
    if (_url) {
        _icon = [[NSWorkspace sharedWorkspace] iconForFile:_url.path];
    }
    return _icon;
}

@end

@implementation AppCatalog {
    BOOL _started;
    NSInteger _leafAppCount;
}

+ (instancetype)sharedCatalog {
    static AppCatalog *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[AppCatalog alloc] init]; });
    return inst;
}

// Scan /Applications + ~/Applications synchronously on a background queue.
// NSMetadataQuery was unreliable here — it fires "did finish gathering"
// with partial Spotlight index results, then keeps updating, which races
// against the launcher's first open and leaves the UI showing 1 app
// instead of the full set. Filesystem scan is deterministic, ~30ms for
// typical app counts, and doesn't depend on Spotlight indexing state.
- (void)startScan {
    if (_started) return;
    _started = YES;
    [self rescan];
}

- (NSInteger)leafAppCount {
    @synchronized (self) { return _leafAppCount; }
}

- (void)refreshIfNeeded {
    NSInteger quick = [self _quickLeafAppCount];
    NSInteger cached = self.leafAppCount;
    if (cached > 0 && quick == cached) {
        return;
    }
    [self rescan];
}

- (void)rescan {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<AppInfo *> *list = [self _scanFilesystem];
        NSMutableArray *flat = [NSMutableArray array];
        [self _flatten:list into:flat];
        @synchronized (self) {
            self->_apps = [list copy];
            self->_leafAppCount = (NSInteger)flat.count;
        }
        // Schedule in common modes (NSDefault + NSEventTracking) so the
        // notification fires even if a menu is already open when the scan
        // finishes — dispatch_get_main_queue alone runs in default mode,
        // which is paused during NSMenu modal tracking.
        [[NSRunLoop mainRunLoop]
            performInModes:@[NSRunLoopCommonModes]
                     block:^{
            [[NSNotificationCenter defaultCenter]
                postNotificationName:AppCatalogDidUpdateNotification object:self];
        }];
    });
}

// Top-level entries are kept hierarchical — `.app` bundles at the root
// of /Applications surface as direct items; subdirectories (Utilities,
// Python 3.13, Zscaler, …) surface as `isFolder=YES` rows whose
// `children` is the apps living inside them (1 level deep). Drill-down
// happens in the UI.
- (NSArray<AppInfo *> *)_scanFilesystem {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *userApps = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    NSArray<NSString *> *roots = @[
        @"/Applications",
        @"/System/Applications",
        userApps,
    ];

    NSMutableArray<AppInfo *> *top = [NSMutableArray array];
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    int totalApps = 0;
    int totalFolders = 0;

    for (NSString *root in roots) {
        if (![fm fileExistsAtPath:root]) continue;
        [self _collectTopLevelOfRoot:root fileManager:fm
                                 out:top
                                seen:seenPaths
                            appCount:&totalApps
                         folderCount:&totalFolders];
    }

    [top sortUsingComparator:^NSComparisonResult(AppInfo *a, AppInfo *b) {
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];

    return top;
}

- (void)_collectTopLevelOfRoot:(NSString *)root
                   fileManager:(NSFileManager *)fm
                           out:(NSMutableArray<AppInfo *> *)out
                          seen:(NSMutableSet<NSString *> *)seen
                      appCount:(int *)appCount
                   folderCount:(int *)folderCount {
    NSError *err = nil;
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:&err];
    if (!entries) {
        return;
    }

    for (NSString *name in entries) {
        if ([name hasPrefix:@"."]) continue;
        NSString *full = [root stringByAppendingPathComponent:name];

        if ([name hasSuffix:@".app"]) {
            NSString *resolved = [full stringByResolvingSymlinksInPath] ?: full;
            if ([seen containsObject:resolved]) continue;
            [seen addObject:resolved];
            AppInfo *info = [self _makeAppInfo:full];
            if (info) {
                [out addObject:info];
                (*appCount)++;
            }
            continue;
        }

        // Plain directory — treat as a folder grouping if it contains
        // at least one .app one level down.
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:full isDirectory:&isDir] || !isDir) continue;

        NSArray<AppInfo *> *children = [self _scanFolderApps:full
                                               fileManager:fm
                                                      seen:seen];
        if (children.count == 0) continue;

        NSURL *folderURL = [NSURL fileURLWithPath:full];
        NSDate *folderCreated = nil;
        [folderURL getResourceValue:&folderCreated forKey:NSURLCreationDateKey error:nil];

        AppInfo *folder = [[AppInfo alloc] init];
        folder.displayName = name;
        folder.url = folderURL;
        folder.isFolder = YES;
        folder.children = children;
        folder.category = @"Folder";
        folder.lastUsedDate = folderCreated;
        [out addObject:folder];
        (*folderCount)++;
    }
}

// Single level — enumerate .app bundles directly inside `dir`, don't
// recurse into nested folders.
- (NSArray<AppInfo *> *)_scanFolderApps:(NSString *)dir
                            fileManager:(NSFileManager *)fm
                                   seen:(NSMutableSet<NSString *> *)seen {
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
    if (!entries) return @[];

    NSMutableArray<AppInfo *> *apps = [NSMutableArray array];
    for (NSString *name in entries) {
        if ([name hasPrefix:@"."]) continue;
        if (![name hasSuffix:@".app"]) continue;
        NSString *full = [dir stringByAppendingPathComponent:name];
        NSString *resolved = [full stringByResolvingSymlinksInPath] ?: full;
        if ([seen containsObject:resolved]) continue;
        [seen addObject:resolved];
        AppInfo *info = [self _makeAppInfo:full];
        if (info) [apps addObject:info];
    }
    [apps sortUsingComparator:^NSComparisonResult(AppInfo *a, AppInfo *b) {
        return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
    }];
    return apps;
}

// Always returns a usable AppInfo for an existing .app path — falls back to
// the filename when NSBundle can't parse the Info.plist (some installers,
// AppContainer wrappers, broken bundles).
- (AppInfo *)_makeAppInfo:(NSString *)path {
    NSString *display = nil;
    NSString *bundleID = nil;
    NSString *categoryRaw = nil;
    NSBundle *bundle = [NSBundle bundleWithPath:path];
    if (bundle) {
        NSDictionary *info = bundle.infoDictionary;
        display     = info[@"CFBundleDisplayName"];
        if (display.length == 0) display = info[@"CFBundleName"];
        bundleID    = bundle.bundleIdentifier;
        categoryRaw = info[@"LSApplicationCategoryType"];
    }
    if (display.length == 0) {
        display = [[path lastPathComponent] stringByDeletingPathExtension];
    }

    NSURL *url = [NSURL fileURLWithPath:path];

    AppInfo *appInfo = [[AppInfo alloc] init];
    appInfo.displayName = display;
    appInfo.displayNameLower = [display lowercaseString];
    appInfo.bundleID    = bundleID;
    appInfo.url         = url;
    appInfo.category    = [self _prettyCategory:categoryRaw];
    appInfo.lastUsedDate = [self _lastUsedDate:path];
    return appInfo;
}

// Convert Apple's "public.app-category.developer-tools" → "Developer Tools".
// Apps without LSApplicationCategoryType fall into "Other".
- (NSString *)_prettyCategory:(NSString *)raw {
    if (raw.length == 0) return @"Other";
    NSString *prefix = @"public.app-category.";
    NSString *suffix = [raw hasPrefix:prefix] ? [raw substringFromIndex:prefix.length] : raw;
    NSArray<NSString *> *parts = [suffix componentsSeparatedByString:@"-"];
    NSMutableArray<NSString *> *cap = [NSMutableArray array];
    for (NSString *w in parts) {
        if (w.length > 0) [cap addObject:[w capitalizedString]];
    }
    return cap.count > 0 ? [cap componentsJoinedByString:@" "] : @"Other";
}

- (NSDate *)_lastUsedDate:(NSString *)path {
    NSURL *url = [NSURL fileURLWithPath:path];
    NSDate *date = nil;
    [url getResourceValue:&date forKey:NSURLContentAccessDateKey error:nil];
    return date;
}

- (void)_flatten:(NSArray<AppInfo *> *)items into:(NSMutableArray<AppInfo *> *)out {
    for (AppInfo *item in items) {
        if (item.isFolder) {
            [self _flatten:item.children into:out];
        } else {
            [out addObject:item];
        }
    }
}

// Fast leaf-.app count using the same roots / de-dupe rules as a full scan,
// without building AppInfo objects. Used to detect install/uninstall.
- (NSInteger)_quickLeafAppCount {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *userApps = [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    NSArray<NSString *> *roots = @[@"/Applications", @"/System/Applications", userApps];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSInteger count = 0;

    for (NSString *root in roots) {
        if (![fm fileExistsAtPath:root]) continue;
        NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:NULL];
        for (NSString *name in entries) {
            if ([name hasPrefix:@"."]) continue;
            NSString *full = [root stringByAppendingPathComponent:name];
            if ([name hasSuffix:@".app"]) {
                NSString *resolved = [full stringByResolvingSymlinksInPath] ?: full;
                if ([seen containsObject:resolved]) continue;
                [seen addObject:resolved];
                count++;
                continue;
            }
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:full isDirectory:&isDir] || !isDir) continue;
            NSArray<NSString *> *inner = [fm contentsOfDirectoryAtPath:full error:NULL];
            for (NSString *innerName in inner) {
                if ([innerName hasPrefix:@"."] || ![innerName hasSuffix:@".app"]) continue;
                NSString *appPath = [full stringByAppendingPathComponent:innerName];
                NSString *resolved = [appPath stringByResolvingSymlinksInPath] ?: appPath;
                if ([seen containsObject:resolved]) continue;
                [seen addObject:resolved];
                count++;
            }
        }
    }
    return count;
}

@end
