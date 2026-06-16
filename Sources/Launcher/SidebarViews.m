// SidebarViews.m — see SidebarViews.h.
#import "SidebarViews.h"
#import "Foundation.h"
@import QuartzCore;

// Leading inset shared by the dropdown's closed-state title and its open-list
// rows so the text lines up vertically between the two states.
static const CGFloat kCategoryRowInset = 10;

#pragma mark - MPSectionHeader

@implementation MPSectionHeader {
    NSTextField *_label;
}
- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kLauncherWidth, kSidebarHeaderH)])) {
        _label = [NSTextField labelWithString:@""];
        _label.font = [NSFont systemFontOfSize:kSidebarHeaderFont weight:NSFontWeightSemibold];
        _label.textColor = [NSColor secondaryLabelColor];
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        [NSLayoutConstraint activateConstraints:@[
            [_label.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_label.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.heightAnchor       constraintEqualToConstant:kSidebarHeaderH],
        ]];
    }
    return self;
}
- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _label.stringValue = (t ?: @"").uppercaseString;
}
@end

#pragma mark - MPSidebarItem

@implementation MPSidebarItem {
    NSImageView    *_iconView;
    NSTextField    *_label;
    NSTextField    *_count;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kSidebarWidth, kSidebarRowHeight)])) {
        // Native source-list selection pill rounding (Finder/System Settings).
        self.layer.cornerRadius = 5;

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        // Finder source-list glyphs are monochrome labelColor — black in light,
        // white in dark — not accent-tinted.
        _iconView.contentTintColor = [NSColor labelColor];
        [self addSubview:_iconView];

        _label = [NSTextField labelWithString:@""];
        _label.font = [NSFont systemFontOfSize:kSidebarLabelFont];
        _label.textColor = [NSColor labelColor];
        _label.lineBreakMode = NSLineBreakByTruncatingTail;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        _count = [NSTextField labelWithString:@""];
        _count.font = [NSFont systemFontOfSize:kSidebarCountFont];
        _count.textColor = [NSColor tertiaryLabelColor];
        _count.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_count];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_iconView.widthAnchor   constraintEqualToConstant:kSidebarIconSize],
            [_iconView.heightAnchor  constraintEqualToConstant:kSidebarIconSize],

            [_label.leadingAnchor    constraintEqualToAnchor:_iconView.trailingAnchor constant:8],
            [_label.centerYAnchor    constraintEqualToAnchor:self.centerYAnchor],
            [_label.trailingAnchor   constraintLessThanOrEqualToAnchor:_count.leadingAnchor constant:-6],

            [_count.trailingAnchor   constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_count.centerYAnchor    constraintEqualToAnchor:self.centerYAnchor],

            [self.heightAnchor       constraintEqualToConstant:kSidebarRowHeight],
        ]];
    }
    return self;
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _label.stringValue = t ?: @"";
}
- (void)setIconImage:(NSImage *)img {
    _iconImage = img;
    // Bump the SF Symbol glyph to fill the (now larger) icon frame — without
    // an explicit point size the symbol renders tiny inside its 24pt box.
    if (@available(macOS 11.0, *)) {
        NSImageSymbolConfiguration *cfg =
            [NSImageSymbolConfiguration configurationWithPointSize:kSidebarIconPointSize
                                                            weight:NSFontWeightRegular];
        img = [img imageWithSymbolConfiguration:cfg] ?: img;
    }
    _iconView.image = img;
}
- (void)setCountText:(NSString *)t {
    _countText = [t copy];
    _count.stringValue = t ?: @"";
}

// Tracking + hover/selection painting inherited from MPHoverRowView.

- (void)setIsSelected:(BOOL)selected {
    [super setIsSelected:selected];
    // The active section reads semibold, matching native source-list emphasis.
    _label.font = selected
        ? [NSFont systemFontOfSize:kSidebarLabelFont weight:NSFontWeightSemibold]
        : [NSFont systemFontOfSize:kSidebarLabelFont];
}

- (void)mouseDown:(NSEvent *__unused)e {
    // Same guard as MPAppRow/MPGridCell: a drag landing on the sidebar
    // shouldn't change the active section.
    if (MPDragSuppressActive()) return;
    if (self.onActivate) self.onActivate();
}
@end

#pragma mark - MPSidebarFooterButton

@implementation MPSidebarFooterButton {
    NSImageView    *_iconView;
    NSTextField    *_label;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kSidebarWidth, kSidebarRowHeight)])) {
        self.layer.cornerRadius = 5;

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        _iconView.contentTintColor = [NSColor secondaryLabelColor];
        [self addSubview:_iconView];

        _label = [NSTextField labelWithString:@""];
        _label.font = [NSFont systemFontOfSize:kSidebarLabelFont];
        _label.textColor = [NSColor labelColor];
        _label.lineBreakMode = NSLineBreakByTruncatingTail;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_iconView.widthAnchor   constraintEqualToConstant:kSidebarIconSize],
            [_iconView.heightAnchor  constraintEqualToConstant:kSidebarIconSize],

            [_label.leadingAnchor    constraintEqualToAnchor:_iconView.trailingAnchor constant:8],
            [_label.centerYAnchor    constraintEqualToAnchor:self.centerYAnchor],
            [_label.trailingAnchor   constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-8],

            [self.heightAnchor       constraintEqualToConstant:kSidebarRowHeight],
        ]];
    }
    return self;
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _label.stringValue = t ?: @"";
}
- (void)setIconImage:(NSImage *)img {
    _iconImage = img;
    _iconView.image = img;
}

// Tracking + hover/selection painting inherited from MPHoverRowView.

- (void)mouseDown:(NSEvent *__unused)e {
    if (MPDragSuppressActive()) return;
    if (self.onActivate) self.onActivate();
}
@end

#pragma mark - MPCategoryRow

// One row in the open category list: a left-aligned label with hover highlight,
// sized like a sidebar row, with the same leading inset as the dropdown's
// closed-state title so the text doesn't shift between states. Hover is driven
// both by the tracking area and programmatically (setHovered:, inherited) from
// the launcher CGEventTap mouse-moved feed.
@interface MPCategoryRow : MPHoverRowView
@property (nonatomic, copy) void (^onClick)(void);
- (instancetype)initWithTitle:(NSString *)title leadingInset:(CGFloat)inset;
@end

@implementation MPCategoryRow {
    NSTextField *_label;
}

- (instancetype)initWithTitle:(NSString *)title leadingInset:(CGFloat)inset {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;

        _label = [NSTextField labelWithString:title];
        _label.font = [NSFont systemFontOfSize:13];
        _label.textColor = [NSColor labelColor];
        _label.lineBreakMode = NSLineBreakByTruncatingTail;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        [NSLayoutConstraint activateConstraints:@[
            [_label.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor constant:inset],
            [_label.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-8],
            [_label.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],
            [self.heightAnchor     constraintEqualToConstant:26],
        ]];
    }
    return self;
}

- (NSTrackingArea *)makeTrackingArea {
    // Explicit bounds rect (not InVisibleRect): the list is hidden when the
    // rows are first built, so a visibleRect-based area wouldn't arm until
    // the first scroll/relayout — hover would only work after scrolling.
    return [[NSTrackingArea alloc] initWithRect:self.bounds
        options:(NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways)
        owner:self userInfo:nil];
}
- (void)mouseDown:(NSEvent *__unused)e { if (self.onClick) self.onClick(); }
@end

#pragma mark - MPCategoryDropdown

@implementation MPCategoryDropdown {
    NSSegmentedControl *_bezel;   // native rounded bezel behind the label
    NSTextField    *_title;
    NSImageView    *_chevron;
    NSScrollView   *_listScroll;
    NSStackView    *_listStack;
    id              _outsideClickMonitor;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.translatesAutoresizingMaskIntoConstraints = NO;

        // Use a real NSSegmentedControl as the closed-button surface so the
        // bezel is pixel-identical to the adjacent Sort / List·Grid filters in
        // every theme (its rounded material isn't a plain semantic color we
        // could match by hand). It's a single, non-interactive segment — the
        // label + chevron are layered on top, and clicks are handled by our
        // own -mouseDown:. The custom overlay list stays exactly as-is.
        _bezel = [[NSSegmentedControl alloc] init];
        _bezel.translatesAutoresizingMaskIntoConstraints = NO;
        _bezel.segmentStyle = NSSegmentStyleRounded;
        _bezel.segmentCount = 1;
        [_bezel setLabel:@"" forSegment:0];
        _bezel.selectedSegment = -1;        // never shows a selected fill
        // Stay enabled (a disabled segmented control dims its bezel); we route
        // all clicks to our own -mouseDown: via -hitTest: below instead.
        // The single segment's width is pinned to the live control width in
        // -layout (a 0-width "auto" segment only paints its tiny intrinsic
        // size, leaving the rest of the bezel transparent — the bug we hit).
        [self addSubview:_bezel];

        _title = [NSTextField labelWithString:@"All Categories"];
        _title.font = [NSFont systemFontOfSize:13];
        _title.textColor = [NSColor labelColor];
        _title.lineBreakMode = NSLineBreakByTruncatingTail;
        _title.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_title];

        _chevron = [[NSImageView alloc] init];
        _chevron.translatesAutoresizingMaskIntoConstraints = NO;
        _chevron.contentTintColor = [NSColor secondaryLabelColor];
        if (@available(macOS 11.0, *)) {
            _chevron.image = [NSImage imageWithSystemSymbolName:@"chevron.up.chevron.down"
                                        accessibilityDescription:nil];
        }
        [self addSubview:_chevron];

        [NSLayoutConstraint activateConstraints:@[
            // Bezel fills the whole control behind the label + chevron.
            [_bezel.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor],
            [_bezel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_bezel.topAnchor      constraintEqualToAnchor:self.topAnchor],
            [_bezel.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor],

            [_title.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor constant:kCategoryRowInset],
            [_title.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],
            [_chevron.leadingAnchor constraintEqualToAnchor:_title.trailingAnchor constant:6],
            [_chevron.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_chevron.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_chevron.widthAnchor   constraintEqualToConstant:10],
            [_chevron.heightAnchor  constraintEqualToConstant:12],
            // Match the sort/view segmented controls' height in the tools row.
            [self.heightAnchor      constraintEqualToConstant:24],
            [self.widthAnchor       constraintGreaterThanOrEqualToConstant:150],
        ]];

        // Overlay list (kept detached until the owner mounts it).
        _listStack = [[MPFlippedStackView alloc] init];
        _listStack.translatesAutoresizingMaskIntoConstraints = NO;
        _listStack.orientation = NSUserInterfaceLayoutOrientationVertical;
        _listStack.alignment = NSLayoutAttributeLeading;
        _listStack.spacing = 1;
        _listStack.edgeInsets = NSEdgeInsetsMake(4, 4, 4, 4);

        _listScroll = [[NSScrollView alloc] init];
        _listScroll.translatesAutoresizingMaskIntoConstraints = NO;
        _listScroll.hasVerticalScroller = YES;
        _listScroll.drawsBackground = YES;
        _listScroll.backgroundColor = [NSColor controlBackgroundColor];
        _listScroll.wantsLayer = YES;
        _listScroll.layer.cornerRadius = 6;
        _listScroll.layer.borderWidth = 1;
        _listScroll.documentView = _listStack;
        _listScroll.hidden = YES;
        [_listStack.widthAnchor constraintEqualToAnchor:_listScroll.contentView.widthAnchor].active = YES;
        [self refreshBackground];  // resolve initial border colors

        // Clear row hover while scrolling — NSTrackingInVisibleRect doesn't fire
        // exit events when rows slide under a stationary cursor, so without this
        // multiple rows latch the highlight (the "multi-selection" artifact).
        _listScroll.contentView.postsBoundsChangedNotifications = YES;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(_listScrolled:)
                                                     name:NSViewBoundsDidChangeNotification
                                                   object:_listScroll.contentView];
    }
    return self;
}

- (void)_listScrolled:(NSNotification *__unused)note {
    MPOnScrollClearHoverInStack(_listStack, [MPCategoryRow class]);
}

- (NSView *)overlay { return _listScroll; }
- (BOOL)isOpen { return !_listScroll.hidden; }

- (BOOL)containsLauncherPoint:(NSPoint)p {
    // A control hidden on the current screen owns no clickable region.
    if ([self _isEffectivelyHidden]) return NO;
    // Both the button (self) and the overlay (_listScroll) are subviews of the
    // launcher view, so their frames are already in the owner's coord space.
    if (NSPointInRect(p, self.frame)) return YES;
    if (self.isOpen && _listScroll.superview
        && NSPointInRect(p, _listScroll.frame)) return YES;
    return NO;
}

- (BOOL)handleListClickAtLauncherPoint:(NSPoint)pointInOwner {
    if (!self.isOpen || !_listScroll.superview) return NO;
    if (!NSPointInRect(pointInOwner, _listScroll.frame)) return NO;

    // Convert owner-space point into the list document and hit-test the row.
    NSView *owner = _listScroll.superview;
    NSPoint inDoc = [_listStack convertPoint:pointInOwner fromView:owner];
    for (NSView *v in _listStack.arrangedSubviews) {
        if (![v isKindOfClass:[MPCategoryRow class]]) continue;
        if (NSPointInRect(inDoc, v.frame)) {
            MPCategoryRow *row = (MPCategoryRow *)v;
            if (row.onClick) row.onClick();
            return YES;
        }
    }
    return YES;  // click was on the list chrome (scrollbar/padding) — still ours
}

// Drive row hover directly from a cursor position (owner coords). NSTrackingArea
// delivery is unreliable inside the modal NSMenu loop — hover only woke up after
// a scroll forced -updateTrackingAreas — so the launcher CGEventTap feeds us
// mouse-moved positions instead.
- (void)updateListHoverAtLauncherPoint:(NSPoint)pointInOwner {
    if (!self.isOpen || !_listScroll.superview) return;
    NSView *owner = _listScroll.superview;
    BOOL inList = NSPointInRect(pointInOwner, _listScroll.frame);
    NSPoint inDoc = [_listStack convertPoint:pointInOwner fromView:owner];
    for (NSView *v in _listStack.arrangedSubviews) {
        if (![v isKindOfClass:[MPCategoryRow class]]) continue;
        MPCategoryRow *row = (MPCategoryRow *)v;
        [row setHovered:(inList && NSPointInRect(inDoc, v.frame))];
    }
}

- (void)setSelectedCategory:(NSString *)cat {
    _selectedCategory = [cat copy];
    _title.stringValue = cat.length ? cat : @"All Categories";
}

- (void)setCategories:(NSArray<NSString *> *)cats {
    _categories = [cats copy];
    [self _rebuildList];
}

- (void)_rebuildList {
    MPStackViewRemoveAllArrangedSubviews(_listStack);
    NSMutableArray<NSString *> *all = [NSMutableArray arrayWithObject:@""];  // "" = All
    [all addObjectsFromArray:_categories ?: @[]];
    for (NSString *cat in all) {
        NSView *row = [self _rowForCategory:cat];
        [_listStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_listStack.widthAnchor].active = YES;
    }
}

- (NSView *)_rowForCategory:(NSString *)cat {
    MPCategoryRow *row = [[MPCategoryRow alloc] initWithTitle:(cat.length ? cat : @"All Categories")
                                                  leadingInset:kCategoryRowInset];
    __weak typeof(self) weakSelf = self;
    row.onClick = ^{ [weakSelf _pickCategory:cat]; };
    return row;
}

- (void)_pickCategory:(NSString *)cat {
    NSString *value = cat.length ? cat : nil;
    self.selectedCategory = value;
    [self close];
    if (self.onSelect) self.onSelect(value);
}

- (void)toggle { _listScroll.hidden ? [self _open] : [self close]; }
- (void)_open  {
    _listScroll.hidden = NO;
    MPOverlayHoverLockSet(YES);  // stop grid cells under the list from hovering
    [self _refreshChevronTint];
    [self refreshBackground];  // brighten the button to the open/active fill
    [self.superview setNeedsLayout:YES];  // owner repositions the overlay

    // Close when the user clicks anywhere outside the button or the open list
    // (the launcher runs in a modal NSMenu loop, so a local monitor in the
    // tracking run-loop mode is what actually sees these clicks).
    if (!_outsideClickMonitor) {
        __weak typeof(self) weakSelf = self;
        _outsideClickMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                                                     handler:^NSEvent *(NSEvent *e) {
            __strong typeof(weakSelf) self2 = weakSelf;
            if (!self2 || !self2.isOpen) return e;
            NSView *hit = [e.window.contentView hitTest:e.locationInWindow];
            BOOL onButton = (hit == self2 || [hit isDescendantOf:self2]);
            BOOL onList   = [hit isDescendantOf:self2->_listScroll];
            if (!onButton && !onList) [self2 close];
            return e;
        }];
    }
}
- (void)close  {
    _listScroll.hidden = YES;
    MPOverlayHoverLockSet(NO);
    [self _refreshChevronTint];
    [self refreshBackground];  // back to the idle fill
    if (_outsideClickMonitor) {
        [NSEvent removeMonitor:_outsideClickMonitor];
        _outsideClickMonitor = nil;
    }
}

- (void)dealloc {
    if (_outsideClickMonitor) [NSEvent removeMonitor:_outsideClickMonitor];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)_refreshChevronTint {
    _chevron.contentTintColor = self.isOpen
        ? MPColorAccent() : [NSColor secondaryLabelColor];
    // While open, light up the bezel's single segment so the button visibly
    // reads as "active", exactly like a pressed/selected native segment.
    _bezel.selectedSegment = self.isOpen ? 0 : -1;
}

// The native segmented bezel paints the surface, so the layer itself stays
// transparent (no hand-rolled fill that could mismatch the real controls).
- (NSColor *)currentBackgroundColor {
    return nil;
}

// Only the overlay list keeps a layer border now; the closed button's outline
// comes from the segmented bezel. Re-resolved so it tracks appearance/accent.
- (void)refreshBackground {
    [super refreshBackground];
    _listScroll.layer.borderColor = MPResolvedCGColor(MPColorCardBorder(), self);
}

// Stretch the lone segment to cover the full control width every layout pass.
// FillEqually/contentHugging don't make a single segment fill its frame, so we
// set the explicit segment width to match our resolved bounds.
- (void)layout {
    [super layout];
    CGFloat w = NSWidth(self.bounds);
    if (w > 0 && [_bezel widthForSegment:0] != w) {
        [_bezel setWidth:w forSegment:0];
    }
}

// Swallow all hits at the control itself so the inner segmented bezel never
// receives clicks (it's a passive surface) — our -mouseDown: drives toggling.
// Respect visibility: a hidden control (or one inside a hidden ancestor, e.g.
// the snippets toolbar on non-snippet screens) must never claim a hit, or it
// stays invisibly clickable across the whole launcher.
- (NSView *)hitTest:(NSPoint)point {
    if ([self _isEffectivelyHidden]) return nil;
    return NSPointInRect([self convertPoint:point fromView:self.superview], self.bounds)
        ? self : [super hitTest:point];
}

- (BOOL)_isEffectivelyHidden {
    for (NSView *v = self; v != nil; v = v.superview) {
        if (v.hidden) return YES;
    }
    return NO;
}

- (void)mouseDown:(NSEvent *__unused)e { [self toggle]; }
@end
