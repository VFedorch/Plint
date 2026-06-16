// LauncherShared.h
//
// Constants, enums, the sidebar-selection model and small helper functions
// shared across every launcher translation unit (the core LauncherView and
// each per-feature category / row class). Keeping these in one header lets
// the launcher be split into granular files without each one re-declaring
// the common vocabulary.
#import <Cocoa/Cocoa.h>
#import "AppCatalog.h"

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Geometry / layout constants

extern const CGFloat kLauncherWidth;
// Fallback height, used when no explicit height is supplied (e.g. previews).
// The real launcher height is computed by the host as
// `anchorScreen.visibleFrame.size.height * 0.5` (= the max preview height,
// see SPECS.md §3.1) and passed to -initWithHeight:.
extern const CGFloat kLauncherHeight;
// Clamp so a very short display still yields a usable launcher and a very
// tall one doesn't produce an absurdly long menu.
extern const CGFloat kLauncherMinHeight;
extern const CGFloat kLauncherMaxHeight;
extern const CGFloat kRowHeight;
extern const CGFloat kSidebarWidth;
// Height of the empty strip reserved at the top of every right-hand pane.
// A separate non-activating search NSPanel is floated over this strip (it
// can't live inside the NSMenu, which freezes the Text Input System). The
// strip is identical across all sources so the floating search field always
// lands in the same place regardless of the active sidebar selection.
extern const CGFloat kSearchStripHeight;
// Corner radius matching the search field's rounded-bezel pill, reused by the
// sidebar card so they share the same rounding.
extern const CGFloat kSearchFieldCornerRadius;
extern const CGFloat kSidebarRowHeight;
extern const CGFloat kSidebarIconSize;
extern const CGFloat kSidebarIconPointSize;  // SF Symbol glyph point size
extern const CGFloat kSidebarLabelFont;
extern const CGFloat kSidebarCountFont;
extern const CGFloat kSidebarHeaderH;
extern const CGFloat kSidebarHeaderFont;
// macOS overlay scroller width — content stacks reserve this on the right
// so the scroller doesn't hover over labels / count badges / grid cells.
extern const CGFloat kScrollerInset;

// Grid cell geometry — compact preset.
extern const CGFloat kGridCellWidth;
extern const CGFloat kGridCellHeight;
extern const CGFloat kGridIconSide;
extern const CGFloat kGridHGap;
extern const CGFloat kGridVGap;

#pragma mark - Defaults keys

extern NSString *const kSortModeDefaultsKey;
extern NSString *const kViewModeDefaultsKey;

// Pasteboard type for dragging an app within the launcher. The payload is
// the bundle ID as a UTF-8 string. Custom type avoids cross-app drops.
extern NSString *const kMPAppDragPasteboardType;

#pragma mark - Enums

typedef NS_ENUM(NSInteger, MPSortMode) {
    MPSortModeAlphabetical = 0,
    MPSortModeLastOpened   = 1,
};

typedef NS_ENUM(NSInteger, MPViewMode) {
    MPViewModeList = 0,
    MPViewModeGrid = 1,
};

typedef NS_ENUM(NSInteger, MPSidebarKind) {
    MPSidebarKindFavorites = 0,
    MPSidebarKindAll       = 1,
    // 2 was Category (sidebar rows) — categories now use _activeCategory on All Apps.
    MPSidebarKindClipboard   = 3,
    MPSidebarKindAppAnalyzer = 4,
    MPSidebarKindTerminal    = 5,
    MPSidebarKindSnippets    = 6,
};

#pragma mark - MPSidebarSelection

@interface MPSidebarSelection : NSObject
@property (nonatomic) MPSidebarKind kind;
+ (instancetype)favorites;
+ (instancetype)all;
+ (instancetype)clipboard;
+ (instancetype)appAnalyzer;
+ (instancetype)terminal;
+ (instancetype)snippets;
- (BOOL)isEqualToSelection:(MPSidebarSelection *)other;
@end

#pragma mark - MPFlippedStackView

// NSStackView is *not* flipped by default. As a documentView inside a
// (flipped) NSClipView, that flip-mismatch makes the stack render its first
// child at the bottom of the visible area and pins the scroll position to
// the bottom of the content. Overriding `isFlipped` aligns both coord
// systems — rows fill top-down, scroll origin lands at the top.
@interface MPFlippedStackView : NSStackView
@end

#pragma mark - Helper functions

// Human-readable byte size (e.g. "412 MB", "3.06 GB"). Uses 1024-based units
// to match Finder's "on disk" reporting more closely than decimal.
NSString *MPHumanSize(unsigned long long bytes);

// Drag-suppression guard. Set while a drag session is in flight or just
// ended, so the mouseUp that AppKit delivers to the cell under the cursor at
// drop time doesn't fire onActivate. Cleared shortly after the drag ends.
BOOL MPDragSuppressActive(void);
void MPDragSuppressArm(void);

// Hover-suppression guard. Armed on each scroll bounds-change so list rows
// that slide under a stationary cursor don't latch a hover highlight; hover
// resumes automatically once scrolling stops. Used by clipboard/terminal rows.
BOOL MPHoverSuppressActive(void);
void MPHoverSuppressArm(void);

// Hard hover lock — set while a modal overlay (the category dropdown list) is
// open on top of the app grid. NSTrackingAreas fire on geometry alone and
// ignore sibling occlusion, so grid cells underneath the overlay would still
// highlight on mouseMoved. While this is YES, grid/app-row hover is ignored so
// only the overlay's own rows highlight.
BOOL MPOverlayHoverLockActive(void);
void MPOverlayHoverLockSet(BOOL locked);

// Walks an AppInfo tree (folders may contain `children` arrays) and invokes
// `visit` once per leaf — i.e. non-folder app.
void MPVisitLeafApps(NSArray<AppInfo *> *items, void (^visit)(AppInfo *));

// The canonical category list, derived from the live app catalog (e.g.
// "Developer Tools", "Productivity", "Other"), sorted case-insensitively.
// Shared by the All-Apps filter, the Snippets filter, and the new-snippet
// modal so every category dropdown shows the same options.
NSArray<NSString *> *MPCatalogCategories(void);

// Cached SF Symbol images used by the row/cell favorite buttons.
NSImage *MPStarImage(BOOL filled);
NSImage *MPXMarkImage(void);

#pragma mark - Stack / pane UI helpers

// Remove every arranged subview from a stack (copy snapshot first).
void MPStackViewRemoveAllArrangedSubviews(NSStackView *stack);

// Centered empty-state copy used by tool panes (and Favorites when
// capTextWidth=NO). `symbolName` adds a large faint SF Symbol above the text
// (standard macOS empty-state pattern); pass nil for text-only.
void MPAddLauncherPaneEmptyHint(NSStackView *stack, NSString * _Nullable symbolName,
                                NSString *message, BOOL capTextWidth);

#pragma mark - Search filtering

BOOL MPAppInfoMatchesSearchQuery(AppInfo *app, NSString * _Nullable query);
NSArray<AppInfo *> *MPFilterAppInfosBySearchQuery(NSArray<AppInfo *> *apps,
                                                   NSString * _Nullable query);

// Case-insensitive substring filter; `text` returns the haystack for each item.
NSArray *MPFilterArrayBySearchQuery(NSArray *items, NSString * _Nullable query,
                                    NSString * _Nullable (^text)(id item));

#pragma mark - Copy-confirmation flash

// Shared plumbing for the "✓ copied" icon flash: cancels `previous` (if any)
// and schedules `restore` on the main queue after 1 second. Returns the new
// token for the caller to store (and pass back on the next flash).
dispatch_block_t MPFlashResetAfterDelay(dispatch_block_t _Nullable previous,
                                        void (^restore)(void));

#pragma mark - Hover / scroll

void MPForceClearHoverInView(NSView *view);
void MPForceClearHoverInViews(NSArray<NSView *> *views);
void MPOnScrollClearHoverInStack(NSStackView *stack, Class rowClass);

// Wire clip-view bounds notifications to a hover-reset selector.
void MPRegisterClipBoundsHoverObserver(id observer, SEL selector, NSClipView *clipView);

NS_ASSUME_NONNULL_END
