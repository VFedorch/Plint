// MediaHelperClient.h — singleton owning the perl-hosted MediaRemote helper.
//
// Single-player model: we track ONE Now Playing app at a time. The helper
// streams snapshots over stdout; we keep the latest and expose lookups
// keyed by bundle ID so callers can ask "is this hovered app the current
// Now Playing one?".
//
// Lifecycle:
//   - [MediaHelperClient sharedClient] spawns lazily on first call.
//   - On crash → respawn with exponential backoff (1s → 3s → 10s, capped).
//   - On NSApplicationWillTerminate → graceful quit via stdin + SIGTERM.
#pragma once

#import <Cocoa/Cocoa.h>
#import "MediaRemote.h"

// Posted on the main run loop in kCFRunLoopCommonModes whenever the
// current player snapshot changes (new track, play/pause flip, app-gone).
// userInfo:
//   @"bundle" (NSString)     — current bundle, or nil when cleared
//   @"info"   (MediaInfo *)  — latest snapshot, or nil when cleared
extern NSNotificationName const MediaHelperCacheDidUpdateNotification;

@interface MediaHelperClient : NSObject

+ (instancetype)sharedClient;

// Returns the cached MediaInfo iff `bundleID` matches the currently
// Now Playing app. Otherwise nil — hovered apps that aren't the current
// player just don't get a media widget.
- (MediaInfo *)infoForBundle:(NSString *)bundleID;

// Writes "<verb> [args]\n" to the helper's stdin. Returns NO if helper
// not running. Commands always target the focused Now Playing player —
// per-app routing is not supported on macOS 26 for unentitled apps.
- (BOOL)sendCommand:(NSString *)line;

// Synchronously terminate the helper. Called from applicationWillTerminate:.
- (void)shutdown;

@end
