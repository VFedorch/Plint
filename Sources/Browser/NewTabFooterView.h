// NewTabFooterView — "+ new tab" footer button shared by BrowserTabsRowView
// (multi-tab list) and RowView (single-tab thumbnail) for Chromium browsers.
//
// Visual: full-width list-item-style row with a centered "+" glyph, semi-
// transparent gray background that brightens on hover. No icon, no label —
// just the symbol.
#pragma once

#import <Cocoa/Cocoa.h>
#import "MPHoverRowView.h"

@interface NewTabFooterView : MPHoverRowView
@property (nonatomic, copy) void (^onClick)(void);
@end
