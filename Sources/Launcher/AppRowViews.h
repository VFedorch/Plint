// AppRowViews.h — list row + grid cell + grid row for the Applications panes
// (Favorites / All Apps). Self-contained views that talk back to
// their owner only through blocks.
#import <Cocoa/Cocoa.h>

#pragma mark - MPAppRow

@interface MPAppRow : NSView <NSDraggingSource>
@property (nonatomic, copy) NSString *titleText;
@property (nonatomic, strong) NSImage *iconImage;
@property (nonatomic) BOOL isSelected;       // keyboard-driven highlight
@property (nonatomic, copy) void (^onActivate)(void);

// Favoritable rows: set bundleID and refresh on favorites changes.
// Non-favoritable rows (back-nav) leave bundleID nil — star button hidden.
@property (nonatomic, copy) NSString *bundleID;
// When YES (= row rendered inside the Favorites view), the corner button
// becomes a remove (X) on hover and the always-on filled-star is suppressed.
@property (nonatomic) BOOL inFavoritesView;
- (void)refreshFavoriteState;
- (void)forceClearHover;  // called when scroll invalidates hover state
@end

#pragma mark - MPGridCell

// Compact grid cell — icon centered, label below, tight selection ring.
// Shares the keyboard-driven selection model with MPAppRow but lays out
// vertically instead of horizontally.
@interface MPGridCell : NSView <NSDraggingSource>
@property (nonatomic, copy)   NSString *titleText;
@property (nonatomic, strong) NSImage  *iconImage;
@property (nonatomic) BOOL isSelected;
@property (nonatomic, copy)   void (^onActivate)(void);
@property (nonatomic, copy)   NSString *bundleID;
@property (nonatomic) BOOL inFavoritesView;
- (void)refreshFavoriteState;
- (void)forceClearHover;
@end

#pragma mark - MPGridRow

// Horizontal container holding up to N MPGridCells. Not selectable itself —
// just a visual chunk inside the vertical stack.
@interface MPGridRow : NSStackView
- (void)setCells:(NSArray<MPGridCell *> *)cells;
@end
