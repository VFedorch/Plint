// MPHoverRowView.h — shared base class for hover-highlightable list rows.
//
// Every launcher/preview list row used to re-implement the same trio:
// NSTrackingArea setup, mouseEntered/Exited bookkeeping, and a
// `layer.backgroundColor` refresh from MPColorHover()/MPColorSelection().
// This base class owns all three, resolves the dynamic colors against the
// view's CURRENT appearance (so rows repaint correctly on light/dark and
// accent/highlight changes), and exposes small hooks for the few rows that
// diverge (selection priority, hover-revealed buttons, overlay locks).
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface MPHoverRowView : NSView

// Current hover state. Settable programmatically (e.g. category list rows
// driven by CGEventTap mouse-moved positions instead of tracking areas).
@property (nonatomic, getter=isHovered) BOOL hovered;

// Selected/active state — paints MPColorSelection() by default. Named
// `isSelected` (not `selected`) to match the pre-existing row call sites.
@property (nonatomic) BOOL isSelected;

// Clear a latched hover highlight (e.g. rows sliding under a stationary
// cursor during scroll). No-op when not hovered.
- (void)forceClearHover;

// Re-resolve + repaint the background for the current state. Called
// automatically on state/appearance/system-color changes.
- (void)refreshBackground;

#pragma mark Subclass hooks

// Gate for tracking-area driven hover (mouseEntered). Default:
// !MPHoverSuppressActive(). Override to add more guards (overlay locks, …).
- (BOOL)hoverShouldBegin;

// Background for the current state; nil = transparent. Default:
// selected → MPColorSelection(), hovered → MPColorHover(), else nil.
- (NSColor * _Nullable)currentBackgroundColor;

// Invoked after `hovered` flips (before the repaint) — show/hide
// hover-revealed accessories here. Default: no-op.
- (void)hoverStateChanged;

// The tracking area installed by -updateTrackingAreas. Default: an
// InVisibleRect enter/exit area. Override when InVisibleRect doesn't work
// (e.g. rows built while their list is hidden need an explicit bounds rect).
- (NSTrackingArea *)makeTrackingArea;

@end

NS_ASSUME_NONNULL_END
