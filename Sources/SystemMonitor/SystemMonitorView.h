// SystemMonitorView.h — Activity Monitor replacement preview.
// Shows tabbed system metrics (CPU / RAM / Network / Battery)
// with sparklines, per-core bars, stacked breakdown, etc.
#pragma once
#import <Cocoa/Cocoa.h>

@interface SystemMonitorView : NSView

- (void)startUpdating;
- (void)stopUpdating;

@property (nonatomic, copy) void (^onClick)(void);

@end
