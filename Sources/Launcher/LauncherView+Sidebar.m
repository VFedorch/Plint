// LauncherView+Sidebar.m — building the sidebar (Applications / Tools
// sections), the All-Apps category popup, sidebar selection, and chrome
// (sort / view / category) visibility.
#import "LauncherView_Internal.h"
#import "AppCatalog.h"
#import "ClipboardMonitor.h"
#import "LauncherFeatures.h"
#import "SnippetStore.h"

@implementation LauncherView (Sidebar)

// Map a sidebar selection kind back to the launcher feature toggle that
// gates it (or NSNotFound for always-visible panes like Favorites/All).
static BOOL MPSidebarKindIsHidden(MPSidebarKind kind) {
    switch (kind) {
        case MPSidebarKindClipboard:
            return !MPLauncherFeatureIsEnabled(MPLauncherFeatureClipboard);
        case MPSidebarKindTerminal:
            return !MPLauncherFeatureIsEnabled(MPLauncherFeatureTerminal);
        case MPSidebarKindAppAnalyzer:
            return !MPLauncherFeatureIsEnabled(MPLauncherFeatureAppAnalyzer);
        case MPSidebarKindSnippets:
            return !MPLauncherFeatureIsEnabled(MPLauncherFeatureSnippets);
        default:
            return NO;
    }
}

// If the current selection points at a disabled (hidden) tool pane, snap
// back to Favorites so the right pane never renders a turned-off feature.
- (void)_resetSelectionIfHidden {
    if (MPSidebarKindIsHidden(_sidebarSelection.kind)) {
        _sidebarSelection = [MPSidebarSelection favorites];
    }
}

#pragma mark - Sidebar

// Collect unique category strings from the catalog with app counts.
// Folders contribute their children's categories (so "Office" folder
// containing 5 apps still surfaces the categories of those apps).
- (NSDictionary<NSString *, NSNumber *> *)_categoryCounts {
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    MPVisitLeafApps([AppCatalog sharedCatalog].apps ?: @[], ^(AppInfo *item) {
        NSString *cat = item.category.length ? item.category : @"Other";
        counts[cat] = @(counts[cat].integerValue + 1);
    });
    return counts;
}

- (void)_rebuildSidebar {
    MPStackViewRemoveAllArrangedSubviews(_sidebarStack);
    [_sidebarRows removeAllObjects];

    __weak typeof(self) weakSelf = self;

    // Helper to append an interactive sidebar item.
    NSView *(^appendItem)(NSString *, NSString *, NSString *, MPSidebarSelection *) =
        ^NSView *(NSString *title, NSString *symbol, NSString *countStr, MPSidebarSelection *sel) {
        MPSidebarItem *item = [[MPSidebarItem alloc] init];
        item.titleText = title;
        item.countText = countStr;
        item.selection = sel;
        if (@available(macOS 11.0, *)) {
            item.iconImage = [NSImage imageWithSystemSymbolName:symbol
                                       accessibilityDescription:nil];
        }
        item.onActivate = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (!self2) return;
            [self2 _selectSidebar:sel];
        };
        [self->_sidebarStack addArrangedSubview:item];
        [item.widthAnchor constraintEqualToAnchor:self->_sidebarStack.widthAnchor].active = YES;
        [self->_sidebarRows addObject:item];
        return item;
    };

    // Helper to append a non-interactive section header (Applications / Tools).
    void (^appendHeader)(NSString *) = ^(NSString *title) {
        MPSectionHeader *hdr = [[MPSectionHeader alloc] init];
        hdr.titleText = title;
        [self->_sidebarStack addArrangedSubview:hdr];
        [hdr.widthAnchor constraintEqualToAnchor:self->_sidebarStack.widthAnchor].active = YES;
        [self->_sidebarRows addObject:hdr];
    };

    NSDictionary<NSString *, NSNumber *> *counts = [self _categoryCounts];
    NSInteger total = 0;
    for (NSNumber *n in counts.allValues) total += n.integerValue;

    // ── Section: Applications ───────────────────────────────────────────
    appendHeader(@"Applications");

    // Favorites (count omitted — curated list).
    appendItem(@"Favorites", @"star.fill", nil, [MPSidebarSelection favorites]);

    // All Applications — count = total non-folder apps. Categories now live
    // in an inline popup at the top of this view (not as sidebar rows).
    appendItem(@"All Applications",
               @"square.grid.2x2.fill",
               [NSString stringWithFormat:@"%ld", (long)total],
               [MPSidebarSelection all]);

    // Optional launcher tools are hidden until enabled in Settings, so the
    // default sidebar stays minimal (Favorites + All Applications).
    BOOL clipboardOn   = MPLauncherFeatureIsEnabled(MPLauncherFeatureClipboard);
    BOOL terminalOn    = MPLauncherFeatureIsEnabled(MPLauncherFeatureTerminal);
    BOOL appAnalyzerOn = MPLauncherFeatureIsEnabled(MPLauncherFeatureAppAnalyzer);
    BOOL snippetsOn    = MPLauncherFeatureIsEnabled(MPLauncherFeatureSnippets);

    // App Analyzer — count = number of user (non-system) apps.
    if (appAnalyzerOn) {
        NSInteger appCount = [self _analyzableApps].count;
        appendItem(@"App Analyzer",
                   @"internaldrive",
                   appCount > 0 ? [NSString stringWithFormat:@"%ld", (long)appCount] : nil,
                   [MPSidebarSelection appAnalyzer]);
    }

    // ── Section: Tools ──────────────────────────────────────────────────
    // Only render the header when at least one tool under it is enabled.
    if (clipboardOn || terminalOn || snippetsOn) {
        appendHeader(@"Tools");
    }

    // Clipboard history. Count is the live history size.
    if (clipboardOn) {
        NSUInteger clipCount = [MPClipboardMonitor sharedMonitor].items.count;
        appendItem(@"Clipboard",
                   @"doc.on.clipboard",
                   clipCount > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)clipCount] : nil,
                   [MPSidebarSelection clipboard]);
    }

    // Terminal History — deduplicated shell commands. Count = unique commands.
    if (terminalOn) {
        NSUInteger termCount = [self _terminalHistory].count;
        appendItem(@"Terminal History",
                   @"terminal",
                   termCount > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)termCount] : nil,
                   [MPSidebarSelection terminal]);
    }

    // Snippets — saved reusable text templates. Count = total snippets.
    if (snippetsOn) {
        NSUInteger snipCount = [MPSnippetStore sharedStore].snippets.count;
        appendItem(@"Snippets",
                   @"text.badge.star",
                   snipCount > 0 ? [NSString stringWithFormat:@"%lu", (unsigned long)snipCount] : nil,
                   [MPSidebarSelection snippets]);
    }

    // If the active selection points at a now-hidden tool pane, fall back to
    // Favorites so the right pane never shows a disabled feature.
    [self _resetSelectionIfHidden];

    [self _rebuildCategoryPopup];
    [self _refreshSidebarSelection];
}

#pragma mark - Category popup

// Rebuild the category popup menu from the live catalog counts. Title row
// is "All Categories"; each category shows its count. Selection is restored
// to `_activeCategory` if it still exists, otherwise reset to "All".
- (void)_rebuildCategoryPopup {
    NSDictionary<NSString *, NSNumber *> *counts = [self _categoryCounts];
    NSArray<NSString *> *cats = [counts.allKeys
        sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    _categoryPopup.categories = cats;

    // Drop a stale selection if the catalog no longer has that category.
    if (_activeCategory.length && !counts[_activeCategory]) {
        _activeCategory = nil;
    }
    _categoryPopup.selectedCategory = _activeCategory;
    [self setNeedsLayout:YES];
}

#pragma mark - Sidebar selection

- (void)_selectSidebar:(MPSidebarSelection *)sel {
    if (!sel) return;
    _sidebarSelection = sel;
    // Picking a category implicitly leaves settings mode — the user is
    // asking for the apps list, not the toggles.
    [self _exitSettingsMode];
    [self _refreshSidebarSelection];
    [self _refilter];
    [self _updateChromeVisibility];
    // Clipboard / non-clipboard transitions swap the right-pane scroll
    // view; everything else just updates within the same scroll view.
    [self _applySettingsModeChrome];
}

- (void)_refreshSidebarSelection {
    for (NSView *v in _sidebarRows) {
        if (![v isKindOfClass:[MPSidebarItem class]]) continue;
        MPSidebarItem *item = (MPSidebarItem *)v;
        item.isSelected = [item.selection isEqualToSelection:_sidebarSelection];
    }
}

// Sort + view-mode controls are hidden when the active selection is
// Favorites (user-curated order, not a flat sorted list of catalog apps).
// Visibility follows the *active* sidebar —
// so during search (which snaps to All) the chrome reappears even if the
// pre-search snapshot was Favorites. Settings mode hides everything in
// this row regardless.
- (void)_updateChromeVisibility {
    MPSidebarKind kind = _sidebarSelection.kind;
    // Sort / view / category belong ONLY to the apps panes (Favorites, All
    // Apps, Category). Tool panes (Clipboard / App Analyzer / Terminal) and
    // the settings panel must never show them — not even mid-search.
    BOOL toolPane = (kind == MPSidebarKindClipboard)
                 || (kind == MPSidebarKindAppAnalyzer)
                 || (kind == MPSidebarKindTerminal)
                 || (kind == MPSidebarKindSnippets);
    BOOL appsOn = !_settingsMode && !toolPane;

    // Sort + view hide on Favorites (curated order) and anywhere outside the
    // apps panes.
    BOOL hideSortView = !appsOn || (kind == MPSidebarKindFavorites);
    _sortSelector.hidden = hideSortView;
    _viewSelector.hidden = hideSortView;

    // When the tools row is hidden, pin the grid to the search strip so the
    // tools-row band isn't left empty above the content (the Favorites gap).
    if (hideSortView) {
        _scrollTopBelowTools.active = NO;
        _scrollTopAtStrip.active    = YES;
    } else {
        _scrollTopAtStrip.active    = NO;
        _scrollTopBelowTools.active = YES;
    }

    // Category dropdown only on the All Apps pane.
    BOOL hideCategory = !appsOn || (kind != MPSidebarKindAll);
    _categoryPopup.hidden = hideCategory;
    if (hideCategory) [_categoryPopup close];
    _categoryPopup.overlay.hidden = hideCategory || !_categoryPopup.isOpen;
}

@end
