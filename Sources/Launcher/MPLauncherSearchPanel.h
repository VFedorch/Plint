// MPLauncherSearchPanel.h — see MPLauncherSearchPanel.m
#pragma once

#import <Cocoa/Cocoa.h>

@class MPLauncherSearchPanel;

@protocol MPLauncherSearchPanelDelegate <NSObject>
- (void)searchPanel:(MPLauncherSearchPanel *)panel queryDidChange:(NSString *)query;
- (BOOL)searchPanelMoveDown:(MPLauncherSearchPanel *)panel;
- (BOOL)searchPanelMoveUp:(MPLauncherSearchPanel *)panel;
- (void)searchPanelActivate:(MPLauncherSearchPanel *)panel;
- (void)searchPanelDismiss:(MPLauncherSearchPanel *)panel;
@end

@interface MPLauncherSearchPanel : NSPanel

- (instancetype)initWithDelegate:(id<MPLauncherSearchPanelDelegate>)delegate;

// Attach as a child of NSPopupMenuWindow so we stay glued to the launcher.
- (void)attachToMenuWindow:(NSWindow *)menuWindow;

- (void)presentAtFrame:(NSRect)frame;
- (void)dismiss;

// Called from HoverController's session CGEventTap (the only tap that
// actually receives keys while NSMenu is in modal tracking).
// Returns YES if the key was consumed (caller should suppress it).
- (BOOL)handleGlobalKeyDown:(NSEvent *)event;

// Mouse routing from the session CGEventTap (clicks don't reach the panel
// normally while the NSMenu is in modal tracking). Point is in screen Cocoa
// coordinates (bottom-left origin).
- (void)handleClickAtScreenPoint:(NSPoint)screenPoint;
// Cursor moved with the left button held — extends the selection from the
// last click anchor to `screenPoint`. NSTextField's native drag tracking
// never runs while the launcher's menu is up, so we emulate it.
- (void)handleDragAtScreenPoint:(NSPoint)screenPoint;
// Collapse editing / hide the caret when the user clicks outside the field.
- (void)resignFieldFocus;

@property (nonatomic, readonly, copy) NSString *query;

@end
