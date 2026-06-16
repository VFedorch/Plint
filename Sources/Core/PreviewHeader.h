// PreviewHeader.h — Reusable traffic-light header for all preview types.
// Provides close/minimize/maximize buttons + title label in a single row.
// Every preview (thumbnail, browser tabs, media, calendar) embeds this
// instead of rolling its own traffic-light code.
#pragma once
#import <Cocoa/Cocoa.h>

@interface PreviewHeader : NSView

@property (nonatomic, copy) NSString *titleText;

@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onMinimize)(void);
@property (nonatomic, copy) void (^onMaximize)(void);

@end
