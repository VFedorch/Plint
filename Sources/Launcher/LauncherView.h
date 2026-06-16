// LauncherView — NSMenuItem.view body of the launcher panel.
//
// Layout: NSSearchField + scrollable NSTableView. Each row shows an app
// icon + display name. Keyboard nav: ↑/↓ select, Enter launches, Esc
// dismisses the menu, typing focuses the search field.
//
// The view explicitly takes over keyDown handling because NSMenu's modal
// tracking loop would otherwise eat all keystrokes for menu navigation.
#pragma once

#import <Cocoa/Cocoa.h>

@interface LauncherView : NSView

// Designated initializer. `height` is the desired launcher height in
// points; the host computes it as `anchorScreen.visibleFrame.height * 0.5`
// (= the max preview height). Pass 0 to use the built-in fallback.
// `-init` is equivalent to `-initWithHeight:0`.
- (instancetype)initWithHeight:(CGFloat)height;

// Called on row activation (Enter / double-click). Receiver should
// dismiss the enclosing NSMenu and launch the chosen app.
@property (nonatomic, copy) void (^onActivate)(NSURL *appURL);
// Called when the user presses Esc — view forwards intent to dismiss.
@property (nonatomic, copy) void (^onDismiss)(void);
// Called when the user asks to create a new snippet ("+ Add new" in the
// Snippets pane). The host floats the snippet-composer panel over the menu
// (a working text form can't live inside the modal NSMenu — see
// MPSnippetComposerPanel). nil = no host wired (falls back to opening the
// TOML file in Finder).
@property (nonatomic, copy) void (^onRequestNewSnippet)(void);

// Applies a search query from the floating search panel. Filters the active
// source's rows in place. Passing an empty/nil string clears the filter.
- (void)applySearchQuery:(NSString *)query;

// Click routed from HoverController's CGEventTap (clicks don't reach the view
// normally during modal NSMenu tracking). Point is in screen Cocoa coords.
// Returns YES if the launcher consumed it (e.g. the click hit the open
// category list) so the caller suppresses it from falling through to the grid.
// A click outside the open dropdown closes it (and returns NO so the menu can
// still handle it).
- (BOOL)handleLauncherClickAtScreenPoint:(NSPoint)screenPoint;

// Cursor-move routed from the CGEventTap (screen Cocoa coords). Drives hover in
// the open category list, which can't rely on NSTrackingArea inside the modal
// NSMenu loop. No-op when the dropdown is closed.
- (void)handleLauncherMouseMovedAtScreenPoint:(NSPoint)screenPoint;

// Returns YES if the launcher consumed the key.
- (BOOL)moveSelectionDown;
- (BOOL)moveSelectionUp;
- (void)activateSelection;

@end

#pragma mark - Snippet composer coordination

// The snippet-creation form is a separate floating panel (a working text form
// can't live inside the modal NSMenu — see MPSnippetComposerPanel), but it is
// made to look INLINE: it pins to a band reserved at the top of the snippet
// list and the list shrinks below it so existing snippets slide down.
//
// Implemented in LauncherView+Snippets.m (declared on a category so the primary
// @implementation isn't required to provide it).
@interface LauncherView (SnippetComposer)

// Open/close the reserved band. When open, the snippet scroll view's top is
// pushed down by `height` (+ gaps) so the rows begin below the form; closing
// restores the full-height list. No-op unless the Snippets pane is showing.
- (void)setSnippetComposerOpen:(BOOL)open reservedHeight:(CGFloat)height;

// The screen rect (Cocoa, bottom-left origin) where the composer panel should
// sit: full width of the snippet pane, pinned at the top of the list area,
// `height` tall. Valid only while the Snippets pane is showing; returns
// NSZeroRect otherwise. The host positions its floating panel here.
- (NSRect)snippetComposerScreenFrameForHeight:(CGFloat)height;

@end

// Keyboard while the launcher NSMenu is up (implemented in LauncherView+Keyboard.m).
// Declared on a category so the primary @implementation is not required to provide it.
@interface LauncherView (MenuKeys)
// Returns YES if consumed. Used by Carbon/sendEvent/CGEventTap and Preview.m when
// modal NSMenu tracking does not deliver keyDown to the custom item view.
- (BOOL)handleMenuKeyEvent:(NSEvent *)event;
@end
