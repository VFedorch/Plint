// MediaControlView.h — Control-Center-style media widget.
// Replaces window thumbnails when the app is publishing Now Playing info.
#pragma once

#import <Cocoa/Cocoa.h>
#import "MediaRemote.h"

@interface MediaControlView : NSView

// Configure once per show. Captures `pid` and `info` for command dispatch.
- (void)configureWithInfo:(MediaInfo *)info;

// Generic click on the artwork area → caller raises the window.
@property (nonatomic, copy) void (^onArtworkClick)(void);

// Traffic-light buttons (× − +) above the widget.
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onMinimize)(void);
@property (nonatomic, copy) void (^onMaximize)(void);

@end
