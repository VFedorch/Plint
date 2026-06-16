// MarqueeLabel — single-line text view that horizontally scrolls when the
// string is wider than the view's frame. When it fits, behaves as a static
// label. Runs its scroll timer in both NSDefaultRunLoopMode and
// NSEventTrackingRunLoopMode so it animates while an NSMenu is modal.
#pragma once

#import <Cocoa/Cocoa.h>

@interface MarqueeLabel : NSView

@property (nonatomic, copy)   NSString *stringValue;
@property (nonatomic, strong) NSFont   *font;
@property (nonatomic, strong) NSColor  *textColor;

// Pixels per second. Default 24.
@property (nonatomic) CGFloat scrollSpeed;
// Pixels of empty space between repeats. Default 40.
@property (nonatomic) CGFloat gap;
// Seconds to pause at the start position before scrolling. Default 1.2.
@property (nonatomic) NSTimeInterval initialPause;

@end
