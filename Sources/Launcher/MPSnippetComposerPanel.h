// MPSnippetComposerPanel.h — floating "new snippet" form hosted over the
// launcher's NSMenu modal-tracking loop.
//
// Snippet creation used to be impossible inline: the launcher runs inside an
// NSMenu modal tracking loop where NSTextField / NSTextView can't reliably be
// the first responder, so typed keys don't reach an inline form. The search
// field already solved this — it keeps an explicit MPTextModel and is fed keys
// by the session CGEventTap in HoverController. This panel reuses the exact
// same approach for a small two-field (+ category) form.
//
// Lifecycle mirrors MPLauncherSearchPanel: HoverController owns the instance,
// attaches it as a child of the NSPopupMenuWindow, and routes key / mouse
// events into it from the launcher key tap while the menu tracks.
#pragma once

#import <Cocoa/Cocoa.h>

@class MPSnippetComposerPanel;

@protocol MPSnippetComposerPanelDelegate <NSObject>
// Save pressed (or ⌘⏎): persist a new snippet. Empty title/body are rejected
// by the panel before this fires, so both are non-empty here.
- (void)snippetComposer:(MPSnippetComposerPanel *)panel
        didSaveWithTitle:(NSString *)title
                    body:(NSString *)body
                category:(NSString *)category;
// Cancel pressed (or Esc): close without saving.
- (void)snippetComposerDidCancel:(MPSnippetComposerPanel *)panel;
@end

@interface MPSnippetComposerPanel : NSPanel

- (instancetype)initWithDelegate:(id<MPSnippetComposerPanelDelegate>)delegate;

// Attach as a child of the NSPopupMenuWindow so the form stays glued to the
// launcher and vanishes with it.
- (void)attachToMenuWindow:(NSWindow *)menuWindow;

// The form's natural height (heading + 3 fields + buttons + padding). The host
// asks for this to size the reserved inline band and the panel frame.
@property (nonatomic, readonly) CGFloat preferredHeight;

// Present at an explicit screen frame (Cocoa, bottom-left origin) — the host
// computes it from the snippet pane so the form looks inline. Resets all fields
// (Title / Body / Category empty; focus on Title).
- (void)presentAtScreenFrame:(NSRect)frame;
- (void)dismiss;

// Keyboard from the session CGEventTap (the only tap that receives keys while
// NSMenu is in modal tracking). Returns YES if the key was consumed.
- (BOOL)handleGlobalKeyDown:(NSEvent *)event;

// Mouse routing from the session CGEventTap (clicks don't reach the panel
// normally while the NSMenu is in modal tracking). Point is in screen Cocoa
// coordinates (bottom-left origin). Returns YES if the click landed on the
// panel (caller should consume it).
- (BOOL)handleClickAtScreenPoint:(NSPoint)screenPoint;
- (void)handleDragAtScreenPoint:(NSPoint)screenPoint;

@end
