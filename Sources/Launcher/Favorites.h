// Favorites.h — user-curated app pinning.
//
// Backed by NSUserDefaults (single string-array key). Keys are bundle IDs
// for stability across path moves and reinstalls. Apps without a bundle ID
// (rare) aren't favoritable.
//
// Order in the array == display order in the Favorites view (drag-reorder
// rewrites the array). Stale entries (uninstalled apps) are kept in
// defaults but skipped during rendering so reinstall restores the pin.
//
// MPFavoritesDidChangeNotification fires on every mutation so observers
// can refresh their UI. Posted on main thread in kCFRunLoopCommonModes so
// it reaches NSMenu modal observers.
#pragma once

#import <Cocoa/Cocoa.h>

extern NSNotificationName const MPFavoritesDidChangeNotification;

@interface MPFavoritesStore : NSObject

+ (instancetype)sharedStore;

// Ordered list of bundle IDs the user has favorited. Returns a defensive copy.
@property (nonatomic, readonly, copy) NSArray<NSString *> *bundleIDs;

- (BOOL)isFavorite:(NSString *)bundleID;

// Adds at end if not already present.
- (void)addFavorite:(NSString *)bundleID;
- (void)removeFavorite:(NSString *)bundleID;
- (void)toggleFavorite:(NSString *)bundleID;

// Replace the entire favorites list atomically. One persist + one notify.
- (void)replaceAllWithBundleIDs:(NSArray<NSString *> *)newIDs;

@end
