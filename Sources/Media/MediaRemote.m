// MediaRemote.m — thin wrapper over MediaHelperClient + per-app SB routing.
//
// Read path: MediaHelperClient (perl + MR private framework) gives us
// notifications and metadata. Cached per-bundle so widgets stay populated
// even when MR's "current player" switches to another app.
//
// Write path: NEVER route through MR — MR's SendCommand always hits the
// globally focused player, so clicking pause on Spotify's widget while
// YouTube is the active player pauses YouTube. Wrong app.
//
// Instead: ScriptingBridge to the specific bundle for known media apps
// (Spotify, Music). In-process Apple Events — ~10ms per call, no
// subprocess. Triggers TCC Automation prompt on first use per app; the
// user accepts once and it persists. Same pattern Tuneful uses; DockDoor's
// `appleScriptOnly` mode is the heavier osascript variant of this.
//
// Apps without rich AppleScript (Podcasts, Chrome video) fall back to MR
// global — they may end up controlling the wrong player but those aren't
// in the "known media bundles" list anyway, so the widget isn't shown.
#import "MediaRemote.h"
#import "MediaHelperClient.h"
#import "Foundation.h"
#import <ScriptingBridge/ScriptingBridge.h>

@implementation MediaInfo
@end

// Widget is shown only for dedicated media-player apps. Anything else
// (Chrome with YouTube, Firefox, Slack with embedded videos, etc.) gets
// the regular window-thumbnail preview. Add bundles here to enable more.
static BOOL IsKnownMediaPlayer(NSString *bundle) {
    static NSSet<NSString *> *known = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        known = [NSSet setWithArray:@[
            @"com.spotify.client",
            @"com.apple.Music",
            @"com.apple.iTunes",
            @"com.apple.Podcasts",
        ]];
    });
    return [known containsObject:bundle];
}

// Subset of `IsKnownMediaPlayer` that exposes a rich AppleScript surface
// (`playerState`, `play`/`pause`/`playpause`/`nextTrack`/`previousTrack`
// + `playerPosition`). Used both for the SB liveness overlay in
// `MediaInfoForPID` and for the SB write path in `MediaSendCommand`.
// Podcasts is intentionally excluded — it lacks these methods and falls
// back to the MR helper.
static BOOL IsSBControllableMediaPlayer(NSString *bundle) {
    return [bundle isEqualToString:@"com.spotify.client"] ||
           [bundle isEqualToString:@"com.apple.Music"]    ||
           [bundle isEqualToString:@"com.apple.iTunes"];
}

// Queries the target app directly via ScriptingBridge for its real-time
// playback state. The MR-helper cache is unreliable for this single field:
// MR only reports state for whichever bundle is the "focused player", so
// when Chrome plays YouTube while Spotify also plays in parallel, MR's
// cached Spotify entry can be stale for arbitrary periods.
//
// Spotify and Music both expose `playerState` (`EPlS`) with four-char-code
// values; `playing` is `'kPSP'` (0x6B505350). Anything else is treated as
// not-playing.
static BOOL IsActuallyPlayingViaSB(NSString *bundle) {
    if (!bundle.length) return NO;
    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundle];
    if (!app || !app.isRunning) return NO;
    @try {
        id state = [app valueForKey:@"playerState"];
        if ([state isKindOfClass:[NSNumber class]]) {
            uint32_t code = ((NSNumber *)state).unsignedIntValue;
            return code == 'kPSP';
        }
    } @catch (NSException *e) {
    }
    return NO;
}

MediaInfo *MediaInfoForPID(pid_t pid) {
    if (pid <= 0) return nil;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bundle = app.bundleIdentifier;
    if (!IsKnownMediaPlayer(bundle)) return nil;
    MediaInfo *mi = [[MediaHelperClient sharedClient] infoForBundle:bundle];
    if (!mi) return nil;

    // Overlay the real playback state — MR's cached `playing` lies about
    // non-focused bundles. SB read is ~5ms.
    if (IsSBControllableMediaPlayer(bundle)) {
        BOOL live = IsActuallyPlayingViaSB(bundle);
        if (mi.playing != live) {
            mi.playing = live;
        }
    }
    return mi;
}

static NSString *VerbForCommand(MediaCommand cmd, double seekPosition) {
    switch (cmd) {
        case MediaCmdPlay:            return @"play";
        case MediaCmdPause:           return @"pause";
        case MediaCmdTogglePlayPause: return @"toggle";
        case MediaCmdNext:            return @"next";
        case MediaCmdPrevious:        return @"prev";
        case MediaCmdSeek:            return [NSString stringWithFormat:@"seek %.3f", seekPosition];
    }
    return nil;
}

// Per-app routing via ScriptingBridge. Returns YES if the command was
// dispatched (regardless of whether the target app eventually honored it).
// Methods used are the standard sdef-defined ones for both Spotify and
// the macOS Music app: play / pause / playpause / nextTrack / previousTrack,
// plus the `playerPosition` property for seek.
static BOOL SendViaScriptingBridge(NSString *bundleID, MediaCommand cmd, double seekPos) {
    if (!bundleID.length) return NO;
    SBApplication *app = [SBApplication applicationWithBundleIdentifier:bundleID];
    if (!app || !app.isRunning) return NO;

    if (cmd == MediaCmdSeek) {
        @try {
            [app setValue:@(seekPos) forKey:@"playerPosition"];
        } @catch (NSException *e) {
            return NO;
        }
        NSError *err = app.lastError;
        if (err) {
            return NO;
        }
        return YES;
    }

    SEL action = NULL;
    switch (cmd) {
        case MediaCmdPlay:            action = @selector(play); break;
        case MediaCmdPause:           action = @selector(pause); break;
        case MediaCmdTogglePlayPause: action = @selector(playpause); break;
        case MediaCmdNext:            action = @selector(nextTrack); break;
        case MediaCmdPrevious:        action = @selector(previousTrack); break;
        default: return NO;
    }
    if (!action || ![app respondsToSelector:action]) {
        return NO;
    }

    #pragma clang diagnostic push
    #pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    @try {
        [app performSelector:action];
    } @catch (NSException *e) {
        return NO;
    }
    #pragma clang diagnostic pop

    NSError *err = app.lastError;
    if (err) {
        return NO;
    }
    return YES;
}

// Routing decision: known per-app bundles → ScriptingBridge.
// Anything else → MR helper (global focused player). The fallback path is
// best-effort — for non-known bundles we don't show the widget anyway, so
// commands shouldn't fire there in normal operation.
void MediaSendCommand(MediaCommand cmd, pid_t pid, double seekPosition) {
    NSRunningApplication *runningApp =
        [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSString *bundle = runningApp.bundleIdentifier;

    BOOL handledBySB = NO;
    if (IsSBControllableMediaPlayer(bundle)) {
        handledBySB = SendViaScriptingBridge(bundle, cmd, seekPosition);
    }
    if (handledBySB) return;

    // Fallback: MR helper. Targets the focused player — may land on the
    // wrong app. Used only when SB path is unavailable (Podcasts, denied
    // Automation TCC, etc.).
    NSString *verb = VerbForCommand(cmd, seekPosition);
    if (!verb) {
        return;
    }
    [[MediaHelperClient sharedClient] sendCommand:verb];
}
