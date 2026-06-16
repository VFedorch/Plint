// AppAnalyzerRowView.h — App Analyzer pane model (one on-disk location) +
// the expandable per-app row. The pane shows how much space each app uses;
// the low-level types are still named "Uninstall" because removing the app
// and its files (the bonus action) is what they ultimately drive.
#import <Cocoa/Cocoa.h>
#import "AppCatalog.h"
#import "MPHoverRowView.h"

#pragma mark - MPUninstallLocation (model)

// One on-disk location associated with an app (the bundle itself or a
// `~/Library/...` leftover). `locked` entries (the .app bundle) can't be
// unchecked. Sizes are computed lazily off the main thread.
@interface MPUninstallLocation : NSObject
@property (nonatomic, copy) NSURL *url;
@property (nonatomic, copy) NSString *displayPath;  // ~-abbreviated
@property (nonatomic) unsigned long long sizeBytes;
@property (nonatomic) BOOL locked;                  // the .app bundle
@property (nonatomic) BOOL selected;                // checkbox state
@end

#pragma mark - MPUninstallCache (session)

// Persists uninstall size/location probes across launcher opens. Invalidated
// when AppCatalog's leaf-app count changes (install/uninstall).
@interface MPUninstallCache : NSObject
+ (instancetype)shared;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *sizesByAppPath;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<MPUninstallLocation *> *> *locsByAppPath;
@property (nonatomic) NSInteger catalogLeafCount;
- (void)noteCatalogLeafCount:(NSInteger)count;
- (BOOL)hasCompleteSizesForApps:(NSArray<AppInfo *> *)apps;
- (void)invalidateAll;
@end

#pragma mark - MPUninstallRow

// One app in the Uninstall list. Collapsed: icon + name + bundle id + total
// size + chevron. Expanded (inline disclosure): a checkbox list of the app's
// on-disk locations plus a summary + Cancel / Uninstall action bar.
//
@interface MPUninstallRow : MPHoverRowView
@property (nonatomic, strong) AppInfo *app;
@property (nonatomic) BOOL expanded;
@property (nonatomic, copy) void (^onToggleExpand)(void);
@property (nonatomic, copy) void (^onUninstall)(NSArray<MPUninstallLocation *> *selected);
- (instancetype)initWithApp:(AppInfo *)app;
- (void)setLocations:(NSArray<MPUninstallLocation *> *)locs totalBytes:(unsigned long long)total;
@end
