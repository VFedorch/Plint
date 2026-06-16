// AppCatalog — system-wide application enumeration via filesystem scan.
#pragma once

#import <Cocoa/Cocoa.h>

@interface AppInfo : NSObject
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *bundleID;   // nil for folders
@property (nonatomic, copy) NSURL    *url;        // file URL (.app bundle or folder)
@property (nonatomic, strong) NSImage *icon;      // lazy — populated on demand
@property (nonatomic) BOOL isFolder;
@property (nonatomic, copy) NSArray<AppInfo *> *children;  // apps inside folder, nil for apps
@property (nonatomic, copy) NSString *category;     // display string e.g. "Productivity"
@property (nonatomic, copy) NSDate   *lastUsedDate; // filesystem content-access date
@property (nonatomic, copy) NSString *displayNameLower;
@end

@interface AppCatalog : NSObject

+ (instancetype)sharedCatalog;

- (void)startScan;

// Re-scan /Applications and ~/Applications (e.g. after an app was removed).
- (void)rescan;

// Compare a cheap on-disk leaf-.app count to the last full scan; rescan only
// when the count changed (install/uninstall). Safe to call every launcher open.
- (void)refreshIfNeeded;

// Number of leaf .app bundles from the last successful scan (0 before first scan).
@property (atomic, readonly) NSInteger leafAppCount;

@property (atomic, readonly, copy) NSArray<AppInfo *> *apps;

@end

// Posted when the catalog finishes (or refreshes after FS change).
extern NSNotificationName const AppCatalogDidUpdateNotification;
