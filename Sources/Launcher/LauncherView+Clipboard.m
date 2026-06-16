// LauncherView+Clipboard.m — the Clipboard history tool pane.
#import "LauncherView_Internal.h"
#import "ClipboardMonitor.h"
#import "Foundation.h"

@implementation LauncherView (Clipboard)

// Reflow the right pane for the current monitor snapshot. Cheap full
// rebuild — the list is capped at 50, and rows are created on demand
// only while the pane is visible.
- (void)_rebuildClipboardRows {
    MPStackViewRemoveAllArrangedSubviews(_clipboardStack);
    [_clipboardRows removeAllObjects];

    NSArray<MPClipboardItem *> *items = [MPClipboardMonitor sharedMonitor].items;
    items = MPFilterArrayBySearchQuery(items, _searchQuery, ^NSString *(MPClipboardItem *it) {
        // Search by the literal text/color value, the screenshot file name,
        // or a generic kind label so images are still findable by "image".
        switch (it.kind) {
            case MPClipboardKindText:
            case MPClipboardKindColor:      return it.text;
            case MPClipboardKindScreenshot: return it.fileName ?: @"screenshot";
            case MPClipboardKindImage:      return @"image";
        }
        return nil;
    });
    if (items.count == 0) {
        MPAddLauncherPaneEmptyHint(_clipboardStack, @"doc.on.clipboard",
            @"Clipboard history is empty.\n\n"
            "Anything you copy — text, links, colors, images or screenshots — "
            "appears here for the rest of this Plint session, up to the last "
            "50 items or 24 hours, whichever comes first.",
            YES);
        return;
    }

    __weak typeof(self) weakSelf = self;
    for (MPClipboardItem *item in items) {
        MPClipboardRow *row = [[MPClipboardRow alloc] initWithItem:item];
        MPClipboardItem *capturedItem = item;
        __weak MPClipboardRow *weakRow = row;
        row.onActivate = ^{
            __strong typeof(weakSelf) self2 = weakSelf;
            MPClipboardRow *strongRow = weakRow;
            if (!self2) return;
            [self2 _activateClipboardItem:capturedItem fromRow:strongRow];
        };
        [_clipboardStack addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:_clipboardStack.widthAnchor].active = YES;
        [_clipboardRows addObject:row];
    }
}

- (void)_activateClipboardItem:(MPClipboardItem *)item fromRow:(MPClipboardRow *)row {
    [[MPClipboardMonitor sharedMonitor] useItem:item];
    // Copy-only: flash the green ✓ and keep the launcher open so several items
    // can be grabbed in a row (same behaviour as Terminal History).
    [row flashCopied];
}

- (void)_clipboardChanged:(NSNotification *__unused)note {
    // Refresh sidebar count regardless of pane visibility, so the badge
    // next to "Clipboard" stays current.
    [self _rebuildSidebar];
    if (_sidebarSelection.kind == MPSidebarKindClipboard && !_settingsMode) {
        [self _rebuildClipboardRows];
    }
}

@end
