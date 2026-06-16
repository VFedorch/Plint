// SnippetRowView.h — one saved-snippet row in the Snippets tool pane.
#import <Cocoa/Cocoa.h>
#import "SnippetStore.h"
#import "MPHoverRowView.h"

// A single snippet row. Category glyph at the leading edge, title + body
// preview + category label stacked in the middle, and a pin (favorite) star
// plus a delete button at the trailing edge (revealed on hover). Clicking the
// row body copies the snippet body to the pasteboard via `onActivate`; the
// pin/delete buttons fire their own blocks without triggering activation.
@interface MPSnippetRow : MPHoverRowView
@property (nonatomic, strong) MPSnippet *snippet;
@property (nonatomic, copy) void (^onActivate)(void);   // copy body
@property (nonatomic, copy) void (^onTogglePin)(void);
@property (nonatomic, copy) void (^onDelete)(void);
- (instancetype)initWithSnippet:(MPSnippet *)snippet;
// Briefly flip the leading glyph to a green ✓ as copy confirmation.
- (void)flashCopied;
@end
