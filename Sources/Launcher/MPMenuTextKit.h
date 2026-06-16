#import <Cocoa/Cocoa.h>

// Shared text-input utilities for floating launcher panels that live inside the
// NSMenu modal tracking loop.

// NSTextView with explicit caret blinking that keeps ticking in event-tracking
// runloop modes (where AppKit's default insertion blink often stalls).
@interface MPMenuTextView : NSTextView
// Optional horizontal nudge for the insertion point (e.g. tiny spacing from
// the previous glyph in custom fields). Default: 0.
@property (nonatomic) CGFloat insertionPointXOffset;
@end

// Rebind a CGEventTap-sourced key event so it's addressed to the target window.
// Events with windowNumber=0 can't be reliably dispatched through responders.
NSEvent *MPRebindKeyEventForWindow(NSEvent *src, NSInteger windowNumber);

// Handle standard text editor command shortcuts against a live NSTextView.
// Supports: Command-A/C/X/V/Z and Shift-Command-Z (redo).
// Returns YES iff the shortcut was recognized and consumed.
BOOL MPHandleStandardEditorCommandShortcut(NSEvent *event, NSTextView *editor);
