// TerminalRowView.m — see TerminalRowView.h.
#import "TerminalRowView.h"
#import "LauncherShared.h"
#import "Foundation.h"
@import QuartzCore;

@implementation MPTerminalCommand
@end

@implementation MPTerminalRow {
    NSImageView    *_iconView;
    NSTextField    *_titleLabel;
    NSTextField    *_metaLabel;
    dispatch_block_t _flashReset;
}

- (instancetype)initWithCommand:(MPTerminalCommand *)cmd {
    if ((self = [super initWithFrame:NSZeroRect])) {
        _entry = cmd;
        self.translatesAutoresizingMaskIntoConstraints = NO;

        // Icon-based layout mirrored from MPClipboardRow: 36×36 leading glyph,
        // title + meta stacked to its right with a 10pt gap.
        _iconView = [[NSImageView alloc] init];
        _iconView.translatesAutoresizingMaskIntoConstraints = NO;
        _iconView.imageScaling = NSImageScaleProportionallyDown;
        _iconView.imageAlignment = NSImageAlignCenter;
        [self addSubview:_iconView];

        _titleLabel = [NSTextField labelWithString:@""];
        _titleLabel.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
        _titleLabel.textColor = [NSColor labelColor];
        // Multi-line commands keep their shape: wrap instead of collapsing,
        // showing up to 7 lines and truncating the tail of the 7th beyond that.
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.usesSingleLineMode = NO;
        _titleLabel.maximumNumberOfLines = 7;
        _titleLabel.cell.wraps = YES;
        _titleLabel.cell.scrollable = NO;
        [_titleLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                                  forOrientation:NSLayoutConstraintOrientationHorizontal];
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_titleLabel];

        _metaLabel = [NSTextField labelWithString:@""];
        // 11pt secondary — native subtitle treatment for two-line list rows.
        _metaLabel.font = [NSFont systemFontOfSize:11];
        _metaLabel.textColor = [NSColor secondaryLabelColor];
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_metaLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_iconView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            // Pin the glyph near the first line so it stays put as the command
            // grows downward, rather than floating to the block's center.
            [_iconView.topAnchor     constraintEqualToAnchor:self.topAnchor constant:6],
            [_iconView.widthAnchor   constraintEqualToConstant:36],
            [_iconView.heightAnchor  constraintEqualToConstant:36],

            [_titleLabel.leadingAnchor  constraintEqualToAnchor:_iconView.trailingAnchor constant:10],
            [_titleLabel.topAnchor      constraintEqualToAnchor:self.topAnchor constant:6],
            [_titleLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],

            [_metaLabel.leadingAnchor   constraintEqualToAnchor:_titleLabel.leadingAnchor],
            [_metaLabel.trailingAnchor  constraintEqualToAnchor:_titleLabel.trailingAnchor],
            [_metaLabel.topAnchor       constraintEqualToAnchor:_titleLabel.bottomAnchor constant:2],
            [_metaLabel.bottomAnchor    constraintEqualToAnchor:self.bottomAnchor constant:-6],

            [self.heightAnchor          constraintGreaterThanOrEqualToConstant:48],
        ]];
        [self _populate];
    }
    return self;
}

- (void)_populate {
    [self _setPromptGlyph:NO];
    _titleLabel.stringValue = _entry.command ?: @"";
    NSString *shell = _entry.shell ?: @"";
    if (_entry.count > 1) {
        _metaLabel.stringValue = [NSString stringWithFormat:@"%@ · ×%ld",
                                  shell, (long)_entry.count];
    } else {
        _metaLabel.stringValue = shell;
    }
}

// Toggle the leading glyph between the terminal prompt and the green ✓ used
// as copy confirmation.
- (void)_setPromptGlyph:(BOOL)copied {
    if (@available(macOS 11.0, *)) {
        NSString *name = copied ? @"checkmark.circle.fill" : @"terminal";
        _iconView.image = [NSImage imageWithSystemSymbolName:name
                                   accessibilityDescription:nil];
    }
    _iconView.contentTintColor = copied ? MPColorAccent()
                                        : [NSColor secondaryLabelColor];
}

- (void)flashCopied {
    [self _setPromptGlyph:YES];
    __weak typeof(self) weakSelf = self;
    _flashReset = MPFlashResetAfterDelay(_flashReset, ^{
        [weakSelf _setPromptGlyph:NO];
    });
}

// Hover tracking + background painting inherited from MPHoverRowView.
- (void)mouseDown:(NSEvent *__unused)e {
    if (self.onActivate) self.onActivate();
}
@end
