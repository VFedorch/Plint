// MediaRemote.h — wrapper around the private MediaRemote.framework.
// Provides per-PID Now Playing info queries and command dispatch.
#pragma once

#import <Cocoa/Cocoa.h>

@interface MediaInfo : NSObject
@property (nonatomic) pid_t pid;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, strong) NSImage *artwork;
@property (nonatomic) NSTimeInterval duration;
@property (nonatomic) NSTimeInterval elapsed;
@property (nonatomic) BOOL playing;
@end

typedef NS_ENUM(NSInteger, MediaCommand) {
    MediaCmdPlay             = 0,
    MediaCmdPause            = 1,
    MediaCmdTogglePlayPause  = 2,
    MediaCmdNext             = 4,
    MediaCmdPrevious         = 5,
    MediaCmdSeek             = 25,  // pass position via seekPosition arg
};

// Synchronous query (uses dispatch_semaphore with short timeout, ~100ms).
// Returns nil unless the app at `pid` is the current Now Playing app AND
// publishes a non-empty title.
MediaInfo *MediaInfoForPID(pid_t pid);

// Dispatch a media command. Tries MRMediaRemoteSendCommandToApp first (per-app
// routing), falls back to MRMediaRemoteSendCommand, finally simulates a media
// key via CGEventPostToPid. `seekPosition` only used for MediaCmdSeek.
void MediaSendCommand(MediaCommand cmd, pid_t pid, double seekPosition);
