// SnippetStore.m — see SnippetStore.h.
#import "SnippetStore.h"

// Seed category defaults. The real runtime category list is derived from
// values present in saved snippets.
NSString *const MPSnippetCategoryTerminal  = @"Developer Tools";
NSString *const MPSnippetCategoryEmail     = @"Productivity";
NSString *const MPSnippetCategoryDeveloper = @"Developer Tools";
NSString *const MPSnippetCategoryText      = @"Other";

NSNotificationName const MPSnippetsDidChangeNotification =
    @"MPSnippetsDidChangeNotification";

// Storage location:
//   ~/Library/Application Support/Plint/
static NSURL *MPSnippetsStorageDirectoryURL(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *appSup = [fm URLForDirectory:NSApplicationSupportDirectory
                               inDomain:NSUserDomainMask
                      appropriateForURL:nil
                                 create:YES
                                  error:NULL];
    NSURL *dir = [appSup URLByAppendingPathComponent:@"Plint" isDirectory:YES];
    [fm createDirectoryAtURL:dir withIntermediateDirectories:YES
                  attributes:nil error:NULL];
    return dir;
}

NSURL *MPSnippetsFileURL(void) {
    return [MPSnippetsStorageDirectoryURL()
        URLByAppendingPathComponent:@"snippets.json" isDirectory:NO];
}

static NSString *MPTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

// Normalize one decoded JSON object into a validated snippet dict, or nil if it
// lacks a usable title/body.
static NSDictionary *MPNormalizeSnippetDict(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *d = (NSDictionary *)obj;

    id titleVal = d[@"title"], bodyVal = d[@"body"], catVal = d[@"category"];
    NSString *title = [titleVal isKindOfClass:[NSString class]] ? MPTrim(titleVal) : @"";
    NSString *body  = [bodyVal isKindOfClass:[NSString class]] ? bodyVal : @"";
    if (title.length == 0 || body.length == 0) return nil;

    NSString *cat = [catVal isKindOfClass:[NSString class]] ? MPTrim(catVal) : @"";
    if (cat.length == 0) cat = @"Other";
    BOOL pinned = [d[@"pinned"] isKindOfClass:[NSNumber class]] && [d[@"pinned"] boolValue];

    return @{ @"title": title, @"body": body, @"category": cat, @"pinned": @(pinned) };
}

// Decode the snippets JSON document (a top-level array of objects) into
// validated snippet dicts. Malformed entries are skipped, not fatal.
static NSArray<NSDictionary *> *MPParseSnippetsJSON(NSData *data) {
    if (data.length == 0) return @[];
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![root isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (id obj in (NSArray *)root) {
        NSDictionary *row = MPNormalizeSnippetDict(obj);
        if (row) [out addObject:row];
    }
    return out;
}

// Serialise snippet dicts to a pretty-printed JSON array.
static NSData *MPSnippetsToJSON(NSArray<NSDictionary *> *dicts) {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray arrayWithCapacity:dicts.count];
    for (NSDictionary *d in dicts) {
        NSDictionary *row = MPNormalizeSnippetDict(d);
        if (row) [rows addObject:row];
    }
    NSJSONWritingOptions opts = NSJSONWritingPrettyPrinted;
    if (@available(macOS 10.13, *)) opts |= NSJSONWritingWithoutEscapingSlashes;
    NSData *data = [NSJSONSerialization dataWithJSONObject:rows options:opts error:NULL];
    return data ?: [NSData data];
}

void MPSnippetsEnsureFileExists(void) {
    NSURL *url = MPSnippetsFileURL();
    NSFileManager *fm = NSFileManager.defaultManager;
    if ([fm fileExistsAtPath:url.path]) return;
    [MPSnippetsToJSON(@[]) writeToURL:url options:NSDataWritingAtomic error:NULL];
}

NSArray<NSString *> *MPSnippetAllCategories(void) {
    NSArray<MPSnippet *> *snips = [[MPSnippetStore sharedStore] snippets];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (MPSnippet *s in snips) {
        NSString *cat = MPTrim(s.category ?: @"");
        if (cat.length == 0) continue;
        if ([seen containsObject:cat]) continue;
        [seen addObject:cat];
        [out addObject:cat];
    }
    return out;
}

// The stored category string is already the display name.
NSString *MPSnippetCategoryDisplayName(NSString *category) {
    return category.length ? category : @"Other";
}

NSString *MPSnippetCategorySymbolName(NSString *category) {
    NSString *c = category.lowercaseString ?: @"";
    if ([c containsString:@"develop"])       return @"chevron.left.forwardslash.chevron.right";
    if ([c containsString:@"util"])          return @"wrench.and.screwdriver";
    if ([c containsString:@"product"])       return @"checklist";
    if ([c containsString:@"business"])      return @"briefcase";
    if ([c containsString:@"graphic"] ||
        [c containsString:@"design"])        return @"paintbrush";
    if ([c containsString:@"social"])        return @"bubble.left.and.bubble.right";
    if ([c containsString:@"music"] ||
        [c containsString:@"audio"])         return @"music.note";
    if ([c containsString:@"video"])         return @"film";
    if ([c containsString:@"photo"])         return @"photo";
    if ([c containsString:@"game"])          return @"gamecontroller";
    return @"doc.text";
}

#pragma mark - MPSnippet

@implementation MPSnippet

- (instancetype)init {
    if ((self = [super init])) {
        _title = @"";
        _body = @"";
        _category = MPSnippetCategoryText;
        _pinned = NO;
    }
    return self;
}

@end

#pragma mark - MPSnippetStore

@implementation MPSnippetStore {
    NSMutableArray<MPSnippet *> *_snippets;
}

+ (instancetype)sharedStore {
    static MPSnippetStore *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[MPSnippetStore alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        MPSnippetsEnsureFileExists();
        _snippets = [NSMutableArray array];
        [self _load];
    }
    return self;
}

- (void)reloadFromDisk {
    [self _load];
}

#pragma mark Persistence

- (void)_load {
    [_snippets removeAllObjects];
    NSData *data = [NSData dataWithContentsOfURL:MPSnippetsFileURL()];
    NSArray<NSDictionary *> *rows = MPParseSnippetsJSON(data);
    for (NSDictionary *row in rows) {
        MPSnippet *s = [[MPSnippet alloc] init];
        s.title = row[@"title"] ?: @"";
        s.body = row[@"body"] ?: @"";
        s.category = row[@"category"] ?: @"Other";
        s.pinned = [row[@"pinned"] boolValue];
        if (s.title.length && s.body.length) [_snippets addObject:s];
    }
}

- (void)_save {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray arrayWithCapacity:_snippets.count];
    for (MPSnippet *s in _snippets) {
        [rows addObject:@{
            @"title": s.title ?: @"",
            @"body": s.body ?: @"",
            @"category": s.category ?: @"Other",
            @"pinned": @(s.pinned),
        }];
    }
    NSData *data = MPSnippetsToJSON(rows);
    NSError *err = nil;
    if (![data writeToURL:MPSnippetsFileURL()
                  options:NSDataWritingAtomic
                    error:&err]) {
        NSLog(@"[Plint] snippets JSON write failed (%@): %@",
              MPSnippetsFileURL().path, err);
    }
}

- (void)_saveAndPost {
    [self _save];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:MPSnippetsDidChangeNotification object:self];
}

#pragma mark Queries

- (NSArray<MPSnippet *> *)_sorted:(NSArray<MPSnippet *> *)items {
    return [items sortedArrayWithOptions:NSSortStable
                         usingComparator:^NSComparisonResult(MPSnippet *a, MPSnippet *b) {
        if (a.pinned == b.pinned) return NSOrderedSame;
        return a.pinned ? NSOrderedAscending : NSOrderedDescending;
    }];
}

- (NSArray<MPSnippet *> *)snippets {
    return [self _sorted:_snippets];
}

- (NSArray<MPSnippet *> *)snippetsInCategory:(NSString *)category {
    if (!category.length || [category isEqualToString:@"all"]) {
        return [self snippets];
    }
    NSMutableArray<MPSnippet *> *out = [NSMutableArray array];
    for (MPSnippet *s in _snippets) {
        if ([s.category isEqualToString:category]) [out addObject:s];
    }
    return [self _sorted:out];
}

#pragma mark Mutations

- (MPSnippet *)addSnippetWithTitle:(NSString *)title
                              body:(NSString *)body
                          category:(NSString *)category {
    NSString *t = MPTrim(title ?: @"");
    NSString *b = MPTrim(body ?: @"");
    if (t.length == 0 || b.length == 0) return nil;

    // Titles are user-managed unique keys.
    for (MPSnippet *existing in _snippets) {
        if ([existing.title isEqualToString:t]) {
            existing.body = b;
            existing.category = category.length ? category : @"Other";
            [self _saveAndPost];
            return existing;
        }
    }

    MPSnippet *s = [[MPSnippet alloc] init];
    s.title = t;
    s.body = b;
    s.category = category.length ? category : @"Other";
    s.pinned = NO;
    [_snippets insertObject:s atIndex:0];
    [self _saveAndPost];
    return s;
}

- (void)removeSnippet:(MPSnippet *)snippet {
    if (!snippet) return;
    NSUInteger idx = [_snippets indexOfObjectIdenticalTo:snippet];
    if (idx == NSNotFound && snippet.title.length) {
        idx = [_snippets indexOfObjectPassingTest:
            ^BOOL(MPSnippet *s, NSUInteger __unused i, BOOL * __unused stop) {
            return [s.title isEqualToString:snippet.title];
        }];
    }
    if (idx == NSNotFound) return;
    [_snippets removeObjectAtIndex:idx];
    [self _saveAndPost];
}

- (void)setPinned:(BOOL)pinned forSnippet:(MPSnippet *)snippet {
    if (!snippet) return;
    MPSnippet *target = snippet;
    if (![_snippets containsObject:snippet] && snippet.title.length) {
        NSUInteger idx = [_snippets indexOfObjectPassingTest:
            ^BOOL(MPSnippet *s, NSUInteger __unused i, BOOL * __unused stop) {
            return [s.title isEqualToString:snippet.title];
        }];
        if (idx == NSNotFound) return;
        target = _snippets[idx];
    }
    if (target.pinned == pinned) return;
    target.pinned = pinned;
    [self _saveAndPost];
}

#pragma mark First-run seed

- (void)seedDefaultsIfFirstRun {
    // Deprecated on purpose: snippets are now fully user-managed in
    // snippets.json, no auto-seeding.
}

@end
