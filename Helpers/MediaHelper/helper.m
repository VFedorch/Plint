// helper.m — compiled to libMediaHelper.dylib.
//
// Loaded into /usr/bin/perl via DynaLoader (see run.pl). perl is an Apple-
// signed platform binary, so MediaRemote private-API entitlement check
// passes — even on macOS 14.4+ where unentitled processes get nil/0 back.
//
// SINGLE-PLAYER MODEL
// ───────────────────
// We track ONLY the currently focused Now Playing app. macOS 26 has no
// reliable per-app routing for unentitled callers (SendCommandToApp
// SIGSEGVs, the bundle hint in SendCommand's options is ignored), so a
// multi-player widget would only be eye-candy with broken controls.
//
// Flow:
//   • Subscribe to relevant kMRMediaRemoteNowPlaying* notifications.
//   • Each notif carries an MRClient (bundle/pid) and IsPlaying state.
//   • Notif payload (MRPlaybackQueue.contentItems) does NOT include artwork
//     on macOS 26 for unentitled callers — we ignore it and instead call
//     MRMediaRemoteGetNowPlayingInfo() in a 100ms-debounced batch, which
//     returns the full focused-app dict with title/artist/album/artwork.
//   • App switches naturally — the next notif carries the new bundle.
//
// Exports:
//   void bootstrap(void)            — dlopen MediaRemote + symbol resolution.
//   void loop(void)                 — subscribe + stdin command reader + run loop.
//   int  cmd_dispatch(const char *) — single command parse/dispatch.
//   void cmd_loop(void)             — stdin-only mode (no streaming).
//
// IPC (stdout, NDJSON):
//   {"event":"ready"}
//   {"event":"now-playing","bundle":"...","appName":"...","pid":N,
//    "title":"...","artist":"...","album":"...","duration":N,"elapsed":N,
//    "rate":N,"playing":bool,"artwork":"<b64>","artworkMime":"...","ts":N}
//   {"event":"app-gone"}            — fired when MR loses the active player.
//
// Commands (stdin, one per line):
//   play | pause | toggle | next | prev | stop
//   seek <seconds>
//   quit

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <stdio.h>
#import <string.h>

#pragma mark - Symbol table

typedef void    (*MRRegisterForNotificationsFn)(dispatch_queue_t);
typedef void    (*MRGetNowPlayingInfoFn)(dispatch_queue_t, void(^)(CFDictionaryRef));
typedef void    (*MRGetNowPlayingApplicationPIDFn)(dispatch_queue_t, void(^)(int));
typedef Boolean (*MRSendCommandFn)(int, NSDictionary *);
typedef void    (*MRSetElapsedTimeFn)(double);

static MRRegisterForNotificationsFn      gRegister    = NULL;
static MRGetNowPlayingInfoFn             gGetInfo     = NULL;
static MRGetNowPlayingApplicationPIDFn   gGetPID      = NULL;
static MRSendCommandFn                   gSendCmd     = NULL;
static MRSetElapsedTimeFn                gSetElapsed  = NULL;
static BOOL gBootstrapped = NO;


#pragma mark - JSON emit

static void EmitJSON(NSDictionary *obj) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:obj options:0 error:&err];
    if (!data) { return; }
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

#pragma mark - State (single current player)

// Accumulating state for the current Now Playing app. Reset on bundle change.
static NSMutableDictionary *gCurrent = nil;
static dispatch_queue_t    gWorkQ    = NULL;
static dispatch_source_t   gDebounce = NULL;

// Forward decl.
int cmd_dispatch(const char *line);

#pragma mark - Bootstrap

void bootstrap(void) {
    if (gBootstrapped) return;
    void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!h) { return; }

    gRegister    = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
    gGetInfo     = dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
    gGetPID      = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
    gSendCmd     = dlsym(h, "MRMediaRemoteSendCommand");
    gSetElapsed  = dlsym(h, "MRMediaRemoteSetElapsedTime");


    gCurrent = [NSMutableDictionary dictionary];
    gWorkQ   = dispatch_queue_create("media.helper.work", DISPATCH_QUEUE_SERIAL);
    gBootstrapped = YES;
}

#pragma mark - Notification → snapshot

static void MergeInfo(NSMutableDictionary *into, NSDictionary *npi) {
    NSString *title  = npi[@"kMRMediaRemoteNowPlayingInfoTitle"];
    NSString *artist = npi[@"kMRMediaRemoteNowPlayingInfoArtist"];
    NSString *album  = npi[@"kMRMediaRemoteNowPlayingInfoAlbum"];
    NSNumber *dur    = npi[@"kMRMediaRemoteNowPlayingInfoDuration"];
    NSNumber *elap   = npi[@"kMRMediaRemoteNowPlayingInfoElapsedTime"];
    NSNumber *rate   = npi[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
    NSData   *art    = npi[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    NSString *mime   = npi[@"kMRMediaRemoteNowPlayingInfoArtworkMIMEType"];

    if (title.length)  into[@"title"]    = title;
    if (artist.length) into[@"artist"]   = artist;
    if (album.length)  into[@"album"]    = album;
    if (dur)           into[@"duration"] = dur;
    if (elap)          into[@"elapsed"]  = elap;
    if (rate)          into[@"rate"]     = rate;
    if (art.length) {
        into[@"artwork"] = [art base64EncodedStringWithOptions:0];
        if (mime.length) into[@"artworkMime"] = mime;
    }
}

static void EmitSnapshot(void) {
    if (![gCurrent[@"bundle"] length] || ![gCurrent[@"title"] length]) return;
    NSMutableDictionary *out = [gCurrent mutableCopy];
    out[@"event"] = @"now-playing";
    out[@"ts"]    = @([[NSDate date] timeIntervalSince1970]);
    EmitJSON(out);
}

// Single source of truth: gGetPID + gGetInfo. Notifications are only used
// as wake-up triggers — all metadata, identity AND playing state derive
// from these two MR calls. Debounced 100ms so a burst of notifs collapses
// into one fetch.
static void FetchAndEmit(void) {
    if (!gGetInfo || !gGetPID) return;
    dispatch_queue_t cb = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);

    __block int pid = 0;
    dispatch_semaphore_t sp = dispatch_semaphore_create(0);
    gGetPID(cb, ^(int p) { pid = p; dispatch_semaphore_signal(sp); });
    dispatch_semaphore_wait(sp, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC));

    NSRunningApplication *app = pid > 0
        ? [NSRunningApplication runningApplicationWithProcessIdentifier:pid]
        : nil;
    NSString *bundle  = app.bundleIdentifier;
    NSString *appName = app.localizedName;

    gGetInfo(cb, ^(CFDictionaryRef d) {
        NSDictionary *info = d ? [(__bridge NSDictionary *)d copy] : nil;
        dispatch_async(gWorkQ, ^{
            // Bundle change → drop stale state.
            NSString *prevBundle = gCurrent[@"bundle"];
            if (bundle.length && prevBundle.length && ![prevBundle isEqualToString:bundle]) {
                [gCurrent removeAllObjects];
            }
            if (bundle.length)  gCurrent[@"bundle"]  = bundle;
            if (appName.length) gCurrent[@"appName"] = appName;
            if (pid > 0)        gCurrent[@"pid"]     = @(pid);

            if (info.count) {
                // Title change → drop stale artwork before merge.
                NSString *newTitle = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
                NSString *oldTitle = gCurrent[@"title"];
                if (newTitle.length && oldTitle.length && ![newTitle isEqualToString:oldTitle]) {
                    [gCurrent removeObjectForKey:@"artwork"];
                    [gCurrent removeObjectForKey:@"artworkMime"];
                }
                MergeInfo(gCurrent, info);
                // Playing state derived from playback rate (no separate
                // gGetIsPlaying call needed).
                NSNumber *rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
                gCurrent[@"playing"] = @(rate.doubleValue > 0.01);
            }

            EmitSnapshot();
        });
    });
}

static void ScheduleFetch(void) {
    dispatch_source_set_timer(gDebounce,
        dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC),
        DISPATCH_TIME_FOREVER, 10 * NSEC_PER_MSEC);
}

// Notifications are wake-up triggers only — all data comes from FetchAndEmit.
static void HandleNotification(NSNotification *__unused note) {
    ScheduleFetch();
}

#pragma mark - Loop

void loop(void) {
    bootstrap();
    if (!gRegister) { return; }

    gRegister(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));

    // Debounce timer — coalesces burst notifs into a single fetch + emit.
    gDebounce = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, gWorkQ);
    dispatch_source_set_event_handler(gDebounce, ^{ FetchAndEmit(); });
    dispatch_source_set_timer(gDebounce, DISPATCH_TIME_FOREVER, DISPATCH_TIME_FOREVER, 0);
    dispatch_resume(gDebounce);

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSArray<NSString *> *names = @[
        @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        @"kMRMediaRemoteNowPlayingPlaybackQueueChangedNotification",
    ];
    for (NSString *n in names) {
        [nc addObserverForName:n object:nil queue:nil
                    usingBlock:^(NSNotification *note) { HandleNotification(note); }];
    }

    // Stdin reader in parallel with the run loop so commands work
    // concurrently with notification streaming.
    dispatch_queue_t stdinQ = dispatch_queue_create("media.helper.stdin", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t stdinSrc = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ,
                                                        STDIN_FILENO, 0, stdinQ);
    __block NSMutableData *stdinBuf = [NSMutableData data];
    dispatch_source_set_event_handler(stdinSrc, ^{
        char chunk[512];
        ssize_t n = read(STDIN_FILENO, chunk, sizeof(chunk));
        if (n <= 0) { dispatch_source_cancel(stdinSrc); return; }
        [stdinBuf appendBytes:chunk length:n];
        while (1) {
            const char *bytes = stdinBuf.bytes;
            NSUInteger len = stdinBuf.length;
            NSUInteger nl = NSNotFound;
            for (NSUInteger i = 0; i < len; i++) if (bytes[i] == '\n') { nl = i; break; }
            if (nl == NSNotFound) break;
            NSString *line = [[NSString alloc] initWithBytes:bytes length:nl
                                                    encoding:NSUTF8StringEncoding];
            [stdinBuf replaceBytesInRange:NSMakeRange(0, nl + 1) withBytes:NULL length:0];
            if (line.length) cmd_dispatch(line.UTF8String);
        }
    });
    dispatch_resume(stdinSrc);

    EmitJSON(@{@"event": @"ready"});
    // Pull initial state synchronously via the same fetch path.
    dispatch_async(gWorkQ, ^{ FetchAndEmit(); });
    [[NSRunLoop currentRunLoop] run];
}

#pragma mark - Commands

int cmd_dispatch(const char *line) {
    bootstrap();
    NSString *s = [[NSString stringWithUTF8String:line ?: ""]
                   stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!s.length) return 0;

    NSArray<NSString *> *parts = [s componentsSeparatedByString:@" "];
    NSString *verb = parts[0];

    if ([verb isEqualToString:@"quit"]) { exit(0); }

    int code = -1;
    NSDictionary *opts = @{};

    if      ([verb isEqualToString:@"play"])   code = 0;
    else if ([verb isEqualToString:@"pause"])  code = 1;
    else if ([verb isEqualToString:@"toggle"]) code = 2;
    else if ([verb isEqualToString:@"stop"])   code = 3;
    else if ([verb isEqualToString:@"next"])   code = 4;
    else if ([verb isEqualToString:@"prev"])   code = 5;
    else if ([verb isEqualToString:@"seek"] && parts.count >= 2) {
        double pos = parts[1].doubleValue;
        if (gSetElapsed) {
            dispatch_async(gWorkQ, ^{ @try { gSetElapsed(pos); } @catch (id e) {} });
            return 1;
        }
        code = 25;
        opts = @{@"kMRMediaRemoteOptionPlaybackPosition": @(pos)};
    }

    if (code < 0) { return 0; }

    int           cmdCode = code;
    NSDictionary *cmdOpts = [opts copy];
    dispatch_async(gWorkQ, ^{
        @try {
            if (gSendCmd) {
                gSendCmd(cmdCode, cmdOpts);
            }
        } @catch (NSException *e) {
        }
    });
    return 1;
}

void cmd_loop(void) {
    bootstrap();
    char buf[1024];
    while (fgets(buf, sizeof(buf), stdin)) cmd_dispatch(buf);
}
