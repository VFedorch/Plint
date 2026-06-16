#import "BrowserTabsRowView.h"
#import "PreviewHeader.h"
#import "TabRowView.h"
#import "NewTabFooterView.h"
#import "LauncherShared.h"  // shared scroll-hover suppression guard

static const CGFloat kTabsBodyWidth  = 320.0;
static const CGFloat kMaxTabsHeight  = 480.0;
static const CGFloat kTabRowHeight   = 22.0;

@implementation BrowserTabsRowView {
    PreviewHeader *_header;
    NSTextField   *_tabCountLabel;     // "14 tabs" — sits in header's
                                        // right column, monospace, dim

    NSScrollView     *_scrollView;
    NSStackView      *_tabsStack;
    NewTabFooterView *_newTabFooter;

    NSLayoutConstraint *_scrollHeightConstraint;

    // Latest cap requested via setListMaxHeight:; 0 = no cap. Cached so we
    // can re-derive the scroll-height constraint whenever tabs change.
    CGFloat _externalMaxH;

    NSArray<BrowserTab *> *_currentTabs;
}

- (instancetype)init {
    if ((self = [super initWithFrame:NSZeroRect])) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 10;
        // Hairline border around the whole window card. labelColor wash
        // adapts to light/dark just like the row hovers and footer.
        self.layer.borderWidth = 0.5;
        [self _refreshBorder];

        _header = [[PreviewHeader alloc] init];
        __weak typeof(self) ws = self;
        _header.onClose    = ^{ if (ws.onClose)    ws.onClose(); };
        _header.onMinimize = ^{ if (ws.onMinimize) ws.onMinimize(); };
        _header.onMaximize = ^{ if (ws.onMaximize) ws.onMaximize(); };
        [self addSubview:_header];

        _tabCountLabel = [NSTextField labelWithString:@""];
        _tabCountLabel.font = [NSFont monospacedDigitSystemFontOfSize:9.5
                                                                weight:NSFontWeightRegular];
        _tabCountLabel.textColor = [NSColor tertiaryLabelColor];
        _tabCountLabel.alignment = NSTextAlignmentRight;
        _tabCountLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_tabCountLabel];

        _tabsStack = [[NSStackView alloc] init];
        _tabsStack.orientation = NSUserInterfaceLayoutOrientationVertical;
        _tabsStack.alignment = NSLayoutAttributeLeading;
        _tabsStack.spacing = 1;
        _tabsStack.translatesAutoresizingMaskIntoConstraints = NO;

        NSView *docView = [[NSView alloc] initWithFrame:NSZeroRect];
        docView.translatesAutoresizingMaskIntoConstraints = NO;
        [docView addSubview:_tabsStack];
        [NSLayoutConstraint activateConstraints:@[
            [_tabsStack.topAnchor      constraintEqualToAnchor:docView.topAnchor],
            [_tabsStack.leadingAnchor  constraintEqualToAnchor:docView.leadingAnchor],
            [_tabsStack.trailingAnchor constraintEqualToAnchor:docView.trailingAnchor],
            [_tabsStack.bottomAnchor   constraintEqualToAnchor:docView.bottomAnchor],
        ]];

        _scrollView = [[NSScrollView alloc] init];
        _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
        _scrollView.hasVerticalScroller = YES;
        _scrollView.hasHorizontalScroller = NO;
        _scrollView.autohidesScrollers = YES;
        _scrollView.drawsBackground = NO;
        _scrollView.documentView = docView;
        [self addSubview:_scrollView];

        // Scrolling moves rows under a stationary cursor, firing a burst of
        // mouseEntered events that would latch hover on several rows at once.
        // Clear hover + arm the shared suppression window on every scroll tick.
        _scrollView.contentView.postsBoundsChangedNotifications = YES;
        [[NSNotificationCenter defaultCenter]
            addObserver:self
               selector:@selector(_tabsClipBoundsChanged:)
                   name:NSViewBoundsDidChangeNotification
                 object:_scrollView.contentView];

        _newTabFooter = [[NewTabFooterView alloc] init];
        _newTabFooter.translatesAutoresizingMaskIntoConstraints = NO;
        __weak typeof(self) weakSelf = self;
        _newTabFooter.onClick = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (self2.onNewTab) self2.onNewTab();
        };
        [self addSubview:_newTabFooter];

        // Scroll view is held at its natural content height (already capped
        // at kMaxTabsHeight in setTabs:) at REQUIRED priority. We do NOT
        // let it stretch — letting it grow puts the tab list at the bottom
        // of the scroll area (default NSScrollView positions a sub-clip
        // document at the bottom in non-flipped coords), which visually
        // moves tabs away from the header. Instead, any extra cell height
        // forced by sibling equal-height is absorbed by the flexible gap
        // between scroll view and footer (see footer.top >= constraint).
        _scrollHeightConstraint = [_scrollView.heightAnchor constraintEqualToConstant:0];
        _scrollHeightConstraint.active = YES;

        [NSLayoutConstraint activateConstraints:@[
            [_header.topAnchor     constraintEqualToAnchor:self.topAnchor     constant:6],
            [_header.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:6],
            [_header.trailingAnchor constraintEqualToAnchor:_tabCountLabel.leadingAnchor constant:-6],

            // Tab-count meta sits in the header row, right-aligned; the
            // header's title field auto-truncates to fit beside it.
            [_tabCountLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            [_tabCountLabel.centerYAnchor  constraintEqualToAnchor:_header.centerYAnchor],

            [_scrollView.topAnchor      constraintEqualToAnchor:_header.bottomAnchor constant:6],
            [_scrollView.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor         constant:6],
            [_scrollView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor        constant:-6],
            [_scrollView.widthAnchor    constraintEqualToConstant:kTabsBodyWidth],

            // Footer is pinned to the bottom of the cell. The gap between
            // scroll view and footer is `>= 8` (not equal) so when sibling
            // rows force this cell taller than its natural height, the
            // slack is absorbed *between* the tab list and the "+" button,
            // not by stretching the scroll view. Result: header stays at
            // the top, "+" stays at the bottom, tabs stay glued to the
            // header — no matter how tall the row gets.
            [_newTabFooter.topAnchor      constraintGreaterThanOrEqualToAnchor:_scrollView.bottomAnchor constant:8],
            [_newTabFooter.leadingAnchor  constraintEqualToAnchor:_scrollView.leadingAnchor],
            [_newTabFooter.trailingAnchor constraintEqualToAnchor:_scrollView.trailingAnchor],
            [_newTabFooter.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor constant:-6],
        ]];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)_refreshBorder {
    self.layer.borderColor = MPResolvedCGColor(
        [[NSColor labelColor] colorWithAlphaComponent:0.10], self);
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    [self _refreshBorder];
}

- (void)_tabsClipBoundsChanged:(NSNotification *__unused)note {
    MPOnScrollClearHoverInStack(_tabsStack, [TabRowView class]);
}

#pragma mark - Properties

- (void)setTitleText:(NSString *)t {
    _titleText = [t copy];
    _header.titleText = t;
}

- (void)setTabs:(NSArray<BrowserTab *> *)tabs {
    MPStackViewRemoveAllArrangedSubviews(_tabsStack);

    __weak typeof(self) weakSelf = self;
    NSUInteger idx = 0;
    for (BrowserTab *tab in tabs) {
        TabRowView *row = [[TabRowView alloc] init];
        row.titleText = tab.title;
        row.isActive  = tab.isActive;
        // Hairline between rows; first row sits flush against the header so
        // its separator is suppressed.
        row.showsTopSeparator = (idx > 0);
        idx++;
        row.translatesAutoresizingMaskIntoConstraints = NO;

        BrowserTab *capturedTab = tab;
        row.onClick = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (self2.onTabClick) self2.onTabClick(capturedTab);
        };
        row.onClose = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (self2.onTabClose) self2.onTabClose(capturedTab);
        };

        [_tabsStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToConstant:kTabsBodyWidth].active = YES;
    }

    _currentTabs = [tabs copy];

    _tabCountLabel.stringValue = (tabs.count == 1)
        ? @"1 tab"
        : [NSString stringWithFormat:@"%lu tabs", (unsigned long)tabs.count];

    [self _recomputeScrollHeight];
}

- (void)setListMaxHeight:(CGFloat)maxH {
    _externalMaxH = maxH;
    [self _recomputeScrollHeight];
}

// Approximate non-list chrome height (title-bar header + scroll-view
// vertical insets + new-tab footer + spacings). Used to translate an
// external "preview max height" into a tab-list scroll viewport cap.
//   header 14pt + (top:6 + gap:6 + gap:8 + footer:22 + bottom:6)
static const CGFloat kBrowserTabsChromeH = 14.0 + 6.0 + 6.0 + 8.0 + 22.0 + 6.0;

- (void)_recomputeScrollHeight {
    NSUInteger count = _currentTabs.count;
    CGFloat naturalH = count * (kTabRowHeight + 1);
    // External cap (= screen/2 - menu chrome) is the source of truth when
    // present. The static kMaxTabsHeight only kicks in for early callsites
    // that haven't been wired with maxHeight yet.
    CGFloat hardCap = (_externalMaxH > 0)
        ? MAX(80.0, _externalMaxH - kBrowserTabsChromeH)
        : kMaxTabsHeight;
    _scrollHeightConstraint.constant = MIN(naturalH, hardCap);
    _scrollView.hasVerticalScroller = (naturalH > hardCap);
}

@end
