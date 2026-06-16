// BrowserTabsRowView — replaces RowView when a browser window has 2+ tabs.
//
// Layout: traffic lights + header (active tab title) in a top row, then
// a vertical stack of TabRowView entries below. Window-level actions
// (close / minimize / maximize via the traffic lights) operate on the
// whole window, exactly like RowView.
#pragma once

#import <Cocoa/Cocoa.h>
#import "BrowserTabs.h"

@interface BrowserTabsRowView : NSView
@property (nonatomic, copy) NSString *titleText;

// Window-level actions (act on the underlying CGWindow).
@property (nonatomic, copy) void (^onClose)(void);
@property (nonatomic, copy) void (^onMinimize)(void);
@property (nonatomic, copy) void (^onMaximize)(void);

// Per-tab actions.
@property (nonatomic, copy) void (^onTabClick)(BrowserTab *tab);
@property (nonatomic, copy) void (^onTabClose)(BrowserTab *tab);
// "+" footer at the bottom of this row — opens a new tab in THIS window.
@property (nonatomic, copy) void (^onNewTab)(void);

- (void)setTabs:(NSArray<BrowserTab *> *)tabs;

// Caps the inner tab list's scroll viewport. Pass 0 to disable the cap
// (list grows to fit all tabs). The view subtracts its own header / footer
// chrome so the caller can pass the raw "max preview height" directly.
- (void)setListMaxHeight:(CGFloat)maxH;
@end
