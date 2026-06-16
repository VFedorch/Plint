// TerminalRowView.h — Terminal History model + row.
#import <Cocoa/Cocoa.h>
#import "MPHoverRowView.h"

#pragma mark - MPTerminalCommand (model)

// One deduplicated shell-history command: the command text, how many times
// it appeared in the raw history, the most-recent timestamp, and which shell
// it came from.
@interface MPTerminalCommand : NSObject
@property (nonatomic, copy) NSString *command;
@property (nonatomic) NSInteger count;       // # of repetitions in raw history
@property (nonatomic, strong) NSDate *lastRun;
@property (nonatomic, copy) NSString *shell;  // "zsh" / "bash" / "fish"
@end

#pragma mark - MPTerminalRow

// Single Terminal History row: leading terminal glyph, monospaced command
// title and a shell/run-count meta line — same icon+text layout as
// MPClipboardRow. Clicking the row copies the command to the pasteboard; the
// glyph briefly flips to a green ✓ as confirmation.
@interface MPTerminalRow : MPHoverRowView
@property (nonatomic, strong) MPTerminalCommand *entry;
@property (nonatomic, copy) void (^onActivate)(void);
- (instancetype)initWithCommand:(MPTerminalCommand *)cmd;
- (void)flashCopied;
@end
