// AppRowViews.m — see AppRowViews.h.
#import "AppRowViews.h"
#import "LauncherShared.h"
#import "Foundation.h"
#import "Favorites.h"
@import QuartzCore;

// Shared hover/selection painter for the two app-list cell types (which don't
// inherit MPHoverRowView because of their drag-and-drop machinery). Mirrors
// MPHoverRowView: instant highlight in, soft fade out.
static void MPApplyAppCellBackground(NSView *view, BOOL selected, BOOL hovered,
                                     BOOL fadeOut) {
    NSColor *c = selected ? MPColorSelection()
               : hovered  ? MPColorHover()
                          : [NSColor clearColor];
    CGColorRef target = MPResolvedCGColor(c, view);
    if (fadeOut) {
        CALayer *presentation = view.layer.presentationLayer ?: view.layer;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"backgroundColor"];
        fade.fromValue = (__bridge id)presentation.backgroundColor;
        fade.duration = 0.15;
        fade.timingFunction =
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [view.layer addAnimation:fade forKey:@"mpHoverFade"];
    }
    view.layer.backgroundColor = target;
}

#pragma mark - MPAppRow

@implementation MPAppRow {
    NSImageView    *_iconView;
    NSTextField    *_label;
    NSButton       *_starBtn;
    NSTrackingArea *_tracking;
    BOOL            _mouseInside;
    BOOL            _fadeNextRefresh;
    NSEvent        *_mouseDownEvent;
    BOOL            _dragStarted;
    BOOL            _droppedAway;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kLauncherWidth, kRowHeight)])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 4;

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        [self addSubview:_iconView];

        _label = [NSTextField labelWithString:@""];
        // 13pt control-content font — native list-row title size.
        _label.font = [NSFont controlContentFontOfSize:13];
        _label.textColor = [NSColor labelColor];
        _label.lineBreakMode = NSLineBreakByTruncatingTail;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        _starBtn = [[NSButton alloc] init];
        _starBtn.bezelStyle = NSBezelStyleInline;
        _starBtn.bordered = NO;
        _starBtn.target = self;
        _starBtn.action = @selector(_starClicked:);
        _starBtn.translatesAutoresizingMaskIntoConstraints = NO;
        _starBtn.imageScaling = NSImageScaleProportionallyDown;
        _starBtn.hidden = YES;
        [self addSubview:_starBtn];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_iconView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [_iconView.widthAnchor   constraintEqualToConstant:16],
            [_iconView.heightAnchor  constraintEqualToConstant:16],

            [_label.leadingAnchor  constraintEqualToAnchor:_iconView.trailingAnchor constant:8],
            [_label.trailingAnchor constraintEqualToAnchor:_starBtn.leadingAnchor   constant:-6],
            [_label.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],

            [_starBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_starBtn.centerYAnchor  constraintEqualToAnchor:self.centerYAnchor],
            [_starBtn.widthAnchor    constraintEqualToConstant:14],
            [_starBtn.heightAnchor   constraintEqualToConstant:14],

            [self.heightAnchor     constraintEqualToConstant:kRowHeight],
        ]];
    }
    return self;
}

- (void)setBundleID:(NSString *)bid {
    _bundleID = [bid copy];
    [self refreshFavoriteState];
}

- (void)setInFavoritesView:(BOOL)v {
    _inFavoritesView = v;
    [self refreshFavoriteState];
}

- (void)refreshFavoriteState {
    BOOL fav = _bundleID.length && [[MPFavoritesStore sharedStore] isFavorite:_bundleID];
    NSImage *img;
    NSColor *tint;
    if (_inFavoritesView) {
        img  = MPXMarkImage();
        tint = [NSColor secondaryLabelColor];
    } else {
        img  = MPStarImage(fav);
        tint = fav ? [NSColor systemYellowColor] : [NSColor tertiaryLabelColor];
    }
    _starBtn.image = img;
    _starBtn.contentTintColor = tint;
    [self _updateStarVisibility];
}

- (void)_updateStarVisibility {
    if (!_bundleID.length) { _starBtn.hidden = YES; return; }
    if (_inFavoritesView) {
        _starBtn.hidden = !_mouseInside;
        return;
    }
    BOOL fav = [[MPFavoritesStore sharedStore] isFavorite:_bundleID];
    _starBtn.hidden = !fav && !_mouseInside;
}

- (void)_starClicked:(id __unused)sender {
    if (!_bundleID.length) return;
    if (_inFavoritesView) {
        // X in Favorites = unconditional remove.
        [[MPFavoritesStore sharedStore] removeFavorite:_bundleID];
    } else {
        [[MPFavoritesStore sharedStore] toggleFavorite:_bundleID];
    }
    // Notification triggers full refilter — local refresh for instant feedback.
    [self refreshFavoriteState];
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _label.stringValue = t ?: @"";
}

- (void)setIconImage:(NSImage *)image {
    _iconImage = image;
    _iconView.image = image;
}

- (void)setIsSelected:(BOOL)sel {
    _isSelected = sel;
    [self _refreshBackground];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:(NSTrackingMouseEnteredAndExited |
                 NSTrackingActiveAlways |
                 NSTrackingInVisibleRect)
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *__unused)event {
    if (MPOverlayHoverLockActive()) return;  // category list is open on top
    _mouseInside = YES;
    [self _refreshBackground];
    [self _updateStarVisibility];
}

- (void)mouseExited:(NSEvent *__unused)event {
    _mouseInside = NO;
    _fadeNextRefresh = YES;
    [self _refreshBackground];
    [self _updateStarVisibility];
}

- (void)forceClearHover {
    if (_mouseInside) {
        _mouseInside = NO;
        _fadeNextRefresh = YES;
        [self _refreshBackground];
        [self _updateStarVisibility];
    }
}

- (void)_refreshBackground {
    MPApplyAppCellBackground(self, _isSelected, _mouseInside, _fadeNextRefresh);
    _fadeNextRefresh = NO;
}

- (void)mouseDown:(NSEvent *)event {
    _mouseDownEvent = event;
    _droppedAway = NO;
}

- (void)mouseDragged:(NSEvent *)event {
    if (!self.bundleID.length) return;
    if (_dragStarted) return;
    _dragStarted = YES;

    NSPasteboardItem *pbi = [[NSPasteboardItem alloc] init];
    [pbi setString:self.bundleID forType:kMPAppDragPasteboardType];
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:pbi];
    NSImage *icon = _iconView.image ?: [NSImage imageWithSystemSymbolName:@"app"
                                                accessibilityDescription:nil];
    NSRect dragFrame = NSMakeRect(0, 0, 32, 32);
    [item setDraggingFrame:dragFrame contents:icon];
    MPDragSuppressArm();
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.15;
        self.animator.alphaValue = 0.3;
    }];
    NSDraggingSession *session =
        [self beginDraggingSessionWithItems:@[item]
                                      event:_mouseDownEvent ?: event
                                     source:self];
    session.animatesToStartingPositionsOnCancelOrFail = NO;
    _droppedAway = YES;
}

- (void)mouseUp:(NSEvent *__unused)event {
    BOOL wasDrag = _dragStarted;
    _dragStarted = NO;
    _mouseDownEvent = nil;
    if (wasDrag || _droppedAway) return;
    if (MPDragSuppressActive()) return;
    if (self.onActivate) self.onActivate();
}

#pragma mark NSDraggingSource

- (NSDragOperation)draggingSession:(NSDraggingSession *__unused)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext __unused)ctx {
    return NSDragOperationGeneric | NSDragOperationMove;
}

- (void)draggingSession:(NSDraggingSession *__unused)session
           endedAtPoint:(NSPoint __unused)pt
              operation:(NSDragOperation __unused)op {
    MPDragSuppressArm();
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.15;
        self.animator.alphaValue = 1.0;
    }];
}

@end

#pragma mark - MPGridCell

@implementation MPGridCell {
    NSImageView    *_iconView;
    NSTextField    *_label;
    NSButton       *_starBtn;
    NSTrackingArea *_tracking;
    BOOL            _mouseInside;
    BOOL            _fadeNextRefresh;
    NSEvent        *_mouseDownEvent;
    BOOL            _dragStarted;
    BOOL            _droppedAway;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kGridCellWidth, kGridCellHeight)])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 6;

        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
        [self addSubview:_iconView];

        _label = [NSTextField labelWithString:@""];
        // 11pt — smallest comfortably readable caption size (Launchpad uses ~11).
        _label.font = [NSFont systemFontOfSize:11];
        _label.textColor = [NSColor labelColor];
        _label.alignment = NSTextAlignmentCenter;
        _label.lineBreakMode = NSLineBreakByTruncatingTail;
        _label.maximumNumberOfLines = 2;
        _label.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_label];

        // Star sits in the top-right corner of the cell, overlapping the
        // icon corner slightly so it reads as a badge on the icon itself.
        _starBtn = [[NSButton alloc] init];
        _starBtn.bezelStyle = NSBezelStyleInline;
        _starBtn.bordered = NO;
        _starBtn.target = self;
        _starBtn.action = @selector(_starClicked:);
        _starBtn.translatesAutoresizingMaskIntoConstraints = NO;
        _starBtn.imageScaling = NSImageScaleProportionallyDown;
        _starBtn.hidden = YES;
        // Slight halo so the star reads over busy icon corners.
        _starBtn.wantsLayer = YES;
        _starBtn.layer.shadowColor = [NSColor blackColor].CGColor;
        _starBtn.layer.shadowOpacity = 0.5;
        _starBtn.layer.shadowRadius = 1.5;
        _starBtn.layer.shadowOffset = CGSizeZero;
        [self addSubview:_starBtn];

        // Vertical group: icon then label, total height = icon + spacing +
        // 2 label lines. Center the group inside the cell so the cell has
        // equal top/bottom padding, and the star (anchored to cell corner)
        // never gets clipped.
        const CGFloat kLabelLineH = 14;
        const CGFloat kIconLabelGap = 4;
        CGFloat groupH = kGridIconSide + kIconLabelGap + kLabelLineH * 2;
        CGFloat topInset = (kGridCellHeight - groupH) / 2.0;
        if (topInset < 4) topInset = 4;

        [NSLayoutConstraint activateConstraints:@[
            [self.widthAnchor        constraintEqualToConstant:kGridCellWidth],
            [self.heightAnchor       constraintEqualToConstant:kGridCellHeight],

            [_iconView.topAnchor     constraintEqualToAnchor:self.topAnchor constant:topInset],
            [_iconView.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_iconView.widthAnchor   constraintEqualToConstant:kGridIconSide],
            [_iconView.heightAnchor  constraintEqualToConstant:kGridIconSide],

            [_label.topAnchor        constraintEqualToAnchor:_iconView.bottomAnchor constant:kIconLabelGap],
            [_label.leadingAnchor    constraintEqualToAnchor:self.leadingAnchor  constant:2],
            [_label.trailingAnchor   constraintEqualToAnchor:self.trailingAnchor constant:-2],

            // Star anchored to the cell's top-right corner (NOT the icon's),
            // so it stays within cell bounds regardless of icon position.
            [_starBtn.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-3],
            [_starBtn.topAnchor      constraintEqualToAnchor:self.topAnchor      constant:3],
            [_starBtn.widthAnchor    constraintEqualToConstant:12],
            [_starBtn.heightAnchor   constraintEqualToConstant:12],
        ]];
    }
    return self;
}

- (void)setBundleID:(NSString *)bid {
    _bundleID = [bid copy];
    [self refreshFavoriteState];
}

- (void)setInFavoritesView:(BOOL)v {
    _inFavoritesView = v;
    [self refreshFavoriteState];
}

- (void)refreshFavoriteState {
    BOOL fav = _bundleID.length && [[MPFavoritesStore sharedStore] isFavorite:_bundleID];
    NSImage *img;
    NSColor *tint;
    if (_inFavoritesView) {
        img  = MPXMarkImage();
        tint = [NSColor labelColor];
    } else {
        img  = MPStarImage(fav);
        tint = fav ? [NSColor systemYellowColor] : [NSColor labelColor];
    }
    _starBtn.image = img;
    _starBtn.contentTintColor = tint;
    [self _updateStarVisibility];
}

- (void)_updateStarVisibility {
    if (!_bundleID.length) { _starBtn.hidden = YES; return; }
    if (_inFavoritesView) {
        _starBtn.hidden = !_mouseInside;
        return;
    }
    BOOL fav = [[MPFavoritesStore sharedStore] isFavorite:_bundleID];
    _starBtn.hidden = !fav && !_mouseInside;
}

- (void)_starClicked:(id __unused)sender {
    if (!_bundleID.length) return;
    if (_inFavoritesView) {
        [[MPFavoritesStore sharedStore] removeFavorite:_bundleID];
    } else {
        [[MPFavoritesStore sharedStore] toggleFavorite:_bundleID];
    }
    [self refreshFavoriteState];
}

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _label.stringValue = t ?: @"";
}

- (void)setIconImage:(NSImage *)image {
    _iconImage = image;
    _iconView.image = image;
}

- (void)setIsSelected:(BOOL)sel {
    _isSelected = sel;
    [self _refreshBackground];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:(NSTrackingMouseEnteredAndExited |
                 NSTrackingActiveAlways |
                 NSTrackingInVisibleRect)
        owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *__unused)e {
    if (MPOverlayHoverLockActive()) return;  // category list is open on top
    _mouseInside = YES;
    [self _refreshBackground];
    [self _updateStarVisibility];
}
- (void)mouseExited:(NSEvent *__unused)e {
    _mouseInside = NO;
    _fadeNextRefresh = YES;
    [self _refreshBackground];
    [self _updateStarVisibility];
}

- (void)forceClearHover {
    if (_mouseInside) {
        _mouseInside = NO;
        _fadeNextRefresh = YES;
        [self _refreshBackground];
        [self _updateStarVisibility];
    }
}

- (void)_refreshBackground {
    MPApplyAppCellBackground(self, _isSelected, _mouseInside, _fadeNextRefresh);
    _fadeNextRefresh = NO;
}

- (void)mouseDown:(NSEvent *)event {
    _mouseDownEvent = event;
    _droppedAway = NO;
}

- (void)mouseDragged:(NSEvent *)event {
    if (!self.bundleID.length) return;
    if (_dragStarted) return;
    _dragStarted = YES;

    NSPasteboardItem *pbi = [[NSPasteboardItem alloc] init];
    [pbi setString:self.bundleID forType:kMPAppDragPasteboardType];
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:pbi];
    NSImage *icon = _iconView.image ?: [NSImage imageWithSystemSymbolName:@"app"
                                                accessibilityDescription:nil];
    NSRect dragFrame = NSMakeRect(0, 0, kGridIconSide, kGridIconSide);
    [item setDraggingFrame:dragFrame contents:icon];
    MPDragSuppressArm();
    self.wantsLayer = YES;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.15;
        self.animator.alphaValue = 0.3;
        self.layer.transform = CATransform3DMakeScale(0.95, 0.95, 1);
    }];
    NSDraggingSession *session =
        [self beginDraggingSessionWithItems:@[item]
                                      event:_mouseDownEvent ?: event
                                     source:self];
    session.animatesToStartingPositionsOnCancelOrFail = NO;
    _droppedAway = YES;
}

- (void)mouseUp:(NSEvent *__unused)event {
    BOOL wasDrag = _dragStarted;
    _dragStarted = NO;
    _mouseDownEvent = nil;
    if (wasDrag || _droppedAway) return;
    if (MPDragSuppressActive()) return;
    if (self.onActivate) self.onActivate();
}

#pragma mark NSDraggingSource

- (NSDragOperation)draggingSession:(NSDraggingSession *__unused)session
    sourceOperationMaskForDraggingContext:(NSDraggingContext __unused)ctx {
    return NSDragOperationGeneric | NSDragOperationMove;
}

- (void)draggingSession:(NSDraggingSession *__unused)session
           endedAtPoint:(NSPoint __unused)pt
              operation:(NSDragOperation __unused)op {
    MPDragSuppressArm();
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.15;
        self.animator.alphaValue = 1.0;
        self.layer.transform = CATransform3DIdentity;
    }];
}
@end

#pragma mark - MPGridRow

@implementation MPGridRow
- (instancetype)init {
    if ((self = [super init])) {
        self.orientation = NSUserInterfaceLayoutOrientationHorizontal;
        self.alignment = NSLayoutAttributeTop;
        self.spacing = kGridHGap;
        // Cells carry their own fixed width — Fill avoids fighting that
        // constraint (FillEqually would try to expand each to the row width).
        self.distribution = NSStackViewDistributionFill;
        self.edgeInsets = NSEdgeInsetsMake(kGridVGap / 2.0, 0, kGridVGap / 2.0, 0);
        self.translatesAutoresizingMaskIntoConstraints = NO;
    }
    return self;
}
- (void)setCells:(NSArray<MPGridCell *> *)cells {
    for (NSView *v in [self.arrangedSubviews copy]) {
        [self removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (MPGridCell *c in cells) [self addArrangedSubview:c];
}
@end
