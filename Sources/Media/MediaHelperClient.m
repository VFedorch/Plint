#import "MediaHelperClient.h"
#import "Foundation.h"

NSNotificationName const MediaHelperCacheDidUpdateNotification = @"MediaHelperCacheDidUpdate";

// Posts on main thread in kCFRunLoopCommonModes so observers fire while a
// modal NSMenu is being tracked.
static void PostCacheUpdate(NSString *bundle, MediaInfo *info) {
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
    if (bundle) userInfo[@"bundle"] = bundle;
    if (info)   userInfo[@"info"]   = info;
    CFRunLoopRef rl = CFRunLoopGetMain();
    CFRunLoopPerformBlock(rl, kCFRunLoopCommonModes, ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:MediaHelperCacheDidUpdateNotification
                          object:nil
                        userInfo:userInfo];
    });
    CFRunLoopWakeUp(rl);
}

@interface MediaHelperClient ()
@property (nonatomic, strong) NSTask     *task;
@property (nonatomic, strong) NSPipe     *stdinPipe;
@property (nonatomic, strong) NSPipe     *stdoutPipe;
@property (nonatomic, strong) NSPipe     *stderrPipe;
@property (nonatomic, strong) NSMutableData *stdoutBuf;
@property (nonatomic, strong) NSLock     *stateLock;
// Per-bundle cache. When a known media player loses focus to another player
// (e.g. Spotify → YouTube in Chrome), the helper stops fetching its state,
// but we keep the last-known snapshot here so the preview widget keeps
// showing it. Stale info is acceptable for display; commands always target
// the focused player anyway (MR limitation for unentitled callers).
@property (nonatomic, strong) NSMutableDictionary<NSString *, MediaInfo *> *cacheByBundle;
@property (nonatomic) NSTimeInterval     lastLaunchAt;
@property (nonatomic) NSInteger          relaunchAttempts;
@property (nonatomic) BOOL               shuttingDown;
@end

@implementation MediaHelperClient

+ (instancetype)sharedClient {
    static MediaHelperClient *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[MediaHelperClient alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _stdoutBuf     = [NSMutableData data];
        _stateLock     = [[NSLock alloc] init];
        _cacheByBundle = [NSMutableDictionary dictionary];
    }
    return self;
}

#pragma mark - Resource paths

- (NSString *)resourcePath:(NSString *)leaf {
    NSString *root = [NSBundle mainBundle].resourcePath;
    return [[root stringByAppendingPathComponent:@"MediaHelper"]
                  stringByAppendingPathComponent:leaf];
}

#pragma mark - Spawn

- (void)spawn {
    if (self.shuttingDown) return;
    if (self.task.isRunning) return;

    NSString *pl    = [self resourcePath:@"run.pl"];
    NSString *dylib = [self resourcePath:@"libMediaHelper.dylib"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:pl]) {
        return;
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:dylib]) {
        return;
    }

    self.stdoutBuf  = [NSMutableData data];
    self.stdinPipe  = [NSPipe pipe];
    self.stdoutPipe = [NSPipe pipe];
    self.stderrPipe = [NSPipe pipe];

    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/perl"];
    t.arguments     = @[ pl, dylib, @"loop" ];
    t.standardInput  = self.stdinPipe;
    t.standardOutput = self.stdoutPipe;
    t.standardError  = self.stderrPipe;

    __weak typeof(self) ws = self;
    t.terminationHandler = ^(NSTask *__unused task) {
        [ws handleTermination];
    };

    self.stdoutPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *d = h.availableData;
        if (d.length == 0) return;
        [ws ingestStdout:d];
    };
    self.stderrPipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        (void)[h availableData];
    };

    NSError *err = nil;
    if (![t launchAndReturnError:&err]) {
        return;
    }
    self.task         = t;
    self.lastLaunchAt = [NSDate date].timeIntervalSince1970;
}

- (void)handleTermination {
    [self.stateLock lock];
    [self.cacheByBundle removeAllObjects];
    [self.stateLock unlock];

    if (self.shuttingDown) return;

    NSTimeInterval lifetime = [NSDate date].timeIntervalSince1970 - self.lastLaunchAt;
    if (lifetime > 30.0) self.relaunchAttempts = 0;
    self.relaunchAttempts++;

    NSTimeInterval delay = MIN(10.0, 1.0 * pow(2.0, MIN(self.relaunchAttempts - 1, 4)));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self spawn]; });
}

#pragma mark - Stdout ingestion

- (void)ingestStdout:(NSData *)chunk {
    [self.stdoutBuf appendData:chunk];

    while (1) {
        const char *bytes = self.stdoutBuf.bytes;
        NSUInteger len = self.stdoutBuf.length;
        NSUInteger nl = NSNotFound;
        for (NSUInteger i = 0; i < len; i++) {
            if (bytes[i] == '\n') { nl = i; break; }
        }
        if (nl == NSNotFound) break;

        NSData *lineData = [self.stdoutBuf subdataWithRange:NSMakeRange(0, nl)];
        [self.stdoutBuf replaceBytesInRange:NSMakeRange(0, nl + 1) withBytes:NULL length:0];

        [self handleJSONLine:lineData];
    }
}

- (void)handleJSONLine:(NSData *)data {
    if (data.length == 0) return;
    NSError *err = nil;
    NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
    if (!obj || ![obj isKindOfClass:[NSDictionary class]]) {
        return;
    }
    NSString *event = obj[@"event"];
    if ([event isEqualToString:@"ready"]) {
        return;
    }
    if (![event isEqualToString:@"now-playing"]) return;

    NSString *bundle = obj[@"bundle"];
    if (!bundle.length) return;

    MediaInfo *mi = [[MediaInfo alloc] init];
    mi.pid      = [obj[@"pid"] intValue];
    mi.title    = obj[@"title"]  ?: @"";
    mi.artist   = obj[@"artist"] ?: @"";
    mi.album    = obj[@"album"]  ?: @"";
    mi.duration = [obj[@"duration"] doubleValue];
    mi.elapsed  = [obj[@"elapsed"]  doubleValue];
    mi.playing  = [obj[@"playing"]  boolValue];

    NSString *art64 = obj[@"artwork"];
    MediaInfo *existing = self.cacheByBundle[bundle];
    BOOL sameTrack = existing && [existing.title isEqualToString:mi.title] && [existing.artist isEqualToString:mi.artist];

    if (art64.length) {
        NSData *imgData = [[NSData alloc] initWithBase64EncodedString:art64 options:0];
        if (imgData) mi.artwork = [[NSImage alloc] initWithData:imgData];
    } else if (sameTrack && existing.artwork) {
        mi.artwork = existing.artwork;
    }

    [self.stateLock lock];
    self.cacheByBundle[bundle] = mi;

    if (self.cacheByBundle.count > 6) {
        for (NSString *key in [self.cacheByBundle allKeys]) {
            if (![key isEqualToString:bundle]) {
                [self.cacheByBundle removeObjectForKey:key];
                break;
            }
        }
    }

    [self.stateLock unlock];


    PostCacheUpdate(bundle, mi);
}

#pragma mark - Public API

- (MediaInfo *)infoForBundle:(NSString *)bundleID {
    if (!bundleID.length) return nil;
    if (!self.task.isRunning && !self.shuttingDown) [self spawn];
    [self.stateLock lock];
    MediaInfo *mi = self.cacheByBundle[bundleID];
    [self.stateLock unlock];
    return mi;
}

- (BOOL)sendCommand:(NSString *)line {
    if (!line.length) return NO;
    if (!self.task.isRunning && !self.shuttingDown) [self spawn];
    if (!self.task.isRunning) return NO;
    NSString *full = [line hasSuffix:@"\n"] ? line : [line stringByAppendingString:@"\n"];
    NSData *d = [full dataUsingEncoding:NSUTF8StringEncoding];
    @try {
        [self.stdinPipe.fileHandleForWriting writeData:d];
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

- (void)shutdown {
    self.shuttingDown = YES;
    if (self.task.isRunning) {
        [self sendCommand:@"quit"];
        [self.task waitUntilExit];
    }
    // Drop the readability handlers so the blocks (and pipe machinery) don't
    // outlive the subprocess.
    self.stdoutPipe.fileHandleForReading.readabilityHandler = nil;
    self.stderrPipe.fileHandleForReading.readabilityHandler = nil;
}

@end
