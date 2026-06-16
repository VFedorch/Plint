#import "Favorites.h"

NSNotificationName const MPFavoritesDidChangeNotification = @"MPFavoritesDidChange";

static NSString *const kDefaultsKey = @"MPLauncherFavorites";

@implementation MPFavoritesStore {
    NSMutableArray<NSString *> *_ids;
    NSMutableSet<NSString *>   *_idSet;
}

+ (instancetype)sharedStore {
    static MPFavoritesStore *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[self alloc] init]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSArray *stored = [[NSUserDefaults standardUserDefaults] stringArrayForKey:kDefaultsKey];
        _ids = stored ? [stored mutableCopy] : [NSMutableArray array];
        _idSet = [NSMutableSet setWithArray:_ids];
    }
    return self;
}

- (NSArray<NSString *> *)bundleIDs { return [_ids copy]; }

- (BOOL)isFavorite:(NSString *)bundleID {
    if (!bundleID.length) return NO;
    return [_idSet containsObject:bundleID];
}

- (void)addFavorite:(NSString *)bundleID {
    if (!bundleID.length || [_idSet containsObject:bundleID]) return;
    [_ids addObject:bundleID];
    [_idSet addObject:bundleID];
    [self _persistAndNotify];
}

- (void)removeFavorite:(NSString *)bundleID {
    if (!bundleID.length) return;
    NSUInteger idx = [_ids indexOfObject:bundleID];
    if (idx == NSNotFound) return;
    [_ids removeObjectAtIndex:idx];
    [_idSet removeObject:bundleID];
    [self _persistAndNotify];
}

- (void)toggleFavorite:(NSString *)bundleID {
    if (!bundleID.length) return;
    if ([_idSet containsObject:bundleID]) [self removeFavorite:bundleID];
    else                                [self addFavorite:bundleID];
}

- (void)replaceAllWithBundleIDs:(NSArray<NSString *> *)newIDs {
    _ids = [newIDs mutableCopy];
    _idSet = [NSMutableSet setWithArray:_ids];
    [self _persistAndNotify];
}

- (void)_persistAndNotify {
    [[NSUserDefaults standardUserDefaults] setObject:[_ids copy] forKey:kDefaultsKey];
    // Common modes so NSMenu modal observers fire.
    CFRunLoopRef rl = CFRunLoopGetMain();
    CFRunLoopPerformBlock(rl, kCFRunLoopCommonModes, ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:MPFavoritesDidChangeNotification object:self];
    });
    CFRunLoopWakeUp(rl);
}

@end
