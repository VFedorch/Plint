// LauncherView.m — core scaffolding for the launcher panel.
//
// This file owns the view's construction (init / -_buildUI / layout), the
// catalog/notification wiring, and the ivar storage declared in
// LauncherView_Internal.h. All feature behaviour lives in granular
// categories, one functional area per file:
//
//   LauncherView+Apps.m       Favorites / All Apps / Category panes,
//                             rows + grid, filtering, sorting, navigation.
//   LauncherView+Sidebar.m    sidebar build, category popup, chrome state.
//   LauncherView+Settings.m   preview-types settings panel + pane swapping.
//   LauncherView+Clipboard.m  Clipboard history tool pane.
//   LauncherView+AppAnalyzer.m  App Analyzer tool pane.
//   LauncherView+Terminal.m   Terminal History tool pane.
//   LauncherView+Keyboard.m   keyDown handling / focus model.
//   LauncherView+DragDrop.m   drag-to-favorites + live reorder.
//
// Small self-contained view classes live in their own files too
// (AppRowViews, SidebarViews, ClipboardRowView, SettingsRowView,
// TerminalRowView, AppAnalyzerRowView) and shared vocabulary in
// LauncherShared.{h,m}.
#import "LauncherView_Internal.h"
#import "AppCatalog.h"
#import "Favorites.h"
#import "Foundation.h"
#import "ClipboardMonitor.h"
@import QuartzCore;

@implementation LauncherView

- (instancetype)init {
    return [self initWithHeight:0];
}

- (instancetype)initWithHeight:(CGFloat)height {
    CGFloat h = (height > 0) ? height : kLauncherHeight;
    if (h < kLauncherMinHeight) h = kLauncherMinHeight;
    if (h > kLauncherMaxHeight) h = kLauncherMaxHeight;
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kLauncherWidth, h)])) {
        _rows = [NSMutableArray array];
        _sidebarRows = [NSMutableArray array];
        _sidebarSelection = [MPSidebarSelection favorites];
        // -1 means "no selection" — we deliberately don't pre-highlight
        // the first row on open; selection is for keyboard navigation only.
        _selectedIndex = -1;
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        _sortMode = (MPSortMode)[d integerForKey:kSortModeDefaultsKey];
        // Migration: drop legacy MPSortModeInstalled (value 3) → snap to Name.
        if (_sortMode < 0 || _sortMode > MPSortModeLastOpened) {
            _sortMode = MPSortModeAlphabetical;
            [d setInteger:_sortMode forKey:kSortModeDefaultsKey];
        }
        _viewMode = (MPViewMode)[d integerForKey:kViewModeDefaultsKey];
        if (_viewMode != MPViewModeList && _viewMode != MPViewModeGrid) {
            _viewMode = MPViewModeList;
        }
        [self _buildUI];
        [self _wireCatalog];
        [self registerForDraggedTypes:@[kMPAppDragPasteboardType]];
    }
    return self;
}

- (void)_buildUI {
    self.wantsLayer = YES;

    // NSPopUpButton can't reliably open its menu while we're already inside
    // NSMenu modal tracking (nested popup menu sessions don't compose well).
    // Use a segmented control instead — all options are visible and a single
    // click directly selects, no nested menu needed.
    NSArray<NSString *> *sortLabels = @[@"Name", @"Recent"];
    _sortSelector = [NSSegmentedControl segmentedControlWithLabels:sortLabels
                                                      trackingMode:NSSegmentSwitchTrackingSelectOne
                                                            target:self
                                                            action:@selector(_sortModeChanged:)];
    _sortSelector.translatesAutoresizingMaskIntoConstraints = NO;
    _sortSelector.segmentStyle = NSSegmentStyleRounded;
    _sortSelector.selectedSegment = (_sortMode >= 0 && _sortMode < (NSInteger)sortLabels.count)
        ? _sortMode : 0;
    // Inside the NSMenu modal-tracking loop the host window isn't key, so
    // AppKit draws the selected segment in its desaturated/inactive state
    // (looks dead, no accent). Explicitly tinting the selected bezel with the
    // theme accent restores the system look and keeps it consistent with the
    // rest of Plint. (selectedSegmentBezelColor is 12.2+; we target 12.0.)
    if (@available(macOS 12.2, *)) {
        _sortSelector.selectedSegmentBezelColor = MPColorAccent();
    }
    [self addSubview:_sortSelector];

    // View-mode selector — list vs grid. Uses SF Symbols so the row stays
    // compact next to the sort selector.
    _viewSelector = [[NSSegmentedControl alloc] init];
    _viewSelector.translatesAutoresizingMaskIntoConstraints = NO;
    _viewSelector.segmentStyle = NSSegmentStyleRounded;
    _viewSelector.trackingMode = NSSegmentSwitchTrackingSelectOne;
    _viewSelector.segmentCount = 2;
    if (@available(macOS 11.0, *)) {
        [_viewSelector setImage:[NSImage imageWithSystemSymbolName:@"list.bullet"
                                          accessibilityDescription:@"List"]
                     forSegment:0];
        [_viewSelector setImage:[NSImage imageWithSystemSymbolName:@"square.grid.2x2"
                                          accessibilityDescription:@"Grid"]
                     forSegment:1];
    } else {
        [_viewSelector setLabel:@"List" forSegment:0];
        [_viewSelector setLabel:@"Grid" forSegment:1];
    }
    [_viewSelector setWidth:32 forSegment:0];
    [_viewSelector setWidth:32 forSegment:1];
    _viewSelector.selectedSegment = _viewMode;
    _viewSelector.target = self;
    _viewSelector.action = @selector(_viewModeChanged:);
    if (@available(macOS 12.2, *)) {
        _viewSelector.selectedSegmentBezelColor = MPColorAccent();
    }
    [self addSubview:_viewSelector];

    // ── Sidebar (left column) ───────────────────────────────────────────────
    _sidebarStack = [[MPFlippedStackView alloc] init];
    _sidebarStack.translatesAutoresizingMaskIntoConstraints = NO;
    _sidebarStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _sidebarStack.alignment = NSLayoutAttributeLeading;
    _sidebarStack.spacing = 2;
    _sidebarStack.distribution = NSStackViewDistributionFill;

    // Rounded "card" behind the sidebar + gear footer — gives the left column
    // a distinct surface with a border + corner radius, like the macOS System
    // Settings sidebar, instead of blending into the launcher background.
    _sidebarCard = [[NSView alloc] init];
    _sidebarCard.translatesAutoresizingMaskIntoConstraints = NO;
    _sidebarCard.wantsLayer = YES;
    // Radius matches the search field's rounded bezel so the two read as a set.
    _sidebarCard.layer.cornerRadius = kSearchFieldCornerRadius;
    _sidebarCard.layer.borderWidth = 1;
    // Faint fill separates the navigation column from the content pane (the
    // way System Settings gives its sidebar a distinct material). The fill is
    // per-appearance (darkens in light, lightens in dark). Re-resolved in
    // -viewDidChangeEffectiveAppearance along with the border so both track
    // light/dark switches instead of freezing the launch-time color.
    _sidebarCard.layer.backgroundColor =
        MPResolvedCGColor(MPColorSidebarCardFill(), self);
    _sidebarCard.layer.borderColor = MPResolvedCGColor(MPColorCardBorder(), self);
    // Very soft drop shadow — barely visible, but lifts the card off the
    // content like the Finder/System Settings source list (most noticeable in
    // the light theme). masksToBounds must stay off for the shadow to show.
    _sidebarCard.layer.shadowColor = [NSColor blackColor].CGColor;
    _sidebarCard.layer.shadowOpacity = 0.12;
    _sidebarCard.layer.shadowRadius = 8;
    _sidebarCard.layer.shadowOffset = CGSizeMake(0, -1);
    [self addSubview:_sidebarCard];

    _sidebarScroll = [[NSScrollView alloc] init];
    _sidebarScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _sidebarScroll.hasVerticalScroller = YES;
    _sidebarScroll.drawsBackground = NO;
    _sidebarScroll.verticalScrollElasticity = NSScrollElasticityNone;
    _sidebarScroll.automaticallyAdjustsContentInsets = NO;
    _sidebarScroll.contentInsets = NSEdgeInsetsZero;
    _sidebarScroll.documentView = _sidebarStack;
    _sidebarScroll.wantsLayer = YES;
    _sidebarScroll.layer.backgroundColor = NSColor.clearColor.CGColor;
    [_sidebarCard addSubview:_sidebarScroll];

    // Gear footer — pinned underneath the sidebar scroll so it stays
    // visible regardless of the scrollable category list above it.
    _settingsButton = [[MPSidebarFooterButton alloc] init];
    _settingsButton.titleText = @"Settings";
    if (@available(macOS 11.0, *)) {
        _settingsButton.iconImage =
            [NSImage imageWithSystemSymbolName:@"gearshape"
                      accessibilityDescription:@"Preview Settings"];
    }
    __weak typeof(self) weakSelfBtn = self;
    _settingsButton.onActivate = ^{
        __strong typeof(weakSelfBtn) self2 = weakSelfBtn;
        if (!self2) return;
        [self2 _toggleSettingsMode];
    };
    // Lives inside the sidebar card (pinned to its bottom) so it reads as part
    // of the card, not floating on the launcher background behind it.
    [_sidebarCard addSubview:_settingsButton];

    // ── Main column ─────────────────────────────────────────────────────────
    _stack = [[MPFlippedStackView alloc] init];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    _stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _stack.alignment = NSLayoutAttributeLeading;
    _stack.spacing = 0;
    _stack.distribution = NSStackViewDistributionFill;
    _stack.edgeInsets = NSEdgeInsetsMake(0, 0, 0, 0);

    _scrollView = [[NSScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.hasVerticalScroller = YES;
    _scrollView.drawsBackground = NO;
    _scrollView.verticalScrollElasticity = NSScrollElasticityNone;
    _scrollView.automaticallyAdjustsContentInsets = NO;
    _scrollView.contentInsets = NSEdgeInsetsZero;
    _scrollView.documentView = _stack;
    [self addSubview:_scrollView];

    // ── Settings panel (right pane, hidden until toggled) ───────────────
    _settingsStack = [[MPFlippedStackView alloc] init];
    _settingsStack.translatesAutoresizingMaskIntoConstraints = NO;
    _settingsStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _settingsStack.alignment = NSLayoutAttributeLeading;
    _settingsStack.spacing = 4;
    _settingsStack.distribution = NSStackViewDistributionFill;
    _settingsStack.edgeInsets = NSEdgeInsetsMake(8, 8, 8, 8);

    _settingsScroll = [[NSScrollView alloc] init];
    _settingsScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _settingsScroll.hasVerticalScroller = YES;
    _settingsScroll.drawsBackground = NO;
    _settingsScroll.verticalScrollElasticity = NSScrollElasticityNone;
    _settingsScroll.automaticallyAdjustsContentInsets = NO;
    _settingsScroll.contentInsets = NSEdgeInsetsZero;
    _settingsScroll.documentView = _settingsStack;
    _settingsScroll.hidden = YES;
    [self addSubview:_settingsScroll];

    // ── Clipboard panel (right pane, hidden until selected) ─────────────
    _clipboardStack = [[MPFlippedStackView alloc] init];
    _clipboardStack.translatesAutoresizingMaskIntoConstraints = NO;
    _clipboardStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _clipboardStack.alignment = NSLayoutAttributeLeading;
    _clipboardStack.spacing = 2;
    _clipboardStack.distribution = NSStackViewDistributionFill;
    _clipboardStack.edgeInsets = NSEdgeInsetsMake(4, 0, 4, 0);

    _clipboardScroll = [[NSScrollView alloc] init];
    _clipboardScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _clipboardScroll.hasVerticalScroller = YES;
    _clipboardScroll.drawsBackground = NO;
    _clipboardScroll.verticalScrollElasticity = NSScrollElasticityNone;
    _clipboardScroll.automaticallyAdjustsContentInsets = NO;
    _clipboardScroll.contentInsets = NSEdgeInsetsZero;
    _clipboardScroll.documentView = _clipboardStack;
    _clipboardScroll.hidden = YES;
    [self addSubview:_clipboardScroll];
    _clipboardRows = [NSMutableArray array];

    // ── App Analyzer panel (right pane, hidden until selected) ──────────
    _appAnalyzerStack = [[MPFlippedStackView alloc] init];
    _appAnalyzerStack.translatesAutoresizingMaskIntoConstraints = NO;
    _appAnalyzerStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _appAnalyzerStack.alignment = NSLayoutAttributeLeading;
    _appAnalyzerStack.spacing = 0;
    _appAnalyzerStack.distribution = NSStackViewDistributionFill;
    _appAnalyzerStack.edgeInsets = NSEdgeInsetsMake(0, 0, 4, 0);

    _appAnalyzerScroll = [[NSScrollView alloc] init];
    _appAnalyzerScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _appAnalyzerScroll.hasVerticalScroller = YES;
    _appAnalyzerScroll.drawsBackground = NO;
    _appAnalyzerScroll.verticalScrollElasticity = NSScrollElasticityNone;
    _appAnalyzerScroll.automaticallyAdjustsContentInsets = NO;
    _appAnalyzerScroll.contentInsets = NSEdgeInsetsZero;
    _appAnalyzerScroll.documentView = _appAnalyzerStack;
    _appAnalyzerScroll.hidden = YES;
    [self addSubview:_appAnalyzerScroll];
    _appAnalyzerRows = [NSMutableArray array];

    // ── Terminal History panel (right pane, hidden until selected) ──────
    _terminalStack = [[MPFlippedStackView alloc] init];
    _terminalStack.translatesAutoresizingMaskIntoConstraints = NO;
    _terminalStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _terminalStack.alignment = NSLayoutAttributeLeading;
    _terminalStack.spacing = 1;
    _terminalStack.distribution = NSStackViewDistributionFill;
    _terminalStack.edgeInsets = NSEdgeInsetsMake(4, 0, 4, 0);

    _terminalScroll = [[NSScrollView alloc] init];
    _terminalScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _terminalScroll.hasVerticalScroller = YES;
    _terminalScroll.drawsBackground = NO;
    _terminalScroll.verticalScrollElasticity = NSScrollElasticityNone;
    _terminalScroll.automaticallyAdjustsContentInsets = NO;
    _terminalScroll.contentInsets = NSEdgeInsetsZero;
    _terminalScroll.documentView = _terminalStack;
    _terminalScroll.hidden = YES;
    [self addSubview:_terminalScroll];
    _terminalRows = [NSMutableArray array];

    // ── Snippets panel (right pane, hidden until selected) ──────────────
    // A toolbar row (category filter + Add-new button) sits above the list.
    [self _buildSnippetsChrome];

    _snippetStack = [[MPFlippedStackView alloc] init];
    _snippetStack.translatesAutoresizingMaskIntoConstraints = NO;
    _snippetStack.orientation = NSUserInterfaceLayoutOrientationVertical;
    _snippetStack.alignment = NSLayoutAttributeLeading;
    _snippetStack.spacing = 2;
    _snippetStack.distribution = NSStackViewDistributionFill;
    _snippetStack.edgeInsets = NSEdgeInsetsMake(4, 0, 4, 0);

    _snippetScroll = [[NSScrollView alloc] init];
    _snippetScroll.translatesAutoresizingMaskIntoConstraints = NO;
    _snippetScroll.hasVerticalScroller = YES;
    _snippetScroll.drawsBackground = NO;
    _snippetScroll.verticalScrollElasticity = NSScrollElasticityNone;
    _snippetScroll.automaticallyAdjustsContentInsets = NO;
    _snippetScroll.contentInsets = NSEdgeInsetsZero;
    _snippetScroll.documentView = _snippetStack;
    _snippetScroll.hidden = YES;
    [self addSubview:_snippetScroll];
    _snippetRows = [NSMutableArray array];

    // Snippet creation UI is intentionally absent — see the header comment
    // in LauncherView+Snippets.m. The pane stays read-only for now.

    // ── Category dropdown — inline category filter for All Apps; sits in the
    // tools row next to the sort selector. Uses a custom overlay list because
    // NSPopUpButton's menu won't open inside NSMenu modal tracking. Hidden
    // unless the All Apps source is active. ────────────────────────────────
    _categoryPopup = [[MPCategoryDropdown alloc] init];
    __weak typeof(self) weakSelfCat = self;
    _categoryPopup.onSelect = ^(NSString *cat) {
        __strong typeof(weakSelfCat) self2 = weakSelfCat;
        if (!self2) return;
        self2->_activeCategory = cat;
        [self2 _refilter];
    };
    [self addSubview:_categoryPopup];

    // Overlay lists for both dropdowns — mounted on top of everything (after
    // all panes), sized and positioned relative to their buttons in -layout.
    [self addSubview:_categoryPopup.overlay positioned:NSWindowAbove relativeTo:nil];
    [self addSubview:_snippetCategoryPopup.overlay positioned:NSWindowAbove relativeTo:nil];

    [NSLayoutConstraint activateConstraints:@[
        // Tools row — sort selector centered above the main column, view-mode
        // pinned right. Sits just below the reserved search strip (the floating
        // search NSPanel occupies the top kSearchStripHeight points).
        [_sortSelector.topAnchor      constraintEqualToAnchor:self.topAnchor constant:kSearchStripHeight + 4],
        [_sortSelector.centerXAnchor  constraintEqualToAnchor:_scrollView.centerXAnchor],
        [_viewSelector.centerYAnchor  constraintEqualToAnchor:_sortSelector.centerYAnchor],
        [_viewSelector.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],

        // Sidebar card — rounded outline wrapping the scroll + footer. Top is
        // aligned with the floating search field (which sits 12pt down from the
        // menu's top edge — see MPLauncherSearchPanel field top inset).
        [_sidebarCard.topAnchor      constraintEqualToAnchor:self.topAnchor      constant:12],
        [_sidebarCard.leadingAnchor  constraintEqualToAnchor:self.leadingAnchor  constant:10],
        [_sidebarCard.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor   constant:-10],
        [_sidebarCard.widthAnchor    constraintEqualToConstant:kSidebarWidth],

        // Sidebar scroll — inset inside the card so the card's rounded border
        // shows around the scrollable list.
        [_sidebarScroll.topAnchor      constraintEqualToAnchor:_sidebarCard.topAnchor      constant:6],
        [_sidebarScroll.leadingAnchor  constraintEqualToAnchor:_sidebarCard.leadingAnchor  constant:6],
        [_sidebarScroll.trailingAnchor constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:-6],
        [_sidebarScroll.bottomAnchor   constraintEqualToAnchor:_settingsButton.topAnchor   constant:-2],

        // Gear footer — pinned to the bottom of the card.
        [_settingsButton.leadingAnchor  constraintEqualToAnchor:_sidebarCard.leadingAnchor  constant:6],
        [_settingsButton.trailingAnchor constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:-6],
        [_settingsButton.bottomAnchor   constraintEqualToAnchor:_sidebarCard.bottomAnchor   constant:-6],

        // Main scroll — right of sidebar. Top is swapped between "below the
        // tools row" (apps panes) and "at the search strip" (Favorites / panes
        // without a tools row) so Favorites doesn't leave the tools-row band
        // empty above its grid. See _applyToolsVisibilityForKind:.
        [_scrollView.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_scrollView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-10],
        [_scrollView.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor    constant:-10],

        // Settings scroll — same right-pane footprint. Top is pinned below the
        // reserved search strip so the floating search field never overlaps it.
        [_settingsScroll.topAnchor      constraintEqualToAnchor:self.topAnchor          constant:kSearchStripHeight],
        [_settingsScroll.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_settingsScroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor     constant:-10],
        [_settingsScroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor       constant:-10],

        // Tool panes (clipboard / app analyzer / terminal) — no sort/view row, but
        // they still reserve the search strip so the floating field lines up
        // identically across every source.
        [_clipboardScroll.topAnchor      constraintEqualToAnchor:self.topAnchor constant:kSearchStripHeight],
        [_clipboardScroll.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_clipboardScroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor     constant:-10],
        [_clipboardScroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor       constant:-10],

        [_appAnalyzerScroll.topAnchor      constraintEqualToAnchor:self.topAnchor constant:kSearchStripHeight],
        [_appAnalyzerScroll.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_appAnalyzerScroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor     constant:-10],
        [_appAnalyzerScroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor       constant:-10],

        [_terminalScroll.topAnchor      constraintEqualToAnchor:self.topAnchor constant:kSearchStripHeight],
        [_terminalScroll.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_terminalScroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor     constant:-10],
        [_terminalScroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor       constant:-10],

        // Snippets toolbar — its own band just below the search strip, holding
        // the category filter (leading) + Add-new button (trailing). The list
        // scroll sits underneath it.
        [_snippetToolbar.topAnchor      constraintEqualToAnchor:self.topAnchor constant:kSearchStripHeight],
        [_snippetToolbar.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_snippetToolbar.trailingAnchor constraintEqualToAnchor:self.trailingAnchor     constant:-10],
        [_snippetToolbar.heightAnchor   constraintEqualToConstant:30],

        [_snippetScroll.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],
        [_snippetScroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor     constant:-10],
        [_snippetScroll.bottomAnchor   constraintEqualToAnchor:self.bottomAnchor       constant:-10],

        // Snippet category dropdown — leading edge of the toolbar.
        [_snippetCategoryPopup.leadingAnchor constraintEqualToAnchor:_snippetToolbar.leadingAnchor],
        [_snippetCategoryPopup.centerYAnchor constraintEqualToAnchor:_snippetToolbar.centerYAnchor],
        // Add-new button — trailing edge of the toolbar.
        [_snippetAddButton.trailingAnchor constraintEqualToAnchor:_snippetToolbar.trailingAnchor],
        [_snippetAddButton.centerYAnchor  constraintEqualToAnchor:_snippetToolbar.centerYAnchor],

        // Category dropdown — pinned to the leading edge of the right pane,
        // matching the snippets category filter's placement.
        [_categoryPopup.centerYAnchor  constraintEqualToAnchor:_sortSelector.centerYAnchor],
        [_categoryPopup.leadingAnchor  constraintEqualToAnchor:_sidebarCard.trailingAnchor constant:10],

        [_stack.widthAnchor         constraintEqualToAnchor:_scrollView.contentView.widthAnchor
                                                  constant:-kScrollerInset],
        [_sidebarStack.widthAnchor  constraintEqualToAnchor:_sidebarScroll.contentView.widthAnchor
                                                  constant:-kScrollerInset],
        [_settingsStack.widthAnchor constraintEqualToAnchor:_settingsScroll.contentView.widthAnchor
                                                   constant:-kScrollerInset],
        [_clipboardStack.widthAnchor constraintEqualToAnchor:_clipboardScroll.contentView.widthAnchor
                                                    constant:-kScrollerInset],
        [_appAnalyzerStack.widthAnchor constraintEqualToAnchor:_appAnalyzerScroll.contentView.widthAnchor
                                                    constant:-kScrollerInset],
        [_terminalStack.widthAnchor  constraintEqualToAnchor:_terminalScroll.contentView.widthAnchor
                                                    constant:-kScrollerInset],
        [_snippetStack.widthAnchor   constraintEqualToAnchor:_snippetScroll.contentView.widthAnchor
                                                    constant:-kScrollerInset],
    ]];

    // Swappable top for the main grid/list — see _applyToolsVisibilityForKind:.
    _scrollTopBelowTools = [_scrollView.topAnchor constraintEqualToAnchor:_sortSelector.bottomAnchor constant:6];
    _scrollTopAtStrip    = [_scrollView.topAnchor constraintEqualToAnchor:self.topAnchor constant:kSearchStripHeight + 4];
    _scrollTopBelowTools.active = YES;

    // Swappable top for the snippet list: default sits just below the toolbar;
    // while the composer is open the top is pushed down by the reserved band so
    // the list slides beneath the inline-looking form panel.
    _snippetScrollTopDefault = [_snippetScroll.topAnchor
        constraintEqualToAnchor:_snippetToolbar.bottomAnchor constant:6];
    _snippetScrollTopComposing = [_snippetScroll.topAnchor
        constraintEqualToAnchor:_snippetToolbar.bottomAnchor constant:6];  // constant updated on open
    _snippetScrollTopDefault.active = YES;

    // ── Scroll-invalidates-hover fix ──────────────────────────────────────
    // NSTrackingInVisibleRect doesn't fire enter/exit while a view scrolls
    // (cursor doesn't move in screen coords). Without help, rows that scroll
    // away while hovered stay visually highlighted (and accumulate as the
    // user scrolls back and forth). Subscribing to the clip view's bounds
    // change lets us clear all hover state synchronously on every scroll.
    MPRegisterClipBoundsHoverObserver(self, @selector(_clipBoundsChanged:),
                                      _scrollView.contentView);
    MPRegisterClipBoundsHoverObserver(self, @selector(_clipBoundsChanged:),
                                      _sidebarScroll.contentView);
    MPRegisterClipBoundsHoverObserver(self, @selector(_clipBoundsChanged:),
                                      _clipboardScroll.contentView);
    MPRegisterClipBoundsHoverObserver(self, @selector(_clipBoundsChanged:),
                                      _appAnalyzerScroll.contentView);
    MPRegisterClipBoundsHoverObserver(self, @selector(_clipBoundsChanged:),
                                      _terminalScroll.contentView);
    MPRegisterClipBoundsHoverObserver(self, @selector(_clipBoundsChanged:),
                                      _snippetScroll.contentView);
}

// Keep the category dropdown's overlay list positioned directly under its
// button. The overlay is a free-floating subview (above everything) so it
// can extend over the apps list without being clipped by a scroll view.
- (void)layout {
    [super layout];
    [self _layoutCategoryOverlay];
}

- (BOOL)handleLauncherClickAtScreenPoint:(NSPoint)screenPoint {
    if (!self.window) return NO;

    NSRect scr = NSMakeRect(screenPoint.x, screenPoint.y, 1, 1);
    NSPoint inWindow = [self.window convertRectFromScreen:scr].origin;
    NSPoint inView   = [self convertPoint:inWindow fromView:nil];

    // "Add new" snippet button — a plain NSButton, whose tracking doesn't
    // run inside the modal NSMenu loop, so trigger its action from the
    // routed click.
    if (_snippetAddButton && !_snippetAddButton.hidden) {
        NSView *hit = [self hitTest:inWindow];
        if (hit == _snippetAddButton || [hit isDescendantOf:_snippetAddButton]) {
            [_snippetAddButton performClick:nil];
            return YES;
        }
    }

    // Snippets category popup behaves identically to the apps one.
    if (_snippetCategoryPopup.isOpen) {
        if ([_snippetCategoryPopup handleListClickAtLauncherPoint:inView]) return YES;
        if ([_snippetCategoryPopup containsLauncherPoint:inView]) return NO;
        [_snippetCategoryPopup close];
    }

    if (!_categoryPopup.isOpen) return NO;
    // Click inside the open list → select that row and consume the click so it
    // doesn't fall through to the app grid underneath the overlay.
    if ([_categoryPopup handleListClickAtLauncherPoint:inView]) {
        return YES;
    }
    // Click on the dropdown button itself → let its own mouseDown toggle it.
    if ([_categoryPopup containsLauncherPoint:inView]) {
        return NO;
    }
    // Anywhere else → close the dropdown (don't consume; the menu may act on it).
    [_categoryPopup close];
    return NO;
}

- (void)handleLauncherMouseMovedAtScreenPoint:(NSPoint)screenPoint {
    BOOL appsOpen = _categoryPopup.isOpen;
    BOOL snipOpen = _snippetCategoryPopup.isOpen;
    if ((!appsOpen && !snipOpen) || !self.window) return;
    NSRect scr = NSMakeRect(screenPoint.x, screenPoint.y, 1, 1);
    NSPoint inWindow = [self.window convertRectFromScreen:scr].origin;
    NSPoint inView   = [self convertPoint:inWindow fromView:nil];
    if (appsOpen) [_categoryPopup updateListHoverAtLauncherPoint:inView];
    if (snipOpen) [_snippetCategoryPopup updateListHoverAtLauncherPoint:inView];
}

- (void)_layoutCategoryOverlay {
    [self _positionOverlayForDropdown:_categoryPopup];
    [self _positionOverlayForDropdown:_snippetCategoryPopup];
}

- (void)_positionOverlayForDropdown:(MPCategoryDropdown *)popup {
    NSView *overlay = popup.overlay;
    if (!overlay || !popup.superview) return;
    // The button's frame is in its parent's coordinate space. The category
    // popup sits directly in the launcher (apps popup) or nested inside the
    // snippet toolbar — convert to the launcher's coordinates so the overlay
    // lands right under the button regardless of which parent it has.
    NSRect btn = [self convertRect:popup.bounds fromView:popup];
    // Match the button's width so the list isn't wider than the control.
    CGFloat w = NSWidth(btn);
    CGFloat maxH = NSHeight(self.bounds) * 0.45;
    // Rows are 26pt + 1pt stack spacing, plus 8pt list edge insets (4 top/bottom).
    CGFloat h = MIN(maxH, 8 + 27 * ((CGFloat)popup.categories.count + 1));
    CGFloat x = NSMinX(btn);
    if (x + w > NSWidth(self.bounds) - 8) x = NSWidth(self.bounds) - 8 - w;
    // Below the button (view is non-flipped: smaller y = lower on screen).
    CGFloat y = NSMinY(btn) - 4 - h;
    if (y < 8) y = 8;
    overlay.frame = NSMakeRect(x, y, w, h);
}

- (void)_wireCatalog {
    AppCatalog *cat = [AppCatalog sharedCatalog];
    // Full scan runs once at app launch (main.m). Here we only rescan when the
    // on-disk .app count changed — avoids re-probing app sizes every
    // time the launcher menu opens.
    [cat refreshIfNeeded];
    [self _rebuildSidebar];
    [self _refilter];
    [self _updateChromeVisibility];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(_catalogUpdated:)
               name:AppCatalogDidUpdateNotification
             object:cat];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(_favoritesChanged:)
               name:MPFavoritesDidChangeNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(_clipboardChanged:)
               name:MPClipboardDidChangeNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(_snippetsChanged:)
               name:MPSnippetsDidChangeNotification
             object:nil];
}

- (void)_favoritesChanged:(NSNotification *__unused)note {
    if (_liveReorderIDs) return;  // suppress rebuild during live drag
    if (_suppressFavNotification) return;  // commit already handled

    if (_sidebarSelection.kind == MPSidebarKindFavorites) {
        // Viewing Favorites — the item set changed, need full rebuild.
        _preserveScroll = YES;
        [self _refilter];
        _preserveScroll = NO;
    } else {
        // Viewing All/Category/Search — item set is unchanged, just refresh
        // star icons on existing cells so there's zero visual flicker.
        for (NSView *v in _rows) {
            if ([v isKindOfClass:[MPGridCell class]])
                [(MPGridCell *)v refreshFavoriteState];
            else if ([v isKindOfClass:[MPAppRow class]])
                [(MPAppRow *)v refreshFavoriteState];
        }
    }
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    _sidebarCard.layer.backgroundColor =
        MPResolvedCGColor(MPColorSidebarCardFill(), self);
    _sidebarCard.layer.borderColor = MPResolvedCGColor(MPColorCardBorder(), self);
}

#pragma mark - Floating search panel API

- (void)applySearchQuery:(NSString *)query {
    NSString *trimmed = [query stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    NSString *next = trimmed.length ? trimmed : nil;
    if (next == _searchQuery || [next isEqualToString:_searchQuery]) return;
    _searchQuery = [next copy];
    [self _refilter];
    // After re-filtering, drop any stale selection — the user is typing, not
    // navigating. Arrow keys re-establish it on demand.
    _selectedIndex = -1;
    [self _refreshSelection];
}

- (BOOL)moveSelectionDown {
    NSInteger start = (_selectedIndex < 0) ? 0 : _selectedIndex + 1;
    NSInteger idx = [self _nextSelectableFrom:start direction:1];
    if (idx < 0) return NO;
    [self _setSelectedIndex:idx scroll:YES];
    return YES;
}

- (BOOL)moveSelectionUp {
    NSInteger start = (_selectedIndex <= 0) ? 0 : _selectedIndex - 1;
    NSInteger idx = [self _nextSelectableFrom:start direction:-1];
    if (idx < 0) return NO;
    [self _setSelectedIndex:idx scroll:YES];
    return YES;
}

- (void)activateSelection {
    // If nothing is selected yet, activate the first selectable row (Return
    // after typing a query "just runs the top hit").
    if (_selectedIndex < 0) {
        NSInteger idx = [self _nextSelectableFrom:0 direction:1];
        if (idx < 0) return;
        [self _setSelectedIndex:idx scroll:NO];
    }
    [self _activateFocusedSelection];
}

- (void)_catalogUpdated:(NSNotification *__unused)note {
    // Catalog changed → the derived app list (and its size caches) are
    // stale. Terminal history is independent of the catalog, so leave it.
    _appAnalyzerApps = nil;
    [[MPUninstallCache shared]
        noteCatalogLeafCount:[AppCatalog sharedCatalog].leafAppCount];
    [self _rebuildSidebar];
    [self _refilter];
    if (_sidebarSelection.kind == MPSidebarKindAppAnalyzer && !_settingsMode) {
        [self _rebuildAppAnalyzerRows];
    }
}

- (void)_clipBoundsChanged:(NSNotification *__unused)note {
    // Scroll moved rows under a stationary cursor — clear hover on every pane.
    MPHoverSuppressArm();
    MPForceClearHoverInViews(_rows);
    MPForceClearHoverInViews(_sidebarRows);
    MPForceClearHoverInViews(_clipboardRows);
    MPForceClearHoverInViews(_appAnalyzerRows);
    MPForceClearHoverInViews(_terminalRows);
    MPForceClearHoverInViews(_snippetRows);
    MPForceClearHoverInView(_settingsButton);
}

@end
