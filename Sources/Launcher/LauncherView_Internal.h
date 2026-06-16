// LauncherView_Internal.h
//
// Private class extension shared between LauncherView.m (core) and its
// per-feature category implementations (LauncherView+Apps / +Sidebar /
// +Clipboard / +AppAnalyzer / +Terminal / +Settings).
//
// Objective-C categories can't declare instance variables, so all of the
// launcher's mutable state lives here in a class extension. The backing
// storage is synthesized by the main @implementation in LauncherView.m;
// every category file imports this header and reads the ivars directly.
//
// IMPORTANT: only LauncherView.m and LauncherView+*.m may import this.
#import "LauncherView.h"
#import "LauncherShared.h"
#import "AppRowViews.h"
#import "SidebarViews.h"
#import "ClipboardRowView.h"
#import "SettingsRowView.h"
#import "TerminalRowView.h"
#import "AppAnalyzerRowView.h"
#import "SnippetRowView.h"
#import "MPTextEditing.h"

@interface LauncherView () {
@public
    NSSegmentedControl *_sortSelector;
    NSSegmentedControl *_viewSelector;

    // Sidebar (left column) — its own scroll view, stack, items array.
    // _sidebarCard is the rounded "card" backing behind the scroll + footer,
    // mirroring the System Settings sidebar look.
    NSView             *_sidebarCard;
    NSScrollView       *_sidebarScroll;
    NSStackView        *_sidebarStack;
    NSMutableArray<NSView *> *_sidebarRows;  // MPSidebarItem + MPSectionHeader
    MPSidebarSelection *_sidebarSelection;

    // Main column.
    NSScrollView       *_scrollView;
    NSStackView        *_stack;
    NSArray<AppInfo *> *_displayed;
    NSMutableArray<NSView *> *_rows;
    NSInteger _selectedIndex;

    AppInfo *_currentFolder;              // nil = root view
    BOOL _showingBackRow;
    MPSortMode _sortMode;
    MPViewMode _viewMode;

    // Drop feedback — sidebar highlight for "add to favorites" drops.
    NSView *_sidebarDropHighlight;

    // Live reorder state. Active when dragging within the Favorites grid.
    NSString *_dragBundleID;            // nil when no drag in progress
    NSMutableArray<NSString *> *_liveReorderIDs;  // nil when not live-reordering
    NSInteger _liveReorderGap;          // current gap index in _liveReorderIDs
    BOOL _preserveScroll;               // keep scroll position across rebuild
    BOOL _suppressFavNotification;      // skip _favoritesChanged: during commit

    // Settings panel.
    MPSidebarFooterButton *_settingsButton;
    NSScrollView          *_settingsScroll;
    NSStackView           *_settingsStack;
    NSMutableArray<MPSettingsRowView *> *_settingsRows;
    BOOL                   _settingsMode;

    // Clipboard pane.
    NSScrollView          *_clipboardScroll;
    NSStackView           *_clipboardStack;
    NSMutableArray<NSView *> *_clipboardRows;

    // App Analyzer pane.
    NSScrollView          *_appAnalyzerScroll;
    NSStackView           *_appAnalyzerStack;
    NSMutableArray<NSView *> *_appAnalyzerRows;
    NSArray<AppInfo *>    *_appAnalyzerApps;   // cached non-system app list
    BOOL                  _appAnalyzerSizing;  // a background size pass is running

    // Terminal History pane.
    NSScrollView          *_terminalScroll;
    NSStackView           *_terminalStack;
    NSMutableArray<NSView *> *_terminalRows;
    NSArray               *_terminalCommands;  // cached MPTerminalCommand list

    // Snippets pane. Toolbar row (category filter + "Add new" button) sits
    // above its own scroll view. _snippetCategory is the active category
    // filter (nil = all). "+ Add new" reveals snippets.json in Finder so
    // snippets/categories can be edited manually in the file.
    NSView                *_snippetToolbar;
    MPCategoryDropdown    *_snippetCategoryPopup;
    NSButton              *_snippetAddButton;
    NSScrollView          *_snippetScroll;
    NSStackView           *_snippetStack;
    NSMutableArray<NSView *> *_snippetRows;
    NSString              *_snippetCategory;     // nil = all categories
    // Snippet-composer "inline" band. While the form is open the scroll top is
    // pushed down by the reserved height so the list slides below the floating
    // form panel (which the host pins to the freed band). One of these two top
    // constraints is active at a time.
    NSLayoutConstraint    *_snippetScrollTopDefault;   // top = toolbar.bottom + 6
    NSLayoutConstraint    *_snippetScrollTopComposing; // top = toolbar.bottom + 6 + band
    CGFloat                _snippetComposerBand;        // 0 when form closed

    // Category filter for the All Apps popup (nil = all categories).
    NSString              *_activeCategory;
    MPCategoryDropdown    *_categoryPopup;

    // Main grid/list top constraints. One pins below the tools row (apps panes
    // with sort/view visible), the other pins to the reserved search strip
    // (Favorites + any pane without the tools row). Exactly one is active.
    NSLayoutConstraint    *_scrollTopBelowTools;
    NSLayoutConstraint    *_scrollTopAtStrip;

    // Live search query from the floating search panel (nil/empty = no filter).
    NSString              *_searchQuery;
}
@end

// Cross-file private API. Declared in a category (not the class extension)
// so the compiler doesn't warn that the primary @implementation "should"
// provide these — each method is implemented in the relevant
// LauncherView+*.m. The shared mutable state above is what actually ties the
// pieces together; these are just the call-across-file signatures.
@interface LauncherView (Private)

#pragma mark - Core (LauncherView.m)
- (void)_buildUI;
- (void)_wireCatalog;
- (void)_favoritesChanged:(NSNotification *)note;
- (void)_catalogUpdated:(NSNotification *)note;
- (void)_clipBoundsChanged:(NSNotification *)note;
- (void)_layoutCategoryOverlay;

#pragma mark - Sidebar (LauncherView+Sidebar.m)
- (NSDictionary<NSString *, NSNumber *> *)_categoryCounts;
- (void)_rebuildSidebar;
- (void)_rebuildCategoryPopup;
- (void)_selectSidebar:(MPSidebarSelection *)sel;
- (void)_refreshSidebarSelection;
- (void)_resetSelectionIfHidden;
- (void)_updateChromeVisibility;

#pragma mark - Settings (LauncherView+Settings.m)
- (void)_buildSettingsRowsIfNeeded;
- (void)_refreshSettingsRows;
- (void)_toggleSettingsMode;
- (void)_exitSettingsMode;
- (void)_applySettingsModeChrome;
- (void)_handlePreviewToggle:(MPSettingsRowView *)row type:(MPPreviewType)type wantOn:(BOOL)wantOn;
- (void)_handleFeatureToggle:(MPSettingsRowView *)row feature:(MPLauncherFeatureType)feature wantOn:(BOOL)wantOn;
- (void)_showPermissionDeniedAlertWithTitle:(NSString *)title reason:(NSString *)reason;

#pragma mark - Clipboard (LauncherView+Clipboard.m)
- (void)_rebuildClipboardRows;
- (void)_activateClipboardItem:(MPClipboardItem *)item fromRow:(MPClipboardRow *)row;
- (void)_clipboardChanged:(NSNotification *)note;

#pragma mark - App Analyzer (LauncherView+AppAnalyzer.m)
- (NSArray<AppInfo *> *)_analyzableApps;
- (NSArray<MPUninstallLocation *> *)_candidateLocationsForApp:(AppInfo *)app;
- (NSString *)_abbreviatePath:(NSString *)path;
- (unsigned long long)_sizeAtURL:(NSURL *)url;
- (void)_rebuildAppAnalyzerRows;
- (void)_ensureAppAnalyzerSizesComputed;
- (void)_toggleAppAnalyzerRow:(MPUninstallRow *)row forApp:(AppInfo *)app;
- (void)_confirmUninstallApp:(AppInfo *)app locations:(NSArray<MPUninstallLocation *> *)locations;

#pragma mark - Terminal History (LauncherView+Terminal.m)
- (NSArray<MPTerminalCommand *> *)_terminalHistory;
- (NSString *)_parseHistoryLine:(NSString *)line fish:(BOOL)fish timestamp:(NSDate **)outTs;
- (void)_rebuildTerminalRows;
- (void)_copyTerminalCommand:(NSString *)command fromRow:(MPTerminalRow *)row;

#pragma mark - Snippets (LauncherView+Snippets.m)
- (void)_buildSnippetsChrome;
- (void)_rebuildSnippetCategoryPopup;
- (void)_rebuildSnippetRows;
- (void)_copySnippet:(MPSnippet *)snippet fromRow:(MPSnippetRow *)row;
- (void)_togglePinSnippet:(MPSnippet *)snippet;
- (void)_deleteSnippet:(MPSnippet *)snippet;
- (void)_snippetsChanged:(NSNotification *)note;

#pragma mark - Apps rows / grid / filter / nav (LauncherView+Apps.m)
- (void)_rebuildRows;
- (void)_appendFavoritesPlaceholder;
- (void (^)(void))_activationFor:(AppInfo *)item;
- (void)_appendBackRow;
- (void)_rebuildAsList;
- (NSInteger)_gridColumnsPerRow;
- (void)_rebuildAsGrid;
- (BOOL)_isSelectable:(NSView *)v;
- (void)_setSelectedIndex:(NSInteger)idx scroll:(BOOL)scroll;
- (void)_refreshSelection;
- (NSInteger)_nextSelectableFrom:(NSInteger)from direction:(NSInteger)dir;
- (void)_scrollSelectionIntoView;
- (void)_refilter;
- (void)_redistributeCellsInPlace;
- (NSArray<AppInfo *> *)_favoritesApps;
- (NSArray<AppInfo *> *)_flatAppsInCategory:(NSString *)category;
- (NSArray<AppInfo *> *)_sortItems:(NSArray<AppInfo *> *)items mode:(MPSortMode)mode;
- (void)_sortModeChanged:(NSSegmentedControl *)sender;
- (void)_viewModeChanged:(NSSegmentedControl *)sender;

#pragma mark - Keyboard (LauncherView+Keyboard.m)
- (void)_activateFocusedSelection;

#pragma mark - Drag & drop (LauncherView+DragDrop.m)
- (NSString *)_bundleIDFromInfo:(id<NSDraggingInfo>)info;
- (NSInteger)_cellIndexForPoint:(NSPoint)pointInSelf;
- (BOOL)_isOverFavoritesSidebar:(NSPoint)pointInSelf;
- (NSDragOperation)_evaluateDrag:(id<NSDraggingInfo>)sender;
- (void)_liveSwapTo:(NSInteger)targetIdx;
- (void)_endLiveReorder:(BOOL)commit;
- (void)_springAnimateCellForBundleID:(NSString *)bid;
- (void)_showSidebarHighlight;
- (void)_hideSidebarHighlight;

@end
