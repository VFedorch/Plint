// DockerContainerView.h — Docker containers preview for dock hover.
// Runs `docker ps` to list running containers with name, image, ports,
// and uptime. Falls back to regular window preview when no containers
// are running.
#pragma once
#import <Cocoa/Cocoa.h>

@interface DockerContainerView : NSView

@property (nonatomic, copy) void (^onClick)(void);
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onMinimize)(void);
@property (nonatomic, copy) void (^onMaximize)(void);
@property (nonatomic, copy) NSString *titleText;

+ (BOOL)hasContainerData;

// Caps the inner container list's scroll viewport. Pass 0 to disable.
- (void)setListMaxHeight:(CGFloat)maxH;

@end
