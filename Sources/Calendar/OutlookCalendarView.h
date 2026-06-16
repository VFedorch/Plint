// OutlookCalendarView.h — Outlook calendar preview for dock hover.
// Parses the CalendarWidgetExtension's store.json and renders today's
// meetings as a compact list with time, title, duration, and Join button.
// Falls back gracefully when store.json is absent or stale.
#pragma once
#import <Cocoa/Cocoa.h>

@interface OutlookCalendarView : NSView

@property (nonatomic, copy) void (^onClick)(void);
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onMinimize)(void);
@property (nonatomic, copy) void (^onMaximize)(void);
@property (nonatomic, copy) NSString *titleText;

+ (BOOL)hasCalendarData;

// Stop the store.json file watcher and drop the in-memory cache. Called
// when the Outlook preview is turned OFF so Plint stops monitoring the
// file. The next time the feature is enabled the cache reloads lazily.
+ (void)stopMonitoring;

// Caps the inner meetings list's scroll viewport. Pass 0 to disable.
- (void)setListMaxHeight:(CGFloat)maxH;

@end

