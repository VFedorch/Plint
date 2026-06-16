// ClipboardRowView.h — one clipboard-history row in the Clipboard tool pane.
#import <Cocoa/Cocoa.h>
#import "ClipboardMonitor.h"
#import "MPHoverRowView.h"

// Single clipboard-history row. Either a text snippet (1-2 line preview)
// or an image thumbnail (~36pt + dimensions). Click writes the source
// item back to the general pasteboard via the supplied block, and the
// owner closes the launcher so the user can Cmd-V into their target.
@interface MPClipboardRow : MPHoverRowView
@property (nonatomic, strong) MPClipboardItem *item;
@property (nonatomic, copy) void (^onActivate)(void);
- (instancetype)initWithItem:(MPClipboardItem *)item;
// Briefly flip the leading glyph to a green ✓ as copy confirmation.
- (void)flashCopied;
@end
