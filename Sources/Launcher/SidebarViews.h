// SidebarViews.h — sidebar chrome: section headers, sidebar rows, the pinned
// settings footer button, and the inline category dropdown used by All Apps.
#import <Cocoa/Cocoa.h>
#import "LauncherShared.h"
#import "MPHoverRowView.h"

#pragma mark - MPSectionHeader

// Non-interactive group label divider in the sidebar (e.g. APPLICATIONS, TOOLS).
@interface MPSectionHeader : NSView
@property (nonatomic, copy) NSString *titleText;
@end

#pragma mark - MPSidebarItem

// One row in the sidebar. SF Symbol icon + display name + optional count
// badge on the right (used for category entries).
@interface MPSidebarItem : MPHoverRowView
@property (nonatomic, copy)   NSString *titleText;
@property (nonatomic, strong) NSImage  *iconImage;
@property (nonatomic, copy)   NSString *countText;   // nil to hide badge
@property (nonatomic, strong) MPSidebarSelection *selection;
@property (nonatomic, copy)   void (^onActivate)(void);
@end

#pragma mark - MPSidebarFooterButton

// Pinned button at the bottom-left of the launcher sidebar that opens
// the preview-types settings panel. Visually a sidebar row (icon + label)
// but with no MPSidebarSelection — it lives outside the scrollable
// sidebar list and exposes a single click block.
@interface MPSidebarFooterButton : MPHoverRowView
@property (nonatomic, copy)   NSString *titleText;
@property (nonatomic, strong) NSImage  *iconImage;
@property (nonatomic, copy)   void (^onActivate)(void);
@end

#pragma mark - MPCategoryDropdown

// A self-contained category picker that works *inside* an NSMenu modal
// tracking loop, where NSPopUpButton's own pop-up menu refuses to open.
// It renders as a small rounded button (title + chevron); clicking toggles
// an overlay list that the owner positions on top of the launcher content.
// Selection fires `onSelect(category)` — nil means "All Categories".
@interface MPCategoryDropdown : MPHoverRowView
@property (nonatomic, copy) NSArray<NSString *> *categories;  // raw names (no "All")
@property (nonatomic, copy) NSString *selectedCategory;       // nil = All
@property (nonatomic, copy) void (^onSelect)(NSString *category);
// The overlay list — owner inserts/removes it from the launcher view.
@property (nonatomic, readonly) NSView *overlay;
@property (nonatomic, readonly) BOOL isOpen;
- (void)toggle;
- (void)close;
// YES if a point (in the dropdown's own coordinate space, i.e. converted to
// the owning launcher view) lands on the button or the open list.
- (BOOL)containsLauncherPoint:(NSPoint)pointInOwner;
// Route click / hover into the open overlay list (launcher coordinates).
- (BOOL)handleListClickAtLauncherPoint:(NSPoint)pointInOwner;
- (void)updateListHoverAtLauncherPoint:(NSPoint)pointInOwner;
@end
