// LauncherView+Apps.m — the Applications panes (Favorites / All Apps /
// Category): building list rows & grid cells, keyboard selection model,
// filtering / sorting, and the main-column rebuild pipeline.
#import "LauncherView_Internal.h"
#import "AppCatalog.h"
#import "Favorites.h"
@import QuartzCore;

@implementation LauncherView (Apps)

#pragma mark - Row management

- (void)_rebuildRows {
    MPStackViewRemoveAllArrangedSubviews(_stack);
    [_rows removeAllObjects];

    // Empty Favorites view — render a hint instead of a blank panel.
    if (_sidebarSelection.kind == MPSidebarKindFavorites
        && _displayed.count == 0) {
        [self _appendBackRow];  // no-op when not in a folder
        [self _appendFavoritesPlaceholder];
        _selectedIndex = -1;
        [self _refreshSelection];
        return;
    }

    // Favorites is always rendered as a grid — list view would defeat the
    // "icons you instantly recognise" purpose of a pin shelf.
    BOOL useGrid = (_viewMode == MPViewModeGrid)
                || (_sidebarSelection.kind == MPSidebarKindFavorites);
    if (useGrid) {
        [self _rebuildAsGrid];
    } else {
        [self _rebuildAsList];
    }

    // No auto-selection — keyboard only. Arrow keys will set it on demand.
    _selectedIndex = -1;
    [self _refreshSelection];
}

- (void)_appendFavoritesPlaceholder {
    MPAddLauncherPaneEmptyHint(_stack, @"star",
        @"Time to pick your favorites!\n\n"
        "Open All Applications, hover over an app,\n"
        "and click the ☆ next to its icon to pin it here.",
        NO);
    // Not added to _rows — non-selectable, non-navigable.
}

// Reusable callback factory — wraps AppInfo activation so both list rows and
// grid cells get identical behavior (folder drill-down vs onActivate URL).
- (void (^)(void))_activationFor:(AppInfo *)item {
    __weak typeof(self) weakSelf = self;
    AppInfo *captured = item;
    return ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        if (captured.isFolder) {
            self2->_currentFolder = captured;
            [self2 _refilter];
        } else if (self2.onActivate) {
            self2.onActivate(captured.url);
        }
    };
}

- (void)_appendBackRow {
    if (!_showingBackRow) return;
    __weak typeof(self) weakSelf = self;
    MPAppRow *back = [[MPAppRow alloc] init];
    back.titleText = [NSString stringWithFormat:@"← %@", _currentFolder.displayName];
    if (@available(macOS 11.0, *)) {
        back.iconImage = [NSImage imageWithSystemSymbolName:@"chevron.left.circle"
                                   accessibilityDescription:nil];
    }
    back.onActivate = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        self2->_currentFolder = nil;
        [self2 _refilter];
    };
    [_stack addArrangedSubview:back];
    [back.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;
    [_rows addObject:back];
}

- (void)_rebuildAsList {
    [self _appendBackRow];
    BOOL inFavorites = (_sidebarSelection.kind == MPSidebarKindFavorites);
    for (AppInfo *item in _displayed) {
        MPAppRow *row = [[MPAppRow alloc] init];
        row.titleText = item.displayName;
        row.iconImage = item.icon;
        row.onActivate = [self _activationFor:item];
        if (!item.isFolder) {
            row.bundleID = item.bundleID;
            row.inFavoritesView = inFavorites;
        }
        [_stack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_stack.widthAnchor].active = YES;
        [_rows addObject:row];
    }
}

// Compute how many cells fit per row at the current stack width (which is
// content width minus scroller inset — see kScrollerInset).
- (NSInteger)_gridColumnsPerRow {
    CGFloat avail = NSWidth(_scrollView.contentView.bounds) - kScrollerInset;
    if (avail < kGridCellWidth) avail = kLauncherWidth - kSidebarWidth - 40;  // sane fallback
    NSInteger cols = (NSInteger)floor((avail + kGridHGap) / (kGridCellWidth + kGridHGap));
    return MAX(1, cols);
}

- (void)_rebuildAsGrid {
    [self _appendBackRow];
    NSInteger cols = [self _gridColumnsPerRow];

    NSMutableArray<MPGridCell *> *pending = [NSMutableArray array];

    void (^flushRow)(void) = ^{
        if (pending.count == 0) return;
        MPGridRow *gridRow = [[MPGridRow alloc] init];
        [gridRow setCells:pending];
        [self->_stack addArrangedSubview:gridRow];
        [gridRow.leadingAnchor constraintEqualToAnchor:self->_stack.leadingAnchor].active = YES;
        for (MPGridCell *c in pending) [self->_rows addObject:c];
        [pending removeAllObjects];
    };

    BOOL inFavorites = (_sidebarSelection.kind == MPSidebarKindFavorites);
    for (AppInfo *item in _displayed) {
        MPGridCell *cell = [[MPGridCell alloc] init];
        cell.titleText = item.displayName;
        cell.iconImage = item.icon;
        cell.onActivate = [self _activationFor:item];
        if (!item.isFolder) {
            cell.bundleID = item.bundleID;
            cell.inFavoritesView = inFavorites;
        }
        [pending addObject:cell];
        if ((NSInteger)pending.count >= cols) flushRow();
    }
    flushRow();
}

- (BOOL)_isSelectable:(NSView *)v {
    return [v isKindOfClass:[MPAppRow class]] || [v isKindOfClass:[MPGridCell class]];
}

- (void)_setSelectedIndex:(NSInteger)idx scroll:(BOOL)scroll {
    if (idx < 0 || idx >= (NSInteger)_rows.count) return;
    // Snap to nearest selectable if we landed on a header.
    if (![self _isSelectable:_rows[idx]]) {
        NSInteger snapped = [self _nextSelectableFrom:idx direction:1];
        if (snapped < 0) snapped = [self _nextSelectableFrom:idx direction:-1];
        if (snapped < 0) return;
        idx = snapped;
    }
    if (idx == _selectedIndex) return;
    _selectedIndex = idx;
    [self _refreshSelection];
    if (scroll) [self _scrollSelectionIntoView];
}

- (void)_refreshSelection {
    for (NSUInteger i = 0; i < _rows.count; i++) {
        NSView *v = _rows[i];
        BOOL sel = ((NSInteger)i == _selectedIndex);
        if ([v isKindOfClass:[MPAppRow class]])         ((MPAppRow *)v).isSelected   = sel;
        else if ([v isKindOfClass:[MPGridCell class]])  ((MPGridCell *)v).isSelected = sel;
    }
}

// Returns next selectable row index in `direction` (±1) starting from `from`,
// or -1 if none. Headers are skipped.
- (NSInteger)_nextSelectableFrom:(NSInteger)from direction:(NSInteger)dir {
    NSInteger i = from;
    while (i >= 0 && i < (NSInteger)_rows.count) {
        if ([self _isSelectable:_rows[i]]) return i;
        i += dir;
    }
    return -1;
}

- (void)_scrollSelectionIntoView {
    if (_selectedIndex < 0 || _selectedIndex >= (NSInteger)_rows.count) return;
    NSView *row = _rows[_selectedIndex];
    NSRect frameInClip = [row.superview convertRect:row.frame toView:_scrollView.contentView];
    NSRect visible = _scrollView.contentView.documentVisibleRect;
    if (NSMinY(frameInClip) < NSMinY(visible)) {
        [_scrollView.contentView scrollToPoint:NSMakePoint(0, NSMinY(frameInClip))];
        [_scrollView reflectScrolledClipView:_scrollView.contentView];
    } else if (NSMaxY(frameInClip) > NSMaxY(visible)) {
        [_scrollView.contentView scrollToPoint:
            NSMakePoint(0, NSMaxY(frameInClip) - visible.size.height)];
        [_scrollView reflectScrolledClipView:_scrollView.contentView];
    }
}

#pragma mark - Filtering / navigation

- (void)_refilter {
    // Dedicated tool panes have their own row classes and scroll views — the
    // apps pipeline (filter + sort + AppInfo rows) doesn't apply. Each pane
    // has its own in-pane search field, so the query filters that pane's
    // rows in place (it does NOT snap to global app search like the apps
    // panes do).
    switch (_sidebarSelection.kind) {
        case MPSidebarKindClipboard:
            [self _rebuildClipboardRows];
            return;
        case MPSidebarKindAppAnalyzer:
            [self _rebuildAppAnalyzerRows];
            return;
        case MPSidebarKindTerminal:
            [self _rebuildTerminalRows];
            return;
        case MPSidebarKindSnippets:
            [self _rebuildSnippetRows];
            return;
        default:
            break;
    }

    NSArray<AppInfo *> *base;

    if (_currentFolder) {
        base = _currentFolder.children ?: @[];
        _showingBackRow = YES;
        base = [self _sortItems:base mode:_sortMode];
    } else {
        // Sidebar selection drives the base list.
        BOOL applySort = YES;
        switch (_sidebarSelection.kind) {
            case MPSidebarKindFavorites:
                base = [self _favoritesApps];
                // User-curated order beats sort — don't re-sort.
                applySort = NO;
                break;
            case MPSidebarKindAll:
            default:
                // Category popup (nil = all). When a category is active we
                // flatten the catalog to just that category's apps.
                if (_activeCategory.length) {
                    base = [self _flatAppsInCategory:_activeCategory];
                } else {
                    base = [AppCatalog sharedCatalog].apps ?: @[];
                }
                break;
        }
        _showingBackRow = NO;
        if (applySort) base = [self _sortItems:base mode:_sortMode];
    }

    base = MPFilterAppInfosBySearchQuery(base, _searchQuery);

    _displayed = base;
    [self _rebuildRows];
    if (!_liveReorderIDs && !_preserveScroll) {
        [_scrollView.contentView scrollToPoint:NSZeroPoint];
        [_scrollView reflectScrolledClipView:_scrollView.contentView];
    }
}

// Redistribute the existing MPGridCell views from _rows into the existing
// MPGridRow containers to match the current _rows order. No views are
// created or destroyed — only detached and re-attached.
- (void)_redistributeCellsInPlace {
    NSInteger cols = [self _gridColumnsPerRow];

    NSMutableArray<MPGridRow *> *gridRows = [NSMutableArray array];
    for (NSView *sv in _stack.arrangedSubviews) {
        if ([sv isKindOfClass:[MPGridRow class]])
            [gridRows addObject:(MPGridRow *)sv];
    }
    if (gridRows.count == 0) return;

    // Detach every cell from its current row.
    for (NSView *cell in _rows) {
        if (![cell isKindOfClass:[MPGridCell class]]) continue;
        NSView *parent = cell.superview;
        if (parent && [parent isKindOfClass:[MPGridRow class]]) {
            [(NSStackView *)parent removeArrangedSubview:cell];
            [cell removeFromSuperview];
        }
    }

    // Re-add cells in _rows order, distributing across grid rows.
    NSUInteger cellIdx = 0;
    for (NSView *cell in _rows) {
        if (![cell isKindOfClass:[MPGridCell class]]) continue;
        NSInteger rowIdx = (NSInteger)cellIdx / cols;
        if (rowIdx >= (NSInteger)gridRows.count) break;
        [gridRows[rowIdx] addArrangedSubview:cell];
        cellIdx++;
    }
}

// Resolve bundle IDs to AppInfo via the catalog. During live reorder,
// uses _liveReorderIDs instead of the store so the grid reflects the
// in-progress order without writing to NSUserDefaults every frame.
- (NSArray<AppInfo *> *)_favoritesApps {
    NSArray<NSString *> *ids = _liveReorderIDs
        ? _liveReorderIDs
        : [MPFavoritesStore sharedStore].bundleIDs;
    if (ids.count == 0) return @[];
    NSMutableDictionary<NSString *, AppInfo *> *index = [NSMutableDictionary dictionary];
    MPVisitLeafApps([AppCatalog sharedCatalog].apps, ^(AppInfo *item) {
        if (item.bundleID.length) index[item.bundleID] = item;
    });

    NSMutableArray<AppInfo *> *out = [NSMutableArray array];
    for (NSString *bid in ids) {
        AppInfo *info = index[bid];
        if (info) [out addObject:info];
    }
    return out;
}

// Flatten catalog and keep apps whose category matches. Folders themselves
// are dropped — when filtering by category we want individual apps regardless
// of which folder they live in.
- (NSArray<AppInfo *> *)_flatAppsInCategory:(NSString *)category {
    if (!category.length) return @[];
    NSMutableArray<AppInfo *> *out = [NSMutableArray array];
    MPVisitLeafApps([AppCatalog sharedCatalog].apps, ^(AppInfo *item) {
        NSString *cat = item.category.length ? item.category : @"Other";
        if ([cat isEqualToString:category]) [out addObject:item];
    });
    return out;
}

- (NSArray<AppInfo *> *)_sortItems:(NSArray<AppInfo *> *)items mode:(MPSortMode)mode {
    NSComparator cmp;
    switch (mode) {
        case MPSortModeLastOpened:
            cmp = ^NSComparisonResult(AppInfo *a, AppInfo *b) {
                // Most-recently-used first. Nil dates sort to the bottom.
                NSDate *da = a.lastUsedDate, *db = b.lastUsedDate;
                if (!da && !db) return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
                if (!da) return NSOrderedDescending;
                if (!db) return NSOrderedAscending;
                return [db compare:da];
            };
            break;
        case MPSortModeAlphabetical:
        default:
            cmp = ^NSComparisonResult(AppInfo *a, AppInfo *b) {
                return [a.displayName localizedCaseInsensitiveCompare:b.displayName];
            };
            break;
    }
    return [items sortedArrayUsingComparator:cmp];
}

- (void)_sortModeChanged:(NSSegmentedControl *)sender {
    _sortMode = (MPSortMode)sender.selectedSegment;
    [[NSUserDefaults standardUserDefaults] setInteger:_sortMode forKey:kSortModeDefaultsKey];
    [self _refilter];
}

- (void)_viewModeChanged:(NSSegmentedControl *)sender {
    MPViewMode prev = _viewMode;
    _viewMode = (MPViewMode)sender.selectedSegment;
    if (prev == _viewMode) return;
    [[NSUserDefaults standardUserDefaults] setInteger:_viewMode forKey:kViewModeDefaultsKey];
    [self _rebuildRows];
    [_scrollView.contentView scrollToPoint:NSZeroPoint];
    [_scrollView reflectScrolledClipView:_scrollView.contentView];
}

@end
