// LauncherView+Snippets.m — the Snippets tool pane.
//
// Read-only for now: the pane shows the category filter, the list of saved
// snippet rows (copy / pin / delete), and an empty-state hint. Snippet
// creation is intentionally absent — every attempt so far (inline form in
// the menu / child NSPanel / CGEventTap routing) has fought NSMenu's modal
// tracking loop. The creation UI is being rethought separately; in the
// meantime the existing snippets remain fully usable.
#import "LauncherView_Internal.h"
#import "SnippetStore.h"
#import "Foundation.h"
@import QuartzCore;

@implementation LauncherView (Snippets)

#pragma mark - Chrome (toolbar)

// Build the toolbar container and the category dropdown (leading edge).
// Called once from -_buildUI. Constraints live in -_buildUI's activation
// block.
- (void)_buildSnippetsChrome {
    _snippetToolbar = [[NSView alloc] init];
    _snippetToolbar.translatesAutoresizingMaskIntoConstraints = NO;
    _snippetToolbar.hidden = YES;
    [self addSubview:_snippetToolbar];

    // Category filter — reuses the same dropdown control as All Apps so it
    // works inside the NSMenu modal tracking loop. nil selection = all.
    _snippetCategoryPopup = [[MPCategoryDropdown alloc] init];
    __weak typeof(self) weakSelf = self;
    _snippetCategoryPopup.onSelect = ^(NSString *cat) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        self2->_snippetCategory = cat;
        [self2 _rebuildSnippetRows];
    };
    [_snippetToolbar addSubview:_snippetCategoryPopup];
    // NOTE: the overlay list is mounted on top of everything by -_buildUI
    // (after all panes are added) so nothing renders above the open list.

    // "+ Add new" floats the snippet-composer form over the launcher (a working
    // text form can't live inside the modal NSMenu, so the host owns a
    // non-activating panel fed by the launcher key tap — see
    // MPSnippetComposerPanel). Holding Option instead opens snippets.json in
    // Finder for manual / bulk editing.
    _snippetAddButton = [[NSButton alloc] init];
    _snippetAddButton.translatesAutoresizingMaskIntoConstraints = NO;
    _snippetAddButton.bezelStyle = NSBezelStyleRounded;
    _snippetAddButton.controlSize = NSControlSizeSmall;
    _snippetAddButton.title = @"Add new";
    if (@available(macOS 11.0, *)) {
        _snippetAddButton.image = [NSImage imageWithSystemSymbolName:@"plus"
                                            accessibilityDescription:@"Add new snippet"];
        _snippetAddButton.imagePosition = NSImageLeading;
    }
    _snippetAddButton.target = self;
    _snippetAddButton.action = @selector(_addSnippetClicked:);
    [_snippetToolbar addSubview:_snippetAddButton];

    [self _rebuildSnippetCategoryPopup];
}

// "+ Add new" pressed. Default: open the inline composer form (hosted by the
// HoverController). Option-click: reveal snippets.json in Finder for manual
// editing. If no host wired the composer hook, fall back to Finder.
- (void)_addSnippetClicked:(id __unused)sender {
    BOOL optionDown =
        (NSEvent.modifierFlags & NSEventModifierFlagOption) != 0;
    if (!optionDown && self.onRequestNewSnippet) {
        self.onRequestNewSnippet();
        return;
    }
    [self _openSnippetsTOMLInFinder];
}

// Open the snippets JSON file in Finder (reveal + select the file). The file
// is created on demand if missing so this action always lands on something.
- (void)_openSnippetsTOMLInFinder {
    MPSnippetsEnsureFileExists();
    NSURL *url = MPSnippetsFileURL();
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[url]];
    if (self.onDismiss) self.onDismiss();
}

- (void)_rebuildSnippetCategoryPopup {
    // Categories come from the actual snippets TOML entries.
    _snippetCategoryPopup.categories = MPSnippetAllCategories();
    _snippetCategoryPopup.selectedCategory = _snippetCategory.length ? _snippetCategory : nil;
    [self setNeedsLayout:YES];
}

#pragma mark - Rows

- (void)_rebuildSnippetRows {
    // The dropdown's selected label is the category string itself (nil = All).
    _snippetCategory = _snippetCategoryPopup.selectedCategory.length
        ? _snippetCategoryPopup.selectedCategory : nil;

    MPStackViewRemoveAllArrangedSubviews(_snippetStack);
    [_snippetRows removeAllObjects];

    NSArray<MPSnippet *> *snips =
        [[MPSnippetStore sharedStore] snippetsInCategory:_snippetCategory];
    snips = MPFilterArrayBySearchQuery(snips, _searchQuery, ^NSString *(MPSnippet *s) {
        return [NSString stringWithFormat:@"%@ %@", s.title ?: @"", s.body ?: @""];
    });

    if (snips.count == 0) {
        BOOL filtering = _snippetCategory.length || _searchQuery.length;
        MPAddLauncherPaneEmptyHint(_snippetStack,
            filtering ? @"magnifyingglass" : @"doc.plaintext",
            filtering
                ? @"No snippets match this filter.\n\nTry a different category "
                   "or clear the search."
                : @"No snippets yet.\n\nClick \"+ Add new\" to open snippets.json "
                   "in Finder and add entries manually.",
            YES);
        return;
    }

    __weak typeof(self) weakSelf = self;
    for (MPSnippet *snip in snips) {
        MPSnippetRow *row = [[MPSnippetRow alloc] initWithSnippet:snip];
        MPSnippet *captured = snip;
        __weak MPSnippetRow *weakRow = row;
        row.onActivate = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            MPSnippetRow *strongRow = weakRow;
            if (!self2 || !strongRow) return;
            [self2 _copySnippet:captured fromRow:strongRow];
        };
        row.onTogglePin = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (!self2) return;
            [self2 _togglePinSnippet:captured];
        };
        row.onDelete = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            if (!self2) return;
            [self2 _deleteSnippet:captured];
        };
        [_snippetStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_snippetStack.widthAnchor].active = YES;
        [_snippetRows addObject:row];
    }
}

#pragma mark - Actions

- (void)_copySnippet:(MPSnippet *)snippet fromRow:(MPSnippetRow *)row {
    if (snippet.body.length == 0) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:snippet.body forType:NSPasteboardTypeString];
    [row flashCopied];
}

- (void)_togglePinSnippet:(MPSnippet *)snippet {
    [[MPSnippetStore sharedStore] setPinned:!snippet.pinned forSnippet:snippet];
    // The change notification triggers a rebuild (re-sorts pinned-first).
}

- (void)_deleteSnippet:(MPSnippet *)snippet {
    [[MPSnippetStore sharedStore] removeSnippet:snippet];
}

#pragma mark - Inline composer band

// Gaps around the floating form inside the reserved band: a little space above
// (below the toolbar) and below (above the first snippet row).
static const CGFloat kComposerBandTopGap    = 6;
static const CGFloat kComposerBandBottomGap = 8;

- (void)setSnippetComposerOpen:(BOOL)open reservedHeight:(CGFloat)height {
    // Only meaningful while the Snippets pane is the visible one.
    if (_snippetScroll.hidden) return;

    if (open) {
        _snippetComposerBand = kComposerBandTopGap + height + kComposerBandBottomGap;
        _snippetScrollTopComposing.constant = 6 + _snippetComposerBand;
        _snippetScrollTopDefault.active = NO;
        _snippetScrollTopComposing.active = YES;
        // Show the form band even on an empty list: make sure the scroll isn't
        // sitting scrolled past the (now shorter) content.
        [_snippetScroll.contentView scrollToPoint:NSZeroPoint];
    } else {
        _snippetComposerBand = 0;
        _snippetScrollTopComposing.active = NO;
        _snippetScrollTopDefault.active = YES;
    }
    // Reflect the open state on the Add-new button (active toggle look).
    _snippetAddButton.state = open ? NSControlStateValueOn : NSControlStateValueOff;
    [self setNeedsLayout:YES];
    [self layoutSubtreeIfNeeded];
}

- (NSRect)snippetComposerScreenFrameForHeight:(CGFloat)height {
    if (_snippetScroll.hidden || !self.window) return NSZeroRect;

    // Anchor to the TOOLBAR's bottom edge — a fixed reference that does NOT move
    // when we open the band (the scroll's top does, so anchoring to the scroll
    // would push the form down with it). The form sits just below the toolbar,
    // full pane width, `height` tall. LauncherView is not flipped (y grows up),
    // so the toolbar's bottom edge is NSMinY(toolbarFrame).
    NSRect toolbar = _snippetToolbar.frame;             // in self coords
    NSRect scroll  = _snippetScroll.frame;              // for the pane width/x
    CGFloat formTopY = NSMinY(toolbar) - kComposerBandTopGap;
    NSRect inSelf = NSMakeRect(NSMinX(scroll),
                               formTopY - height,
                               NSWidth(scroll),
                               height);
    NSRect inWindow = [self convertRect:inSelf toView:nil];
    NSRect inScreen = [self.window convertRectToScreen:inWindow];
    return inScreen;
}

// Snippet store changed (add / delete / pin) — refresh rows if the pane is
// showing, and the sidebar count regardless.
- (void)_snippetsChanged:(NSNotification *__unused)note {
    [self _rebuildSidebar];
    if (_sidebarSelection.kind == MPSidebarKindSnippets && !_settingsMode) {
        [self _rebuildSnippetRows];
    }
}

@end
